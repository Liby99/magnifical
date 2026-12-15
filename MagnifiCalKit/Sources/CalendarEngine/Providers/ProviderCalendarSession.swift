import Foundation
import Observation

public extension CalendarEngine {
    /// Call when the active calendar or account changes, on foregrounding and on
    /// explicit refresh. Reading stored grants never launches a browser.
    func refreshProviderCalendars() {
        guard !CalendarTestSession.isolated else { return }
        providerCalendars.scheduleRefresh()
    }
}

public struct ProviderAccount: Identifiable {
    public let id: String
    public let label: String
    public let provider: CalendarProvider
    public let calendars: [ProviderCalendar]
    public let selected: [String: String]
    fileprivate let clientID: String
    fileprivate let generation: UUID
}

/// Keep the original provider revision and the target account fixed while a
/// sheet is open, even if another window switches MagnifiCal calendars.
public struct ProviderEventEdit: Identifiable {
    public var id: UUID {
        draft.id
    }

    public var draft: ProviderEventDraft
    public let calendar: ProviderCalendar
    public let accountLabel: String
    public let provider: CalendarProvider
    public var isNew: Bool {
        draft.original == nil
    }

    fileprivate let generation: UUID
}

@MainActor @Observable
public final class ProviderCalendarSession {
    private struct Session: Equatable {
        let scope: String
        let generation = UUID()
    }

    @ObservationIgnored private weak var engine: CalendarEngine?
    private let vault: any ProviderVault
    private let transport: any ProviderTransport
    @ObservationIgnored private var tokens: [String: ProviderTokens] = [:]
    /// A cursor only describes the exact published copy. A different device may
    /// update that copy while the same session is running, even for the same dates.
    private struct Published {
        let window: ProviderWindow
        let snapshot: ExternalCalendarSnapshot
    }

    // Observe window replacements even when the display rows are unchanged.
    // The authenticated revision and available actions can change independently.
    private var windows: [String: Published] = [:]
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var lastSource: (id: String, provider: CalendarProvider)?

    private var session: Session?
    private var connections: [ProviderConnection] = []
    private var lists: [String: [ProviderCalendar]] = [:]
    public private(set) var problems: [String: String] = [:]
    public private(set) var message: String?
    public private(set) var isBusy = false

    init(engine: CalendarEngine, vault: any ProviderVault = ProviderKeychain.shared,
         transport: any ProviderTransport = SecureProviderTransport.shared) {
        self.engine = engine
        self.vault = vault
        self.transport = transport
    }

    public var accounts: [ProviderAccount] {
        guard let session, scope == session.scope else { return [] }
        return connections.map {
            ProviderAccount(id: $0.id, label: $0.label, provider: $0.registration.provider,
                            calendars: lists[$0.id] ?? [],
                            selected: $0.selected.filter { engine?.externalCalendarRemoved(at: $0.key) == nil },
                            clientID: $0.registration.clientID, generation: session.generation)
        }
    }

    /// Bind pending user confirmations and sheets to the original account and
    /// MagnifiCal calendar. The same provider can be connected in several calendars.
    public var contextID: UUID? {
        guard let session, scope == session.scope else { return nil }
        return session.generation
    }

    public var available: Bool {
        scope != nil
    }

    public var unavailableReason: String? {
        guard !available else { return nil }
        guard let engine, !CalendarEngine.isDemoMode else { return "Provider accounts are disabled in this session." }
        if engine.cloudReadOnly {
            return "This copy of MagnifiCal is in view-only mode."
        }
        switch engine.syncMonitor.account {
        case .resolving:
            return "Checking the iCloud account for this calendar. Accounts will appear when the check finishes."
        case .signedOut:
            return "Sign in to iCloud with the Apple Account used for this calendar, then reopen MagnifiCal."
        case .differentAccount:
            return "This calendar belongs to a different iCloud account. Switch back to its Apple Account to continue."
        case .unavailable:
            return "MagnifiCal couldn’t verify iCloud. Check your connection, then reopen the app."
        case .connected, .localOnly:
            return "Provider accounts are disabled in this isolated session."
        }
    }

    private var scope: String? {
        guard let engine, !engine.cloudReadOnly, let identity = engine.cloudAccountScope else { return nil }
        if vault is ProviderKeychain, CalendarTestSession.isolated {
            return nil
        }
        #if DEBUG
            let environment = PrefKeys.storePrefix + "development"
        #else
            let environment = "distribution"
        #endif
        return ExternalCalendarSnapshot.opaqueID(environment, identity, engine.activeCalendarId)
    }

    /// Invalidate pending callbacks immediately, including when switching away
    /// and back before a prior request completes.
    private func bind() -> Session? {
        let target = scope
        if target != session?.scope {
            loaded = false
            pendingRefresh = false
            lastSource = nil
            isBusy = false
            connections.removeAll()
            lists.removeAll()
            tokens.removeAll()
            windows.removeAll()
            problems.removeAll()
            message = nil
            session = target.map { Session(scope: $0) }
        }
        return session
    }

    private func check(_ expected: Session) throws {
        try Task.checkCancellation()
        guard session == expected, scope == expected.scope else { throw CancellationError() }
    }

    func scheduleRefresh() {
        guard let target = bind() else { return }
        if isBusy {
            // A year change or foreground refresh can arrive during a long pull.
            // Coalesce the requests and recompute coverage after it finishes.
            pendingRefresh = true
            return
        }
        Task { [weak self] in
            guard let self, session == target else { return }
            await refresh()
        }
    }

    /// Serialize interactive operations and refresh-token rotation. An error must
    /// never replace a working grant or erase the last complete display copy.
    private func perform(_ action: (Session) async throws -> Void) async throws {
        guard let target = bind() else { throw ProviderFailure.unavailable }
        guard !isBusy else { throw ProviderFailure.busy }
        isBusy = true
        message = nil
        defer {
            if session == target {
                isBusy = false
                if pendingRefresh {
                    pendingRefresh = false
                    scheduleRefresh()
                }
            }
        }
        do {
            if !loaded {
                let saved = try await vault.read(scope: target.scope)
                try check(target)
                connections = saved
                loaded = true
            }
            try await action(target)
        } catch {
            guard session == target, scope == target.scope else { throw CancellationError() }
            if error is CancellationError {
                throw error
            }
            let failure = error as? ProviderFailure ?? .invalidResponse
            message = failure.errorDescription
            throw failure
        }
    }

    private func store(_ updated: [ProviderConnection], for target: Session) async throws {
        try check(target)
        try await vault.write(updated, scope: target.scope)
        try check(target)
        connections = updated
    }

    private func put(_ account: ProviderConnection, for target: Session) async throws {
        var updated = connections
        if let index = updated.firstIndex(where: { $0.id == account.id }) {
            updated[index] = account
        } else {
            updated.append(account)
        }
        try await store(updated, for: target)
    }

    private func client(_ accountID: String, for target: Session) async throws -> ProviderClient {
        try check(target)
        guard var account = connections.first(where: { $0.id == accountID }) else { throw ProviderFailure.unavailable }
        let provider = account.registration.provider
        if let token = tokens[accountID], token.expiry.timeIntervalSinceNow > 90 {
            return token.client(provider, transport: transport)
        }
        let fresh = try await ProviderOAuth(transport: transport).refresh(account)
        try check(target)
        if fresh.refreshToken != account.refreshToken {
            account.refreshToken = fresh.refreshToken
            try await put(account, for: target)
        }
        tokens[accountID] = fresh
        return fresh.client(provider, transport: transport)
    }

    /// Only this explicit user action can launch the system authorization sheet.
    @discardableResult
    public func connect(_ provider: CalendarProvider, clientID: String, replacing: ProviderAccount? = nil,
                        browser: (URL, String) async throws -> URL) async -> Bool {
        do {
            try await perform { target in
                if let replacing, target.generation != replacing.generation {
                    throw ProviderFailure.unavailable
                }
                let id = replacing?.clientID ?? clientID.trimmingCharacters(in: .whitespacesAndNewlines)
                let attempt = try ProviderSignIn(.init(provider: provider, clientID: id))
                let callback: URL
                do { callback = try await browser(attempt.authorizationURL, attempt.redirect.scheme!) }
                catch is CancellationError { throw ProviderFailure.cancelled }
                catch { throw ProviderFailure.callback }
                try check(target)
                let oauth = ProviderOAuth(transport: transport)
                var (account, newTokens) = try await oauth.exchange(attempt, callback: callback)
                try check(target)
                if let replacing, replacing.id != account.id {
                    throw ProviderFailure.accountMismatch
                }
                account.selected = connections.first(where: { $0.id == account.id })?.selected ?? [:]
                try await put(account, for: target)
                tokens[account.id] = newTokens
                // Sign-in succeeded even if connectivity drops on the first list
                // request. Return to the picker so Refresh can use the saved grant.
                do { try await reload(account, for: target) }
                catch {
                    try check(target)
                    diagnose(error, accountID: account.id)
                }
            }
            return true
        } catch { return false }
    }

    public func refresh() async {
        try? await perform { target in
            for account in connections {
                do { try await reload(account, for: target) }
                catch {
                    try check(target)
                    diagnose(error, accountID: account.id)
                }
            }
        }
    }

    private func diagnose(_ error: Error, accountID: String, calendarID: String? = nil) {
        let failure = error as? ProviderFailure ?? .invalidResponse
        if failure == .reconnect || failure == .noAccess {
            tokens[accountID] = nil
        }
        problems[calendarID ?? accountID] = failure.errorDescription
    }

    private func reload(_ account: ProviderConnection, for target: Session) async throws {
        let client = try await client(account.id, for: target)
        let sources = try await client.calendars(accountID: account.id)
        try check(target)
        lists[account.id] = sources
        problems[account.id] = nil
        for calendarID in account.selected.keys {
            guard engine?.externalCalendarRemoved(at: calendarID) == nil else {
                windows[calendarID] = nil
                continue
            }
            guard let source = sources.first(where: { $0.id == calendarID }) else {
                diagnose(ProviderFailure.noAccess, accountID: account.id, calendarID: calendarID)
                continue
            }
            do { try await pull(source, using: client, for: target) }
            catch {
                try check(target)
                diagnose(error, accountID: account.id, calendarID: calendarID)
            }
        }
    }

    /// Preview the actual continuous range, including dates between the requested
    /// year and the existing display copy. Only selected, connected calendars can pull.
    public func planRefresh(_ source: ProviderCalendar, around year: Int) -> ProviderYearRefresh? {
        guard let engine, let contextID,
              let account = accounts.first(where: { $0.id == source.accountID }),
              account.selected[source.id] != nil, account.calendars.contains(source),
              let years = try? ProviderYearRefresh.years(today: engine.systemYear, displayed: engine.year,
                                                         selected: year, previous: engine.externalSnapshots.first {
                                                             $0.id == source.id
                                                         }) else { return nil }
        return ProviderYearRefresh(years: years, selectedYear: year, source: source, context: contextID)
    }

    /// Read every page again, including already covered years. This explicit action
    /// can repair a missed change even when the provider's cursor remains valid.
    @discardableResult
    public func refresh(_ plan: ProviderYearRefresh) async -> Bool {
        do {
            try await perform { target in
                let source = plan.source
                guard target.generation == plan.context,
                      planRefresh(source, around: plan.selectedYear) == plan else {
                    throw ProviderFailure.coverageChanged
                }
                do {
                    let client = try await client(source.accountID, for: target)
                    try await pull(source, using: client, for: target, plan: plan)
                } catch {
                    try check(target)
                    diagnose(error, accountID: source.accountID, calendarID: source.id)
                    throw error
                }
            }
            return true
        } catch { return false }
    }

    @discardableResult
    private func pull(_ source: ProviderCalendar, using client: ProviderClient, for target: Session,
                      explicit: Bool = false, include: Range<Date>? = nil, plan: ProviderYearRefresh? = nil,
                      receipt: ProviderWriteReceipt? = nil) async throws -> String? {
        try check(target)
        guard let engine, let accept = engine.onExternalCalendarSnapshot else { throw ProviderFailure.unavailable }
        let removed = engine.externalCalendarRemoved(at: source.id)
        if let plan, planRefresh(source, around: plan.selectedYear) != plan {
            throw ProviderFailure.coverageChanged
        }
        guard explicit || removed == nil else {
            if receipt != nil {
                throw ProviderFailure.coverageChanged
            }
            return nil
        }
        let known = engine.externalSnapshots.first { $0.id == source.id }
        let years = try ProviderYearRefresh.years(today: engine.systemYear, displayed: engine.year,
                                                  selected: plan?.selectedYear, previous: known, include: include)
        let range = try ProviderYearRefresh.dates(years)
        let cached = windows[source.id]
        let previous = removed == nil && cached?.snapshot == known ? cached?.window : nil
        let window = try await client.fetch(source, in: range, previous: previous, forceFull: plan != nil)
        try check(target)
        let confirmedID = try receipt?.confirmedID(in: window)
        let snapshot = await window.projection(provider: client.provider)
        try check(target)
        guard engine.externalCalendarRemoved(at: source.id) == removed,
              engine.externalSnapshots.first(where: { $0.id == source.id }) == known else {
            throw ProviderFailure.coverageChanged
        }
        if explicit {
            engine.resumeExternalCalendar(source.id)
        }
        accept(snapshot)
        // Do not advance a cursor after a failed atomic file write or if the
        // display store declined the batch in favor of a newer remote copy.
        guard engine.externalSnapshots.contains(where: {
            $0.id == source.id && $0.receivedAt == snapshot.receivedAt
        }) else {
            throw engine.syncMonitor.externalStoreError ? ProviderFailure.storage : ProviderFailure.coverageChanged
        }
        windows[source.id] = Published(window: window, snapshot: snapshot)
        problems[source.id] = nil
        return confirmedID
    }

    public func select(_ source: ProviderCalendar, context: UUID? = nil) async {
        try? await perform { target in
            if let context, context != target.generation {
                throw ProviderFailure.unavailable
            }
            guard var account = connections.first(where: { $0.id == source.accountID }),
                  lists[account.id]?.contains(source) == true else { throw ProviderFailure.unavailable }
            account.selected[source.id] = source.title
            try await put(account, for: target)
            let client = try await client(account.id, for: target)
            try await pull(source, using: client, for: target, explicit: true)
        }
    }

    public func signOut(_ account: ProviderAccount) async {
        try? await perform { target in
            guard account.generation == target.generation else { throw ProviderFailure.unavailable }
            try await store(connections.filter { $0.id != account.id }, for: target)
            tokens[account.id] = nil
            lists[account.id] = nil
            problems[account.id] = nil
            for id in account.selected.keys {
                windows[id] = nil
                problems[id] = nil
            }
            // Explicitly preserve the local and iCloud display copies.
        }
    }

    /// User-confirmed removal of the shared display copy. Never calls the provider.
    public func remove(calendarID: String, context: UUID) async {
        try? await perform { target in
            guard context == target.generation else { throw ProviderFailure.unavailable }
            guard let engine, let remove = engine.onRemoveExternalCalendar else { throw ProviderFailure.unavailable }
            if var account = connections.first(where: { $0.selected[calendarID] != nil }) {
                account.selected[calendarID] = nil
                try await put(account, for: target)
            } else if !engine.externalSnapshots.contains(where: {
                $0.id == calendarID && ($0.provider == .google || $0.provider == .microsoft)
            }) {
                throw ProviderFailure.unavailable
            }
            windows[calendarID] = nil
            problems[calendarID] = nil
            remove(calendarID)
            if engine.externalSnapshots.contains(where: { $0.id == calendarID }) {
                throw ProviderFailure.storage
            }
        }
    }

    public func newEvent(in source: ProviderCalendar, start: Date) throws -> ProviderEventEdit {
        let draft = ProviderEventDraft(start: start, end: start.addingTimeInterval(3600))
        return try edit(draft, in: source)
    }

    /// The projection can split an event at day or year boundaries. Every
    /// display segment identifies the same 64-digit provider occurrence.
    func occurrenceID(_ boxID: String) -> String? {
        let prefix = "external-"
        guard boxID.hasPrefix(prefix) else { return nil }
        let digest = boxID.dropFirst(prefix.count).prefix(64)
        guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else { return nil }
        return String(digest)
    }

    func provenance(_ boxID: String) -> CalendarProvider? {
        guard let id = occurrenceID(boxID) else { return nil }
        // The drawer may ask every frame while animating. Cache its last immutable
        // provider label, never the credential, title or event details.
        if let lastSource, lastSource.id == id {
            return lastSource.provider
        }
        guard let snapshot = engine?.externalSnapshots.first(where: { $0.events.contains { $0.id == id } }),
              let provider = CalendarProvider(rawValue: snapshot.provider.rawValue) else { return nil }
        lastSource = (id, provider)
        return provider
    }

    /// A display copy alone never gives this device write access. The editor
    /// and the write request still check the current selection and revision.
    public func canEditEvent(boxID: String) -> Bool {
        (try? editEvent(boxID: boxID)) != nil
    }

    public func editEvent(boxID: String) throws -> ProviderEventEdit {
        guard let id = occurrenceID(boxID) else { throw ProviderFailure.unavailable }
        for published in windows.values {
            let window = published.window
            if let event = window.events.values.first(where: { $0.row.id == id }) {
                _ = try event.requireMutable(in: window.calendar)
                guard let current = engine?.externalSnapshots.first(where: { $0.id == window.calendar.id }),
                      current.events.contains(event.row) else { throw ProviderFailure.conflict }
                return try edit(ProviderEventDraft(event), in: window.calendar)
            }
        }
        throw ProviderFailure.unavailable
    }

    private func edit(_ draft: ProviderEventDraft, in source: ProviderCalendar) throws -> ProviderEventEdit {
        guard let session, scope == session.scope,
              let account = accounts.first(where: { $0.id == source.accountID }),
              account.selected[source.id] != nil, account.calendars.contains(source) else {
            throw ProviderFailure.unavailable
        }
        guard source.canEdit else { throw ProviderFailure.readOnly }
        return ProviderEventEdit(draft: draft, calendar: source, accountLabel: account.label,
                                 provider: account.provider, generation: session.generation)
    }

    private func authorizeWrite(_ source: ProviderCalendar, original: ProviderOccurrence?, for target: Session) throws {
        try check(target)
        guard let engine,
              engine.externalCalendarRemoved(at: source.id) == nil else { throw ProviderFailure.unavailable }
        // The provider preflight can overlap an incoming copy from another
        // device. A closing editor must not overwrite a changed or missing row.
        guard let original else { return }
        guard windows[source.id]?.window.events[original.sourceID] == original,
              engine.externalSnapshots.first(where: { $0.id == source.id })?.events.contains(original.row) == true
        else {
            throw ProviderFailure.conflict
        }
    }

    /// Never retry an unconfirmed mutation automatically. If a confirmed save is
    /// followed by a failed pull, report that separately to prevent a duplicate POST.
    @discardableResult
    public func commit(_ edit: ProviderEventEdit, deleting: Bool = false) async throws -> String? {
        var savedID: String?
        try await perform { target in
            let source = edit.calendar
            guard edit.generation == target.generation else { throw ProviderFailure.unavailable }
            _ = try self.edit(edit.draft, in: source)
            try authorizeWrite(source, original: edit.draft.original, for: target)
            let client = try await client(source.accountID, for: target)
            let receipt: ProviderWriteReceipt
            do {
                receipt = try await client.save(edit.draft, in: source, deleting: deleting) { [weak self] in
                    guard let self else { throw CancellationError() }
                    try await self.authorizeWrite(source, original: edit.draft.original, for: target)
                }
            } catch {
                try check(target)
                diagnose(error, accountID: source.accountID, calendarID: source.id)
                throw error
            }
            try check(target)
            do {
                let range = deleting ? nil : edit.draft.start ..< edit.draft.end
                savedID = try await pull(source, using: client, for: target, include: range, receipt: receipt)
            } catch {
                try check(target)
                // The write was accepted. A stale delta must neither replace the
                // prior copy nor grant editing against an out-of-date revision.
                windows[source.id] = nil
                diagnose(error, accountID: source.accountID, calendarID: source.id)
                message = "Your change was saved. Refresh to update the displayed calendar."
            }
        }
        return savedID
    }
}
