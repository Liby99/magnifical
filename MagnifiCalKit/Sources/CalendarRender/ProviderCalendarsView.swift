import AuthenticationServices
import CalendarEngine
import SwiftUI

/// Account management shared by the Settings window and mobile calendar menu.
/// A provider authorization is local. Sharing a display copy is a separate choice.
public struct ProviderCalendarsView: View {
    private let engine: CalendarEngine
    private var session: ProviderCalendarSession {
        engine.providerCalendars
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @State private var create: ProviderEventEdit?
    @State private var refreshCalendar: ProviderCalendar?
    @State private var addProvider: CalendarProvider?
    @State private var prompt: Prompt?
    @State private var confirmationContext: UUID?
    @State private var editorError: String?

    public init(engine: CalendarEngine) {
        self.engine = engine
    }

    public var body: some View {
        Group {
            #if os(macOS)
                VStack(spacing: 0) {
                    accountsForm
                    Divider()
                    HStack {
                        refreshButton
                        Spacer()
                        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    }
                    .padding(14)
                }
                .frame(width: 520, height: 540)
                .sheet(item: $addProvider) { provider in
                    ConnectProviderView(provider: provider, session: session)
                }
            #else
                NavigationStack {
                    accountsForm
                        .navigationTitle("Calendar accounts")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                            ToolbarItem(placement: .primaryAction) { refreshButton }
                        }
                }
            #endif
        }
        .tint(Theme.accent)
        .task { await session.refresh() }
        .onChange(of: session.contextID) { old, _ in
            guard old != nil else { return }
            prompt = nil
            create = nil
            refreshCalendar = nil
            addProvider = nil
            editorError = nil
        }
        .sheet(item: $refreshCalendar) { calendar in
            ProviderYearRefreshView(engine: engine, calendar: calendar)
        }
        .sheet(item: $create) { edit in
            ProviderEventEditor(engine: engine, edit: edit)
        }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: {
            if !$0 {
                prompt = nil
            }
        }),
        presenting: prompt) { value in
            Button(value.action, role: value.isDestructive ? .destructive : nil) {
                guard let context = confirmationContext else { return }
                Task {
                    switch value {
                    case let .select(calendar): await session.select(calendar, context: context)
                    case let .remove(id, _): await session.remove(calendarID: id, context: context)
                    case let .signOut(account): await session.signOut(account)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { value in
            Text(value.detail(cloud: engine.syncMonitor.cloudEnabled))
        }
    }

    private func confirm(_ value: Prompt) {
        confirmationContext = session.contextID
        prompt = value
    }

    @ViewBuilder private var refreshButton: some View {
        if session.isBusy {
            ProgressView().controlSize(.small)
        } else {
            Button {
                editorError = nil
                Task { await session.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(!session.available)
        }
    }

    private var accountsForm: some View {
        Form {
            if let reason = session.unavailableReason {
                Section {
                    Label(reason, systemImage: "icloud.slash").fixedSize(horizontal: false, vertical: true)
                }
            } else {
                if let issue = editorError ?? session.message {
                    Section { warning(issue) }
                }
                ForEach(session.accounts) { account in
                    accountSection(account)
                }
                if !disconnected.isEmpty {
                    Section {
                        ForEach(disconnected) { snapshot in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(snapshot.title).fontWeight(.medium)
                                Text(snapshot.provider == .google ? "Google Calendar" : "Microsoft Outlook")
                                    .font(.caption).foregroundStyle(.secondary)
                                freshness(snapshot)
                                removeButton(snapshot.id, title: snapshot.title)
                            }
                        }
                    } header: {
                        Text("View only on this device")
                    } footer: {
                        Text("Sign in and choose the same calendar to edit these events here.")
                    }
                }
                Section {
                    ForEach(CalendarProvider.allCases, id: \.rawValue) { provider in
                        #if os(macOS)
                            Button { addProvider = provider } label: {
                                Label("Connect \(provider.title)…", systemImage: "person.crop.circle.badge.plus")
                            }
                            .buttonStyle(.borderless)
                        #else
                            NavigationLink {
                                ConnectProviderView(provider: provider, session: session)
                            } label: {
                                Label("Connect \(provider.title)", systemImage: "person.crop.circle.badge.plus")
                            }
                        #endif
                    }
                } header: {
                    Text("Add an account")
                } footer: {
                    Text("Choose calendars for “\(engine.activeCalendarName)” after signing in. " +
                        "Events refresh when a connected device opens MagnifiCal or requests an update.")
                }
            }
            if !CalendarEngine.isDemoMode,
               (engine.syncMonitor.cloudEnabled && engine.cloudAccountScope != nil) || !engine.subscriptionCopies
               .isEmpty {
                SubscriptionCopiesSection(engine: engine)
            }
        }
        .formStyle(.grouped)
        .disabled(session.isBusy)
    }

    private var disconnected: [ExternalCalendarSnapshot] {
        let selected = Set(session.accounts.flatMap(\.selected.keys))
        return engine.externalSnapshots.filter {
            ($0.provider == .google || $0.provider == .microsoft) && !selected.contains($0.id)
        }
    }

    private func accountSection(_ account: ProviderAccount) -> some View {
        Section {
            if let issue = session.problems[account.id] {
                warning(issue)
            }
            ForEach(account.calendars) { calendar in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(calendar.title).fontWeight(.medium)
                            Text(calendar.canEdit ? "Can edit" : "Read only")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if account.selected[calendar.id] == nil {
                            Button("Show") { confirm(.select(calendar)) }.buttonStyle(.bordered)
                        } else if calendar.canEdit {
                            Button {
                                do {
                                    let start =
                                        Date(timeIntervalSince1970: ceil(Date().timeIntervalSince1970 / 1800) * 1800)
                                    create = try session.newEvent(in: calendar, start: start)
                                    editorError = nil
                                } catch { editorError = error.localizedDescription }
                            } label: {
                                Label("New event", systemImage: "plus")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    if account.selected[calendar.id] != nil {
                        selectionStatus(calendar.id, title: calendar.title, source: calendar)
                    }
                }
            }
            // Preserve selection controls if the provider revoked or hid a calendar.
            ForEach(account.selected.keys.sorted(), id: \.self) { id in
                if !account.calendars.contains(where: { $0.id == id }), let title = account.selected[id] {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).fontWeight(.medium)
                        selectionStatus(id, title: title)
                    }
                }
            }
            HStack {
                Button("Reconnect") {
                    Task {
                        await session.connect(account.provider, clientID: "", replacing: account) { url, scheme in
                            try await browser.authorizeCalendar(url, scheme: scheme)
                        }
                    }
                }
                Spacer()
                Button("Sign out here", role: .destructive) { confirm(.signOut(account)) }
            }
            .buttonStyle(.borderless)
        } header: {
            Text("\(account.provider.title) · \(account.label)")
        }
    }

    @ViewBuilder private func selectionStatus(_ id: String, title: String,
                                              source: ProviderCalendar? = nil) -> some View {
        if let issue = session.problems[id] {
            warning(issue)
        }
        if let snapshot = engine.externalSnapshots.first(where: { $0.id == id }) {
            freshness(snapshot)
        } else if !session.isBusy {
            Text("Waiting for the first complete refresh.").font(.caption).foregroundStyle(.secondary)
        }
        HStack(spacing: 16) {
            if let source {
                Button("Refresh by year…") {
                    editorError = nil
                    refreshCalendar = source
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh \(title) by year")
            }
            removeButton(id, title: title)
        }
    }

    private func removeButton(_ id: String, title: String) -> some View {
        Button("Remove display copy", role: .destructive) { confirm(.remove(id, title)) }
            .font(.caption)
            .buttonStyle(.borderless)
    }

    private func freshness(_ snapshot: ExternalCalendarSnapshot) -> some View {
        let date = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt)
        let from = snapshot.from.formatted(date)
        let through = snapshot.to.addingTimeInterval(-1).formatted(date)
        return VStack(alignment: .leading, spacing: 3) {
            Text("Updated \(snapshot.receivedAt.formatted(date: .abbreviated, time: .shortened))")
            let gaps = snapshot.coverageGaps
            if gaps.isEmpty {
                Text(
                    "\(snapshot.events.count) \(snapshot.events.count == 1 ? "event" : "events") · \(from) – \(through)"
                )
            } else {
                Text("\(snapshot.events.count) \(snapshot.events.count == 1 ? "event" : "events")")
                ForEach(gaps, id: \.start) { gap in
                    let start = gap.start.formatted(date)
                    let end = gap.end.addingTimeInterval(-1).formatted(date)
                    Label("Not yet fetched · \(start) – \(end)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }
            if snapshot.oldestRefresh < snapshot.receivedAt {
                Text("Oldest section updated \(snapshot.oldestRefresh.formatted(date: .abbreviated, time: .shortened))")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private enum Prompt {
        case select(ProviderCalendar), remove(String, String), signOut(ProviderAccount)

        var title: String {
            switch self {
            case let .select(calendar): "Show “\(calendar.title)” in MagnifiCal?"
            case let .remove(_, title): "Remove “\(title)” from MagnifiCal?"
            case let .signOut(account): "Sign out of \(account.label) here?"
            }
        }

        var isDestructive: Bool {
            if case .select = self {
                return false
            }
            return true
        }

        var action: String {
            switch self {
            case .select: "Show calendar"
            case .remove: "Remove copy"
            case .signOut: "Sign out"
            }
        }

        func detail(cloud: Bool) -> String {
            switch self {
            case .select:
                let whereStored = cloud ? "on this device and in your private iCloud account for your other devices" :
                    "on this device"
                return "MagnifiCal will store calendar names, event titles, dates, times and locations \(whereStored). " +
                    "Continue only if your account permits this."
            case .remove:
                let whereRemoved = cloud ? " on all your synced devices" : " on this device"
                return "This removes the display copy\(whereRemoved). The original events stay with the provider."
            case .signOut:
                return "This device will stop refreshing the account. Your display copies stay visible."
            }
        }
    }
}

struct ConnectProviderView: View {
    let provider: CalendarProvider
    let session: ProviderCalendarSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @State private var override = ""

    private var clientID: String {
        let text = override.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? provider.configuredClientID : text
    }

    var body: some View {
        #if os(macOS)
            VStack(spacing: 0) {
                connectionForm
                Divider()
                HStack {
                    Text(provider.title).font(.headline)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding(14)
            }
            .frame(width: 500, height: 520)
        #else
            connectionForm.navigationTitle(provider.title)
        #endif
    }

    private var connectionForm: some View {
        Form {
            Section {
                Text("Sign in using your browser. MagnifiCal requests permission to list calendars and add, edit or " +
                    "delete events. You choose which calendars to show after signing in.")
            }
            if provider.configuredClientID.isEmpty {
                Section {
                    Text(provider == .google ?
                        "Use an iOS OAuth client for dev.magnifical.calendar with the Google Calendar API enabled." :
                        "Use a Microsoft Entra public client with delegated Calendars.ReadWrite and User.Read access.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    TextField("Public client ID", text: $override)
                        .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    let callback = provider.redirectURI(clientID: clientID)
                    if let redirect = callback ??
                        (provider == .microsoft ? "msauth.dev.magnifical.calendar://auth" : nil) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Registered redirect").font(.caption).foregroundStyle(.secondary)
                            Text(redirect).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    if !clientID.isEmpty && callback == nil {
                        Text(provider == .google ? "Use an ID ending in .apps.googleusercontent.com." :
                            "Enter the application ID in UUID format.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let url = URL(string: provider == .google ?
                        "https://developers.google.com/identity/sign-in/ios/start-integrating" :
                        "https://learn.microsoft.com/en-us/entra/identity-platform/scenario-mobile-app-registration") {
                        Link("App registration guide", destination: url)
                    }
                } header: {
                    Text("Set up this build")
                } footer: {
                    Text(
                        "Ask the developer for the public client ID. Never enter your password or a client secret here."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Section {
                if let message = session.message {
                    Text(message).foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        let connected = await session.connect(provider, clientID: clientID) { url, scheme in
                            try await browser.authorizeCalendar(url, scheme: scheme)
                        }
                        if connected {
                            dismiss()
                        }
                    }
                } label: {
                    if session.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Continue to \(provider.title)", systemImage: "arrow.up.forward.app")
                    }
                }
                .disabled(session.isBusy || provider.redirectURI(clientID: clientID) == nil)
            }
        }
        .formStyle(.grouped)
        .onChange(of: session.contextID) { old, _ in
            if old != nil {
                dismiss()
            }
        }
    }
}

private extension WebAuthenticationSession {
    func authorizeCalendar(_ url: URL, scheme: String) async throws -> URL {
        do {
            return try await authenticate(using: url, callback: .customScheme(scheme),
                                          preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            throw CancellationError()
        }
    }
}
