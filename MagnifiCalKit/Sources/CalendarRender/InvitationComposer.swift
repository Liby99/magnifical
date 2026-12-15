import CalendarEngine
import SwiftUI
import UniformTypeIdentifiers

/// Compose an independent iTIP invitation for a saved local occurrence.
/// Review is always a separate step. The send button only exists in that step.
public struct InvitationComposer: View {
    let engine: CalendarEngine
    let boxID: String
    @Environment(\.dismiss) private var dismiss
    @State private var event: InvitationOccurrence?
    @State private var scope: String?
    @State private var receipt: InvitationReceipt?
    @State private var account = InvitationMailAccount()
    @State private var guests = ""
    @State private var subject = ""
    @State private var location = ""
    @State private var bodyText = ""
    private enum Action {
        case request, removeGuests, cancel

        func suggestedSubject(_ title: String) -> String {
            switch self {
            case .request: title
            case .removeGuests: "Invitation withdrawn · " + title
            case .cancel: "Cancelled · " + title
            }
        }
    }

    @State private var action = Action.request
    @State private var removalRecipients = ""
    @State private var selectedRemovals = Set<String>()
    @State private var sequence = 0
    @State private var remember = false
    @State private var showingServer = false
    @State private var loading = false
    @State private var preview: Preview?
    @State private var error: String?
    @State private var loaded = false
    @State private var discard = false
    @State private var edited = false

    private struct Preview: Identifiable {
        let id = UUID()
        let mail: InvitationMessage
        let occurrence: InvitationOccurrence
        let account: InvitationMailAccount
    }

    public init(engine: CalendarEngine, boxID: String) {
        self.engine = engine
        self.boxID = boxID
    }

    public var body: some View {
        Group {
            #if os(macOS)
                VStack(spacing: 0) {
                    HStack { Text("Invite guests").font(.headline); Spacer() }.padding()
                    form
                    Divider()
                    HStack { cancelButton; Spacer(); reviewButton }.padding()
                }
                .frame(width: 540, height: 600)
            #else
                NavigationStack {
                    form
                        .navigationTitle("Invite guests")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { cancelButton }
                            ToolbarItem(placement: .confirmationAction) { reviewButton }
                        }
                }
            #endif
        }
        .tint(Theme.accent)
        .interactiveDismissDisabled(edited)
        .onAppear {
            if !loaded {
                load()
            }
        }
        .alert("Discard this invitation?", isPresented: $discard) {
            Button("Keep editing", role: .cancel) {}
            Button("Discard", role: .destructive) { dismiss() }
        }
        .alert("Check invitation", isPresented: Binding(get: { error != nil }, set: {
            if !$0 {
                error = nil
            }
        })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .sheet(item: $preview) { value in
            InvitationReview(mail: value.mail, server: value.account.host,
                             canSend: !CalendarEngine.isDemoMode && scope != nil && showingServer) {
                _ = try await engine.sendInvitation(value.mail, from: value.account, occurrence: value.occurrence,
                                                    boxID: boxID, expectedScope: scope,
                                                    previous: receipt, remember: remember)
            } done: {
                preview = nil
                dismiss()
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel") {
            if edited {
                discard = true
            } else {
                dismiss()
            }
        }
        .keyboardShortcut(.cancelAction)
    }

    private var targetGuests: String {
        guard action == .removeGuests else { return guests }
        guard let receipt, !receipt.guests.isEmpty else { return removalRecipients }
        return receipt.guests.filter { selectedRemovals.contains($0) }.joined(separator: ", ")
    }

    @ViewBuilder
    private var recipients: some View {
        if action == .removeGuests, let receipt, !receipt.guests.isEmpty {
            Text("Select guests to remove").font(.subheadline)
            ForEach(receipt.guests, id: \.self) { guest in
                Toggle(guest, isOn: Binding(get: { selectedRemovals.contains(guest) }, set: { selected in
                    if selected {
                        selectedRemovals.insert(guest)
                    } else {
                        selectedRemovals.remove(guest)
                    }
                    edited = true
                }))
            }
        } else {
            addressField("To", text: action == .removeGuests ? $removalRecipients : $guests)
                .accessibilityIdentifier("invite-to")
        }
    }

    private var reviewButton: some View {
        Button("Review") {
            do {
                guard let event, engine.invitationOccurrence(for: boxID) == event,
                      try engine.lastInvitation(for: event) == receipt else { throw InvitationError.changed }
                let mail = try InvitationMessage(occurrence: event, sender: account.address,
                                                 guests: targetGuests,
                                                 subject: subject, body: bodyText, location: location,
                                                 method: action == .request ? .request : .cancel, sequence: sequence,
                                                 scope: action == .removeGuests ? .selectedGuests : .entireMeeting)
                try mail.validate(previous: receipt)
                var sender = account
                sender.address = mail.sender
                preview = Preview(mail: mail, occurrence: event, account: sender)
            } catch { self.error = error.localizedDescription }
        }
        .disabled(event == nil || loading)
        .accessibilityIdentifier("invite-review")
        .keyboardShortcut(.defaultAction)
    }

    private var form: some View {
        Form {
            if let event {
                Section {
                    Text(event.title).font(.headline)
                    Label(event.when, systemImage: "calendar").font(.subheadline)
                    if event.singleOccurrence {
                        Text("Guests will receive only this occurrence.").font(.caption)
                    }
                }
                Section {
                    addressField("From", text: $account.address).accessibilityIdentifier("invite-from")
                    recipients
                    TextField("Subject", text: $subject).accessibilityIdentifier("invite-subject")
                    TextField("Location", text: $location)
                    TextField("Message", text: $bodyText, axis: .vertical)
                        .lineLimit(3 ... 12).accessibilityIdentifier("invite-message")
                } footer: {
                    if action == .removeGuests {
                        Text(
                            "Only the guests being removed receive this message. They see each other’s addresses. The meeting continues for everyone else."
                        )
                    } else if action == .cancel {
                        Text("Include everyone still invited. This cancels the entire meeting.")
                    } else {
                        Text(
                            "Separate guests with commas. Everyone sees the guest list. Your calendar notes and attachments stay private."
                        )
                    }
                }
                Section {
                    Picker("Send as", selection: $action) {
                        Text(sequence == 0 ? "Invitation" : "Update").tag(Action.request)
                        if receipt?.cancelled != true, receipt?.guests.count != 1 {
                            Text("Remove guests").tag(Action.removeGuests)
                        }
                        Text("Cancel meeting").tag(Action.cancel)
                    }
                    .accessibilityIdentifier("invite-action")
                    .onChange(of: action) { old, choice in
                        if choice != .request {
                            sequence = max(1, sequence)
                        }
                        if subject == old.suggestedSubject(event.title) {
                            subject = choice.suggestedSubject(event.title)
                        }
                        edited = true
                    }
                    Stepper("Revision \(sequence)", value: $sequence,
                            in: max(action == .request ? 0 : 1, (receipt?.sequence ?? -1) + 1) ... Int(Int32.max))
                    if let receipt, !receipt.accepted {
                        Label("A previous submission was not confirmed. Check for delivery before resending.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } footer: {
                    Text(
                        "Use a higher revision for an update or cancellation. Delivery history is saved on the sending device. Exporting a file leaves it unchanged."
                    )
                }
                serverSection
            } else {
                ContentUnavailableView("Event unavailable", systemImage: "calendar.badge.exclamationmark",
                                       description: Text(
                                           "Reopen a saved local event and check its date and time zone."
                                       ))
            }
        }
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: [
            guests,
            removalRecipients,
            subject,
            location,
            bodyText,
            account.address,
            account.host,
            account.username,
            account.port,
        ]) {
            old, new in
            if loaded, old.contains(where: { !$0.isEmpty && $0 != "465" }), new != old {
                edited = true
            }
        }
    }

    private func addressField(_ label: String, text: Binding<String>) -> some View {
        TextField(label, text: text)
            .autocorrectionDisabled()
        #if os(iOS)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
        #endif
    }

    private var serverSection: some View {
        Section {
            Toggle("Send through a mail server", isOn: $showingServer)
                .disabled(scope == nil || CalendarEngine.isDemoMode)
                .accessibilityIdentifier("invite-configure-server")
            if showingServer, let scope {
                Group {
                    TextField("SMTP host", text: $account.host)
                    TextField("Port", text: $account.port)
                    TextField("Username", text: $account.username)
                    SecureField("App password", text: $account.password)
                }
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                #endif
                Toggle("Save in this device’s Keychain", isOn: $remember)
                Button("Load saved account") {
                    Task {
                        loading = true
                        defer { loading = false }
                        do {
                            if let saved = try await InvitationKeychain.shared.load(scope: scope),
                               scope == engine.cloudAccountScope {
                                account = saved
                                remember = true
                            } else {
                                error = "No saved mail account was found for this device."
                            }
                        } catch { self.error = error.localizedDescription }
                    }
                }
                Button("Forget saved account", role: .destructive) {
                    Task {
                        do {
                            try await InvitationKeychain.shared.forget(scope: scope)
                            account.password = ""
                            remember = false
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
        } header: { Text("Outgoing mail") } footer: {
            Text(
                "Use an independent SMTP account with implicit TLS, usually on port 465. The From address must be authorized by that server. Review and export .ics or .eml files without a mail account."
            )
        }
    }

    private func load() {
        let occurrence = engine.invitationOccurrence(for: boxID)
        scope = engine.cloudAccountScope
        event = occurrence
        guard let occurrence else { return }
        do {
            receipt = try engine.lastInvitation(for: occurrence)
            guard receipt?.sequence != Int(Int32.max) else {
                event = nil
                error = "This invitation has reached the maximum calendar revision."
                return
            }
            account.address = receipt?.sender ?? ""
            guests = receipt?.guests.joined(separator: ", ") ?? ""
            subject = occurrence.title
            sequence = (receipt?.sequence ?? -1) + 1
            loaded = true
        } catch {
            event = nil
            self.error = error.localizedDescription
        }
    }
}

private struct InvitationFile: FileDocument {
    static let readableContentTypes = [UTType.data]
    let data: Data
    init(_ text: String) {
        data = Data(text.utf8)
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct InvitationReview: View {
    let mail: InvitationMessage
    let server: String
    let canSend: Bool
    let submit: @MainActor () async throws -> Void
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var exporting = false
    @State private var email = false
    @State private var confirming = false
    @State private var sending = false
    @State private var accepted = false
    @State private var failure: String?
    @State private var uncertain = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back") { dismiss() }.disabled(sending).accessibilityIdentifier("invite-back")
                Spacer()
                Text("Review invitation").font(.headline)
                Spacer()
                if canSend {
                    Button("Send") { confirming = true }
                        .disabled(sending || uncertain).accessibilityIdentifier("invite-send")
                }
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(mail.subject).font(.title3.weight(.semibold))
                    Text("From \(mail.sender)")
                    Text("To \(mail.recipients.joined(separator: ", "))")
                    Divider()
                    Text(mail.text).accessibilityIdentifier("invite-preview")
                    let type = mail.removesGuests ? "Guest removal" :
                        (mail.method == .cancel ? "Meeting cancellation" : "Calendar request")
                    Label("invite.ics · \(type) · Revision \(String(mail.sequence))",
                          systemImage: "calendar.badge.clock")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            Divider()
            HStack(spacing: 20) {
                Button("Export .ics") { email = false; exporting = true }
                    .accessibilityIdentifier("invite-export-calendar")
                Button("Export .eml") { email = true; exporting = true }
                    .accessibilityIdentifier("invite-export-email")
            }
            .padding().disabled(sending)
        }
        #if os(macOS)
        .frame(width: 480, height: 440)
        #endif
        .interactiveDismissDisabled(sending)
        .fileExporter(isPresented: $exporting, document: InvitationFile(email ? mail.email : mail.calendar),
                      contentType: UTType(filenameExtension: email ? "eml" : "ics") ?? .data,
                      defaultFilename: email ? "invitation.eml" : "invite.ics") { result in
            if case let .failure(error) = result {
                failure = error.localizedDescription
            }
        }
        .alert("Send to \(mail.recipients.count) guests?", isPresented: $confirming) {
            Button("Send") {
                sending = true
                Task {
                    defer { sending = false }
                    do { try await submit(); accepted = true }
                    catch {
                        uncertain = (error as? InvitationError) == .uncertain
                        failure = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Submit this message and its calendar request through \(server) as \(mail.sender).") }
        .alert("Mail server accepted the message", isPresented: $accepted) {
            Button("Done") { done() }
        }
        .alert("Invitation", isPresented: Binding(get: { failure != nil }, set: {
            if !$0 {
                failure = nil
            }
        })) {
            Button("OK") {}
        } message: { Text(failure ?? "") }
    }
}
