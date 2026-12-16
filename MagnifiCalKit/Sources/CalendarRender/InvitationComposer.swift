import CalendarEngine
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
    import MessageUI
#endif

/// Compose opens a draft in Apple Mail. Only the separate Review flow can
/// submit through a configured outgoing server.
public struct InvitationComposer: View {
    let engine: CalendarEngine
    let boxID: String
    @Environment(\.dismiss) private var dismiss
    @State private var event: InvitationOccurrence?
    @State private var scope: String?
    @State private var receipt: InvitationReceipt?
    @State private var account = InvitationMailAccount()
    @State private var guests = ""
    @State private var series = false
    @AppStorage(PrefKeys.invitationName) private var organizerName = ""
    @AppStorage(PrefKeys.invitationAddress) private var organizerAddress = ""
    @FocusState private var enteringGuests: Bool

    private enum Action {
        case request, update, removeGuests, cancel
    }

    @State private var action = Action.request
    @State private var removalRecipients = ""
    @State private var selectedRemovals = Set<String>()
    @State private var sequence = 0
    @State private var remember = false
    @State private var showingServer = false
    @State private var loading = false
    @State private var advanced = false
    @State private var openingMail = false
    @State private var preview: Preview?
    @State private var error: String?
    @State private var loaded = false
    @State private var discard = false
    @State private var edited = false

    private struct Preview: Identifiable {
        let id = UUID()
        let draft: InvitationMailDraft
        let mail: InvitationMessage?
        let occurrence: InvitationOccurrence
        let account: InvitationMailAccount
    }

    #if os(macOS)
        private let openMail: @MainActor (InvitationMailDraft) async throws -> Void

        public init(engine: CalendarEngine, boxID: String,
                    openMail: @escaping @MainActor (InvitationMailDraft) async throws -> Void) {
            self.engine = engine
            self.boxID = boxID
            self.openMail = openMail
        }
    #else
        @Environment(\.horizontalSizeClass) private var widthClass
        @State private var mobileMail: Preview?
        @State private var mailResult: MFMailComposeResult?

        public init(engine: CalendarEngine, boxID: String) {
            self.engine = engine
            self.boxID = boxID
        }
    #endif

    public var body: some View {
        Group {
            #if os(macOS)
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("Invite guests").font(.title2.weight(.semibold))
                        Spacer()
                        optionsButton
                    }
                    if let event {
                        summary(event)
                        VStack(alignment: .leading, spacing: 7) {
                            recipients
                            guestHint
                        }
                    } else {
                        unavailable
                    }
                    HStack(spacing: 10) {
                        cancelButton.labelStyle(.titleOnly)
                        Spacer()
                        if openingMail {
                            ProgressView().controlSize(.small)
                        }
                        reviewButton
                        composeButton.buttonStyle(.borderedProminent)
                    }
                }
                .padding(22)
                .frame(width: 480)
                .fixedSize(horizontal: false, vertical: true)
            #else
                NavigationStack {
                    Form {
                        if let event {
                            Section { summary(event) }
                            Section {
                                recipients
                            } footer: { guestHint }
                            Section { optionsButton }
                        } else {
                            unavailable
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .navigationTitle(widthClass == .compact ? "Invite" : "Invite guests")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { cancelButton.labelStyle(.iconOnly) }
                        ToolbarItem(placement: .primaryAction) { reviewButton }
                        ToolbarItem(placement: .confirmationAction) { composeButton }
                    }
                }
            #endif
        }
        .tint(Theme.accent)
        .disabled(openingMail)
        .interactiveDismissDisabled(edited || openingMail)
        #if os(iOS)
            .sheet(item: $mobileMail, onDismiss: finishMobileMail) { value in
                InvitationMailController(draft: value.draft, sender: value.mail?.sender) { result in
                    mailResult = result
                    mobileMail = nil
                }
            }
        #endif
            .onAppear {
                if !loaded {
                    load()
                    #if os(macOS)
                        enteringGuests = true
                    #endif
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
            .sheet(isPresented: $advanced) { optionsSheet }
            .sheet(item: $preview) { value in
                InvitationReview(draft: value.draft, mail: value.mail, server: value.account.host,
                                 canSend: !CalendarEngine.isDemoMode && scope != nil && showingServer) {
                    guard let mail = value.mail else { throw InvitationError.sender }
                    _ = try await engine.sendInvitation(mail, from: value.account, occurrence: value.occurrence,
                                                        boxID: boxID, expectedScope: scope,
                                                        previous: receipt, remember: remember)
                } done: {
                    preview = nil
                    dismiss()
                }
            }
    }

    private var cancelButton: some View {
        Button("Cancel", systemImage: "xmark") {
            if edited {
                discard = true
            } else {
                dismiss()
            }
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("invite-cancel")
    }

    private var targetGuests: String {
        guard action == .removeGuests else { return guests }
        guard let receipt, !receipt.guests.isEmpty else { return removalRecipients }
        return receipt.guests.filter { selectedRemovals.contains($0) }.joined(separator: ", ")
    }

    private var unavailable: some View {
        ContentUnavailableView("Event unavailable", systemImage: "calendar.badge.exclamationmark",
                               description: Text("Reopen a saved local event and check its date and time zone."))
    }

    private func summary(_ event: InvitationOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if event.singleOccurrence || event.series != nil {
                Picker("Invite guests to", selection: Binding(get: { series }, set: { choice in
                    load(series: choice)
                })) {
                    Text("Entire series").tag(true)
                    Text("This date").tag(false)
                }
                .labelsHidden().pickerStyle(.segmented)
                .accessibilityIdentifier("invite-scope")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(event.title).font(.headline).lineLimit(2)
                Label(event.scheduleSummary, systemImage: "calendar")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("invite-when")
                if let location = event.details.location {
                    Label(location, systemImage: "mappin.and.ellipse").lineLimit(2)
                }
                if let link = event.details.link {
                    Label(link.absoluteString, systemImage: "video").lineLimit(1).truncationMode(.middle)
                }
                Label(attachmentLabel, systemImage: "paperclip").foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
                .padding(13)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            #endif
        }
    }

    @ViewBuilder
    private var recipients: some View {
        if action == .removeGuests, let receipt, !receipt.guests.isEmpty {
            Text("Select guests to remove").font(.subheadline)
            ScrollView {
                VStack(alignment: .leading) {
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
                }
            }.frame(maxHeight: 160)
        } else {
            let value = Binding<String>(get: { targetGuests }, set: { text in
                if action == .removeGuests {
                    removalRecipients = text
                } else {
                    guests = text
                }
                edited = true
            })
            let field = TextField(
                "Guests",
                text: value,
                prompt: Text(verbatim: "Email or Name <email>").foregroundColor(.secondary)
            )
            .focused($enteringGuests)
            .autocorrectionDisabled()
            .accessibilityIdentifier("invite-to")
            #if os(macOS)
                field.textFieldStyle(.roundedBorder).controlSize(.large)
            #else
                field.textInputAutocapitalization(.never)
            #endif
        }
    }

    private var guestHint: some View {
        Group {
            switch action {
            case .removeGuests:
                Text("Enter only the guests to remove. The meeting continues for everyone else.")
            case .cancel:
                Text("Include everyone still invited. This cancels the entire meeting.")
            case .request, .update:
                Text("Separate guests with commas. Everyone sees the guest list.")
            }
        }
        .font(.footnote).foregroundStyle(.secondary)
    }

    private var attachmentLabel: String {
        switch action {
        case .removeGuests: "invite.ics · Guest removal"
        case .cancel: "invite.ics · Meeting cancellation"
        case .update: "invite.ics · Updated invitation"
        case .request: "invite.ics · Edit in Apple Mail"
        }
    }

    /// Check the same occurrence, scope, shareable details and previous
    /// revision again immediately before making a file or opening Mail.
    private func prepare(forMail: Bool = false) throws -> Preview {
        guard let event, engine.invitationOccurrence(for: boxID, series: series) == event,
              try engine.lastInvitation(for: event) == receipt else { throw InvitationError.changed }
        let name = account.address.lowercased() == organizerAddress.lowercased() ? organizerName : ""
        let draft = try InvitationMailDraft(event: event, guests: targetGuests, organizer: account.address, name: name,
                                            method: action == .request || action == .update ? .request : .cancel,
                                            sequence: sequence,
                                            scope: action == .removeGuests ? .selectedGuests : .entireMeeting)
        if draft.requiresOrganizer || (showingServer && draft.message == nil) {
            #if os(macOS)
                guard forMail else { throw InvitationError.sender }
            #else
                throw InvitationError.sender
            #endif
        }
        try draft.message?.validate(previous: receipt)
        var sender = account
        sender.address = draft.message?.sender ?? ""
        return Preview(draft: draft, mail: draft.message, occurrence: event, account: sender)
    }

    private var canPrepare: Bool {
        event != nil && !loading && !targetGuests.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var composeButton: some View {
        Button("Compose") {
            guard !openingMail else { return }
            do {
                let value = try prepare(forMail: true)
                #if os(macOS)
                    openingMail = true
                    Task { @MainActor in
                        defer { openingMail = false }
                        do {
                            try await openMail(value.draft)
                            dismiss()
                        } catch CocoaError.userCancelled {
                            // Keep the typed invitation available for editing.
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                #else
                    guard MFMailComposeViewController.canSendMail() else {
                        error = "Set up Apple Mail on this device or choose Review to export invite.ics."
                        return
                    }
                    mobileMail = value
                #endif
            } catch { self.error = error.localizedDescription }
        }
        .disabled(!canPrepare)
        .accessibilityIdentifier("invite-compose")
        .help("Open an editable Apple Mail draft with invite.ics attached")
        .keyboardShortcut(.defaultAction)
    }

    #if os(iOS)
        private func finishMobileMail() {
            defer { mailResult = nil }
            switch mailResult {
            case .sent, .saved: dismiss()
            case .failed: error = "Mail couldn’t finish the message. Check your drafts before trying again."
            default: break
            }
        }
    #endif

    private var reviewButton: some View {
        Button("Review") {
            do { preview = try prepare() }
            catch { self.error = error.localizedDescription }
        }
        .disabled(!canPrepare)
        .accessibilityIdentifier("invite-review")
        .help("Preview the invitation and export files")
    }

    private var optionsButton: some View {
        Button("Updates and delivery", systemImage: "ellipsis.circle") {
            enteringGuests = false
            advanced = true
        }
        .accessibilityIdentifier("invite-options")
        #if os(macOS)
            .help("Updates, cancellations and outgoing mail")
            .buttonStyle(.plain).labelStyle(.iconOnly).font(.title3)
        #endif
    }

    private var optionsSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Updates and delivery").font(.headline)
                Spacer()
                Button("Done") { advanced = false }.keyboardShortcut(.defaultAction).disabled(loading)
            }.padding()
            Form {
                Section {
                    Picker("Prepare", selection: $action) {
                        if receipt == nil {
                            Text("Invitation").tag(Action.request)
                        }
                        Text("Updated invitation").tag(Action.update)
                        if receipt?.cancelled != true, receipt?.guests.count != 1 {
                            Text("Remove guests").tag(Action.removeGuests)
                        }
                        Text("Cancel meeting").tag(Action.cancel)
                    }
                    .accessibilityIdentifier("invite-action")
                    .onChange(of: action) { _, choice in
                        sequence = choice == .request ? 0 : max(1, sequence)
                        edited = true
                    }
                    if action != .request {
                        Stepper("Revision \(sequence)", value: $sequence,
                                in: max(1, (receipt?.sequence ?? -1) + 1) ... Int(Int32.max))
                    }
                    if let receipt, !receipt.accepted {
                        Label("A previous submission was not confirmed. Check delivery before resending.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                } footer: {
                    Text(
                        "Use a higher revision for each update or cancellation. Opening a draft in Mail leaves the last sent revision unchanged."
                    )
                }
                serverSection
            }
            .formStyle(.grouped)
        }
        #if os(macOS)
        .frame(width: 480, height: 420)
        #endif
        .interactiveDismissDisabled(loading)
        .alert("Outgoing mail", isPresented: Binding(get: { error != nil }, set: {
            if !$0 {
                error = nil
            }
        })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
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
                "Optional for direct delivery from Review. Use a server with implicit TLS, usually on port 465, that authorizes your saved organizer address."
            )
        }
    }

    private func load(series choice: Bool? = nil) {
        guard let single = engine.invitationOccurrence(for: boxID) else {
            event = nil
            return
        }
        do {
            let previous = try engine.lastInvitation(for: single)
            let full = single.singleOccurrence ? engine.invitationOccurrence(for: boxID, series: true) : nil
            // Respect an existing per-date receipt or date-specific meeting
            // details. Otherwise the visible scope picker starts on the series.
            series = choice ?? (full != nil && previous == nil && full?.details == single.details)
            guard let selected = series ? full : single else { throw InvitationError.changed }
            let latest = try engine.lastInvitation(for: selected)
            guard latest?.sequence != Int(Int32.max) else { throw InvitationError.revision }
            event = selected
            scope = engine.cloudAccountScope
            if !loaded || guests == receipt?.guests.joined(separator: ", ") || guests.isEmpty {
                guests = latest?.guests.joined(separator: ", ") ?? ""
            }
            receipt = latest
            account.address = latest?.sender ?? organizerAddress
            selectedRemovals = []
            action = latest == nil ? .request : .update
            sequence = (latest?.sequence ?? -1) + 1
            loaded = true
        } catch {
            event = nil
            self.error = error.localizedDescription
        }
    }
}

private struct InvitationFile: FileDocument {
    static let calendarType = UTType(filenameExtension: "ics") ?? .data
    static let emailType = UTType(filenameExtension: "eml") ?? .data
    static let readableContentTypes = [calendarType, emailType]
    let data: Data
    init(_ bytes: Data) {
        data = bytes
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct InvitationReview: View {
    let draft: InvitationMailDraft
    let mail: InvitationMessage?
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

    private var styledBody: AttributedString {
        var value = AttributedString()
        let headings = Set(draft.headingParagraphs)
        for (index, text) in draft.body.components(separatedBy: "\n").enumerated() {
            var line = AttributedString(text)
            if headings.contains(index + 1) {
                line.font = index == 0 ? .title3.bold() : .subheadline.weight(.semibold)
                if index != 0 {
                    line.foregroundColor = Theme.accent
                }
            }
            if index > 0 {
                value += AttributedString("\n")
            }
            value += line
        }
        return value
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Back") { dismiss() }.disabled(sending).accessibilityIdentifier("invite-back")
                Spacer()
                Text("Review invitation").font(.headline)
                Spacer()
                if canSend, mail != nil {
                    Button("Send") { confirming = true }
                        .disabled(sending || uncertain).accessibilityIdentifier("invite-send")
                }
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(draft.subject).font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("invite-review-subject")
                    Divider()
                    Text(styledBody).accessibilityIdentifier("invite-preview")
                        .accessibilityLabel(Text(verbatim: draft.body))
                    if let mail {
                        let type = mail.removesGuests ? "Guest removal" :
                            (mail.method == .cancel ? "Meeting cancellation" : "Calendar request")
                        Label("invite.ics · \(type) · Revision \(String(mail.sequence))",
                              systemImage: "calendar.badge.clock")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Label("invite.ics · Add to calendar", systemImage: "paperclip")
                            .font(.subheadline).foregroundStyle(.secondary)
                        #if os(macOS)
                            Text("Compose adds the organizer from Mail. This export is a calendar copy.").font(.caption)
                        #else
                            Text("Set an invitation organizer in Calendars and sync to request RSVPs.").font(.caption)
                        #endif
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            Divider()
            HStack(spacing: 20) {
                Button("Export .ics") { email = false; exporting = true }
                    .accessibilityIdentifier("invite-export-calendar")
                if mail != nil {
                    Button("Export .eml") { email = true; exporting = true }
                        .accessibilityIdentifier("invite-export-email")
                }
            }
            .padding().disabled(sending)
        }
        #if os(macOS)
        .frame(width: 510, height: 520)
        #endif
        .interactiveDismissDisabled(sending)
        .fileExporter(
            isPresented: $exporting,
            document: InvitationFile(email ? Data((mail?.email ?? "").utf8) : draft.attachment),
            contentType: email ? InvitationFile.emailType : InvitationFile.calendarType,
            defaultFilename: email ? "invitation.eml" : "invite.ics"
        ) { result in
            if case let .failure(error) = result {
                failure = error.localizedDescription
            }
        }
        .alert("Send to \(draft.recipients.count) guests?", isPresented: $confirming) {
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
        } message: { Text("Submit this message and its calendar request through \(server) as \(mail?.sender ?? "").") }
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
