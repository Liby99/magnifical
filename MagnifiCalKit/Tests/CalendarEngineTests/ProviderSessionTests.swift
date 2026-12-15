@testable import CalendarEngine
import XCTest

private actor MemoryProviderVault: ProviderVault {
    var data: [String: [ProviderConnection]] = [:]
    func read(scope: String) -> [ProviderConnection] {
        data[scope] ?? []
    }

    func write(_ connections: [ProviderConnection], scope: String) {
        data[scope] = connections
    }
}

@MainActor
final class ProviderSessionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    let token: [String: Any] = ["access_token": "synthetic", "refresh_token": "sample", "expires_in": 3600,
                                "token_type": "Bearer"]
    let profile = ["sub": "subject", "email": "tester@example.invalid"]
    let calendar: [String: Any] = ["id": "cal", "summary": "Library", "accessRole": "owner"]
    var list: ProviderFixture.Reply {
        (200, ["items": [calendar]])
    }

    var signIn: [ProviderFixture.Reply] {
        [(200, token), (200, profile), list]
    }

    let event: [String: Any] = ["id": "one", "etag": "\"1\"", "summary": "Fixture", "organizer": ["self": true],
                                "start": ["date": "2026-12-12"], "end": ["date": "2026-12-13"]]
    var visible: ProviderFixture.Reply {
        (200, ["items": [event], "nextSyncToken": "cursor"])
    }

    private func makeEngine() -> CalendarEngine {
        let engine = CalendarEngine()
        engine.year = 2026
        engine.syncMonitor.account = .connected("identity")
        engine.onExternalCalendarSnapshot = { [weak engine] snapshot in
            engine?.syncMonitor.externalSnapshots = [snapshot]
        }
        engine.onRemoveExternalCalendar = { [weak engine] id in
            engine?.syncMonitor.externalSnapshots.removeAll { $0.id == id }
        }
        return engine
    }

    private func connect(_ session: ProviderCalendarSession, replacing account: ProviderAccount? = nil) async -> Bool {
        await session.connect(.google, clientID: CalendarProvider.google.fixtureRegistration.clientID,
                              replacing: account) { url, scheme in
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let state = try XCTUnwrap(query.first { $0.name == "state" }?.value)
            let redirect = try XCTUnwrap(query.first { $0.name == "redirect_uri" }?.value)
            XCTAssertTrue(redirect.hasPrefix(scheme + ":"))
            return try XCTUnwrap(URL(string: "\(redirect)?code=fixture&state=\(state)"))
        }
    }

    func testExplicitSelectionSignOutAndDisconnectedRemovalAreSeparate() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [visible])
        let vault = MemoryProviderVault()
        let session = ProviderCalendarSession(engine: engine, vault: vault, transport: fixture)
        let connected = await connect(session)
        XCTAssertTrue(connected)
        XCTAssertTrue(engine.externalSnapshots.isEmpty)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        let snapshot = try XCTUnwrap(engine.externalSnapshots.first)
        XCTAssertEqual(snapshot.id, source.id)
        XCTAssertEqual(snapshot.events.count, 1)
        let id = try XCTUnwrap(snapshot.events.first?.boxID)
        XCTAssertTrue(session.canEditEvent(boxID: id + "-day2"))
        XCTAssertEqual(try session.editEvent(boxID: id).draft.title, "Fixture")
        XCTAssertEqual(try session.editEvent(boxID: id + "-day2").draft.title, "Fixture")
        XCTAssertThrowsError(try session.editEvent(boxID: String(id.dropLast())))
        XCTAssertEqual(engine.importedProvenance(id + "-year2026")?.label, "Google Calendar")
        try await session.signOut(XCTUnwrap(session.accounts.first))
        XCTAssertTrue(session.accounts.isEmpty)
        XCTAssertEqual(engine.externalSnapshots, [snapshot])
        XCTAssertFalse(session.canEditEvent(boxID: id))
        XCTAssertThrowsError(try session.editEvent(boxID: id))
        try await session.remove(calendarID: source.id, context: XCTUnwrap(session.contextID))
        XCTAssertTrue(engine.externalSnapshots.isEmpty)
        let requests = await fixture.calls
        XCTAssertEqual(requests.count, 4)
        let stored = await vault.data.values.flatMap { $0 }
        XCTAssertTrue(stored.isEmpty)
    }

    func testFailedPullRetainsLastGoodResultAndRelaunchRestoresSelectionFromVault() async throws {
        let engine = makeEngine()
        let vault = MemoryProviderVault()
        var rotated = token
        rotated["refresh_token"] = "rotated"
        let fixture = try ProviderFixture(signIn + [
            visible,
            list,
            (401, [:]),
            (200, rotated),
            list,
            (200, ["items": [], "nextSyncToken": "cursor-2"]),
        ])
        let session = ProviderCalendarSession(engine: engine, vault: vault, transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        let snapshot = try XCTUnwrap(engine.externalSnapshots.first)
        await session.refresh()
        XCTAssertEqual(session.problems[source.id], ProviderFailure.reconnect.errorDescription)
        XCTAssertEqual(engine.externalSnapshots, [snapshot])
        let relaunched = ProviderCalendarSession(engine: engine, vault: vault, transport: fixture)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.accounts.first?.selected[source.id], "Library")
        XCTAssertEqual(engine.externalSnapshots.first?.events.count, 0)
        let stored = await vault.data.values.flatMap { $0 }
        XCTAssertEqual(stored.map(\.refreshToken), ["rotated"])
    }

    func testScopeChangeDiscardsLatePagesAndBlocksOldEdits() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [
            visible,
            list,
            (200, ["items": [], "nextSyncToken": "cursor-2"]),
        ]) { ordinal in
            if ordinal == 6 {
                await MainActor.run { engine.syncMonitor.account = .connected("another-identity") }
            }
        }
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        let snapshot = try XCTUnwrap(engine.externalSnapshots.first)
        let edit = try session.newEvent(in: source, start: Date())
        await session.refresh()
        XCTAssertEqual(engine.externalSnapshots, [snapshot])
        XCTAssertTrue(session.accounts.isEmpty)
        do {
            try await session.commit(edit)
            XCTFail("An edit survived a scope change")
        } catch { XCTAssertEqual(error as? ProviderFailure, .unavailable) }
        engine.syncMonitor.account = .resolving
        let connected = await connect(session)
        XCTAssertFalse(connected)
        XCTAssertFalse(session.available)
    }

    func testSignOutDuringPreflightNeverSubmitsAWrite() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [visible, (200, calendar)]) { ordinal in
            if ordinal == 5 {
                await MainActor.run { engine.syncMonitor.account = .signedOut }
            }
        }
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        var edit = try session.newEvent(in: source, start: Date())
        edit.draft.title = "Withheld"
        do {
            try await session.commit(edit)
            XCTFail("Late write")
        } catch { XCTAssertTrue(error is CancellationError) }
        let calls = await fixture.calls
        XCTAssertEqual(calls.last?.httpMethod, "GET")
    }

    func testRemoteRemovalBlocksAutoPullAndRequiresSuccessfulResubscription() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [visible, list, (503, [:]), visible])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        engine.syncMonitor.externalSnapshots = []
        engine.syncMonitor.removedExternalCalendars[source.id] = Date()
        await session.refresh()
        XCTAssertTrue(engine.externalSnapshots.isEmpty)
        XCTAssertNil(session.accounts.first?.selected[source.id])
        await session.select(source)
        XCTAssertTrue(engine.syncMonitor.resumingExternalCalendars.isEmpty)
        await session.select(source)
        XCTAssertTrue(engine.syncMonitor.resumingExternalCalendars.contains(source.id))
        XCTAssertEqual(engine.externalSnapshots.count, 1)
    }

    func testWrongAccountReconnectDoesNotOverwriteGrantOrCalendarSelection() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [visible, (200, token), (200, ["sub": "someone-else"])])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        let connected = await connect(session, replacing: session.accounts.first)
        XCTAssertFalse(connected)
        XCTAssertEqual(session.message, ProviderFailure.accountMismatch.errorDescription)
        XCTAssertEqual(session.accounts.first?.selected[source.id], "Library")
        XCTAssertEqual(session.accounts.count, 1)
    }

    func testConfirmedWriteAndFailedReadbackDoNotEncourageDuplicateSave() async throws {
        let engine = makeEngine()
        let creation = ProviderEventDraft(start: Date(), end: Date().addingTimeInterval(3600))
        let assigned = creation.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let fixture = try ProviderFixture(signIn + [visible, (200, calendar), (201, ["id": assigned]), (503, [:])])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        var edit = try session.newEvent(in: source, start: Date())
        edit.draft = creation
        edit.draft.title = "Added"
        try await session.commit(edit)
        XCTAssertTrue(session.message?.contains("saved") == true)
        XCTAssertEqual(session.problems[source.id], ProviderFailure.busy.errorDescription)
        XCTAssertEqual(engine.externalSnapshots.first?.events.count, 1)
    }

    func testAccountStateExplanationsAndDemoModeBlockAllLiveAccess() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture([])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        XCTAssertNil(session.unavailableReason)
        for state in [CalendarAccount.signedOut, .unavailable, .resolving, .differentAccount] {
            engine.syncMonitor.account = state
            XCTAssertFalse(session.available)
            XCTAssertFalse(try XCTUnwrap(session.unavailableReason).isEmpty)
            await session.refresh()
        }
        engine.syncMonitor.account = .localOnly
        XCTAssertFalse(engine.providerCalendars.available, "Temporary data must never use the real vault")
        let calls = await fixture.calls
        XCTAssertTrue(calls.isEmpty)
    }
}

extension ProviderSessionTests {
    func testProviderPullPersistsAndReopensInAReadOnlyEngineWithoutTheGrant() async throws {
        let engine = CalendarEngine()
        engine.year = 2026
        engine.syncMonitor.account = .connected("identity")
        let fixture = try ProviderFixture(signIn + [visible])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        let snapshot = try XCTUnwrap(engine.externalSnapshots.first)
        let id = try XCTUnwrap(snapshot.events.first?.boxID)
        XCTAssertTrue(engine.isProviderEvent(id))
        XCTAssertTrue(engine.imported.bands.contains { $0.id == id && $0.title == "Fixture" })
        try await session.signOut(XCTUnwrap(session.accounts.first))
        let reopened = CalendarEngine(cloudReadOnly: true)
        XCTAssertEqual(reopened.externalSnapshots, [snapshot])
        XCTAssertTrue(reopened.isProviderEvent(id))
        XCTAssertTrue(reopened.isImported(id))
        let locked = ProviderCalendarSession(engine: reopened, vault: MemoryProviderVault(), transport: fixture)
        XCTAssertNotNil(locked.unavailableReason)
        let allowed = await connect(locked)
        XCTAssertFalse(allowed)
        XCTAssertThrowsError(try locked.editEvent(boxID: id))
        try await session.remove(calendarID: snapshot.id, context: XCTUnwrap(session.contextID))
        let removed = CalendarEngine(cloudReadOnly: true)
        XCTAssertTrue(removed.externalSnapshots.isEmpty)
        XCTAssertNotNil(removed.externalCalendarRemoved(at: snapshot.id))
    }

    func testStaleConfirmationCannotChangeAnIdenticallyNamedAccountInAnotherScope() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + signIn + [visible])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let originalContext = try XCTUnwrap(session.contextID)
        let account = try XCTUnwrap(session.accounts.first)
        let source = try XCTUnwrap(account.calendars.first)
        engine.syncMonitor.account = .connected("different-identity")
        _ = await connect(session)
        XCTAssertNotEqual(session.contextID, originalContext)
        await session.select(source, context: originalContext)
        XCTAssertNil(session.accounts.first?.selected[source.id])
        await session.select(source)
        XCTAssertEqual(engine.externalSnapshots.count, 1)
        await session.remove(calendarID: source.id, context: originalContext)
        XCTAssertEqual(engine.externalSnapshots.count, 1)
        await session.signOut(account)
        XCTAssertEqual(session.accounts.count, 1)
        XCTAssertEqual(session.accounts.first?.selected[source.id], source.title)
    }

    func testAnUnstoredBatchCannotAdvanceTheCursor() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [visible, list, visible])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        let accept = engine.onExternalCalendarSnapshot
        engine.onExternalCalendarSnapshot = { [weak engine] _ in engine?.syncMonitor.externalStoreError = true }
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        XCTAssertEqual(session.message, ProviderFailure.storage.errorDescription)
        engine.onExternalCalendarSnapshot = accept
        await session.refresh()
        let calls = await fixture.calls
        let query = try XCTUnwrap(calls.last?.url?.query)
        XCTAssertTrue(query.contains("timeMin="))
        XCTAssertFalse(query.contains("syncToken="))
        XCTAssertEqual(engine.externalSnapshots.first?.events.count, 1)
    }

    func testYearChangesDuringPullCoalesceAndExpandCoverage() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [visible, list, visible]) { ordinal in
            if ordinal == 4 {
                await MainActor.run {
                    engine.year = 2030
                    engine.providerCalendars.scheduleRefresh()
                    engine.year = 2031
                    engine.providerCalendars.scheduleRefresh()
                }
            }
        }
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        engine.providerCalendars = session
        let updated = expectation(description: "Refresh after year change")
        let to = try ProviderDates.day("2033-01-01")
        engine.onExternalCalendarSnapshot = { [weak engine] result in
            engine?.syncMonitor.externalSnapshots = [result]
            if result.to == to {
                updated.fulfill()
            }
        }
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        await fulfillment(of: [updated], timeout: 3)
        let calls = await fixture.calls
        XCTAssertEqual(calls.count, 6)
        let scope = try XCTUnwrap(engine.externalSnapshots.first)
        XCTAssertEqual(scope.from, try ProviderDates.day("2025-01-01"))
        XCTAssertEqual(scope.to, to)
    }

    func testActualCalendarSwitchRejectsALateProviderPage() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture(signIn + [visible]) { ordinal in
            if ordinal == 4 {
                await MainActor.run { _ = engine.createCalendar(named: "Other") }
            }
        }
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        let before = engine.activeCalendarId
        defer { engine.switchCalendar(to: before) }
        await session.select(source)
        XCTAssertNotEqual(engine.activeCalendarId, before)
        XCTAssertTrue(engine.externalSnapshots.isEmpty)
        XCTAssertTrue(session.accounts.isEmpty)
    }
}

extension ProviderSessionTests {
    /// Exercise all three Graph writes through the same actor, optimistic
    /// revisions, projection sink and cold-start path used by the shared sheets.
    func testGraphCreateEditDeleteRoundTripThroughTheDisplayStore() async throws {
        typealias Object = [String: Any]
        var grant = token
        grant["scope"] = "https://graph.microsoft.com/Calendars.ReadWrite https://graph.microsoft.com/User.Read"
        let profile: Object = ["id": "subject", "mail": "outlook@example.invalid"]
        let rights: Object = ["id": "office", "name": "Work", "isDefaultCalendar": true, "canEdit": true]
        let first: Object = [
            "id": "event-raw-id", "@odata.etag": "W/\"revision-1\"", "isOrganizer": true,
            "subject": "Prototype", "type": "singleInstance", "attendees": [],
            "start": ["dateTime": "2026-12-08T18:00:00.0000000", "timeZone": "UTC"],
            "end": ["dateTime": "2026-12-08T19:00:00.0000000", "timeZone": "UTC"],
        ]
        var revised = first
        revised["@odata.etag"] = "W/\"revision-2\""
        revised["subject"] = "Prototype review"
        revised["location"] = ["displayName": "Studio"]
        func delta(_ revision: Int, _ items: [Object]) -> ProviderFixture.Reply {
            (200, ["value": items,
                   "@odata.deltaLink": "https://graph.microsoft.com/v1.0/me/calendarView/delta?$deltatoken=\(revision)"])
        }
        let fixture = try ProviderFixture([
            (200, grant), (200, profile), (200, ["value": [rights]]), delta(0, []),
            (200, rights), (201, first), delta(1, [first]),
            (200, rights), (200, first), (200, revised), delta(2, [revised]),
            (200, rights), (200, revised), (204, [:]),
            delta(3, [["id": "event-raw-id", "@removed": ["reason": "deleted"]]]),
        ])
        let engine = CalendarEngine()
        engine.year = 2026
        engine.mainTz = "America/New_York"
        engine.syncMonitor.account = .connected("identity")
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        engine.providerCalendars = session
        let connected = await session.connect(
            .microsoft,
            clientID: CalendarProvider.microsoft.fixtureRegistration.clientID
        ) { url, _ in
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let state = try XCTUnwrap(query.first { $0.name == "state" }?.value)
            return try XCTUnwrap(URL(string: "msauth.dev.magnifical.calendar://auth?code=fixture&state=\(state)"))
        }
        XCTAssertTrue(connected)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        var creation = try session.newEvent(in: source, start: ProviderDates.instant("2026-12-08T18:00:00Z"))
        creation.draft.title = "Prototype"
        let createdID = try await session.commit(creation)
        let row = try XCTUnwrap(engine.displayEvents(for: 2026).first)
        XCTAssertEqual(createdID, row.id)
        XCTAssertEqual(row.startHour, 13)
        XCTAssertEqual(engine.importedProvenance(row.id)?.label, "Microsoft Outlook")
        var edit = try session.editEvent(boxID: row.id)
        edit.draft.title = "Prototype review"
        edit.draft.location = "Studio"
        let changedID = try await session.commit(edit)
        XCTAssertEqual(changedID, row.id)
        let changed = try XCTUnwrap(engine.externalSnapshots.first)
        XCTAssertEqual(changed.provider, .microsoft)
        XCTAssertEqual(changed.events.first?.boxID, row.id)
        XCTAssertEqual(changed.events.first?.title, "Prototype review")
        XCTAssertEqual(changed.events.first?.location, "Studio")
        let offline = CalendarEngine(cloudReadOnly: true)
        XCTAssertEqual(offline.externalSnapshots, [changed])
        let encoded = try String(decoding: JSONEncoder().encode(changed), as: UTF8.self)
        for secret in ["event-raw-id", "revision-2", "deltatoken", "outlook@example.invalid", "synthetic"] {
            XCTAssertFalse(encoded.contains(secret))
        }
        let deletion = try session.editEvent(boxID: row.id)
        let deletedID = try await session.commit(deletion, deleting: true)
        XCTAssertNil(deletedID)
        XCTAssertNil(session.message)
        XCTAssertTrue(engine.displayEvents(for: 2026).isEmpty)
        XCTAssertTrue(try XCTUnwrap(CalendarEngine(cloudReadOnly: true).externalSnapshots.first).events.isEmpty)
        let calls = await fixture.calls
        XCTAssertEqual(calls.compactMap(\.httpMethod).filter { $0 != "GET" }, ["POST", "POST", "PATCH", "DELETE"])
        XCTAssertEqual(calls[9].value(forHTTPHeaderField: "If-Match"), "W/\"revision-1\"")
        XCTAssertEqual(calls[13].value(forHTTPHeaderField: "If-Match"), "W/\"revision-2\"")
    }
}

extension ProviderSessionTests {
    func testPickerKeepsNewGrantWhenTheFirstCalendarListFails() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture([(200, token), (200, profile), (503, [:]), list])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        let success = await connect(session)
        XCTAssertTrue(success)
        let account = try XCTUnwrap(session.accounts.first)
        XCTAssertEqual(session.problems[account.id], ProviderFailure.busy.errorDescription)
        await session.refresh()
        XCTAssertNil(session.problems[account.id])
        XCTAssertEqual(session.accounts.first?.calendars.first?.title, "Library")
    }

    func testCancelledBrowserAndFailedBrowserHaveDifferentRecoveryMessages() async throws {
        let engine = makeEngine()
        let fixture = try ProviderFixture([])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        let id = CalendarProvider.google.fixtureRegistration.clientID
        await session.connect(.google, clientID: id) { _, _ in throw CancellationError() }
        XCTAssertEqual(session.message, ProviderFailure.cancelled.errorDescription)
        await session.connect(.google, clientID: id) { _, _ in throw URLError(.badURL) }
        XCTAssertEqual(session.message, ProviderFailure.callback.errorDescription)
        let calls = await fixture.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testBearerNeverCrossesProvidersAndDefaultNamesCannotExposeRawIDs() async throws {
        let fixture = try ProviderFixture([])
        for provider in CalendarProvider.allCases {
            let client = fixture.client(provider)
            let other = provider == .google ? CalendarProvider.microsoft : .google
            do {
                _ = try await client.request(other.fixtureRegistration.identityEndpoint)
                XCTFail("Bearer left its provider")
            } catch { XCTAssertEqual(error as? ProviderFailure, .invalidResponse) }
            let raw = "sensitive-id@example.invalid"
            let source = ProviderCalendar(
                accountID: "opaque",
                sourceID: raw,
                title: raw,
                canEdit: true,
                isDefault: true
            )
            let window = ProviderWindow(
                calendar: source,
                range: Date() ..< Date.distantFuture,
                events: [:],
                cursor: nil
            )
            XCTAssertEqual(window.snapshot(provider: provider, receivedAt: Date()).title, provider.title)
        }
        let calls = await fixture.calls
        XCTAssertTrue(calls.isEmpty)
    }
}

extension ProviderSessionTests {
    func testStaleWriteReadbackKeepsPreviousDisplayAndForcesFullReload() async throws {
        for deleting in [false, true] {
            let engine = makeEngine()
            var updated = event
            updated["summary"] = "Revised"
            updated["etag"] = "\"2\""
            let mutation: ProviderFixture.Reply = deleting ? (204, [:]) : (200, updated)
            let current: ProviderFixture.Reply = (200, ["items": deleting ? [] : [updated], "nextSyncToken": "fresh"])
            let fixture = try ProviderFixture(signIn + [visible, (200, calendar), (200, event), mutation,
                                                        (200, ["items": [], "nextSyncToken": "stale"]), list, current])
            let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
            _ = await connect(session)
            let source = try XCTUnwrap(session.accounts.first?.calendars.first)
            await session.select(source)
            let before = engine.externalSnapshots
            let id = try XCTUnwrap(before.first?.events.first?.boxID)
            var edit = try session.editEvent(boxID: id)
            edit.draft.title = "Revised"
            let result = try await session.commit(edit, deleting: deleting)
            XCTAssertNil(result)
            XCTAssertEqual(session.problems[source.id], ProviderFailure.staleReadback.errorDescription)
            XCTAssertEqual(engine.externalSnapshots, before)
            XCTAssertThrowsError(try session.editEvent(boxID: id))
            await session.refresh()
            XCTAssertEqual(engine.externalSnapshots.first?.events.map(\.title), deleting ? [] : ["Revised"])
            let calls = await fixture.calls
            XCTAssertTrue(try XCTUnwrap(calls.last?.url?.query).contains("timeMin="))
            XCTAssertEqual(calls.filter { $0.httpMethod == (deleting ? "DELETE" : "PATCH") }.count, 1)
        }
    }

    func testMovingContinuationAcrossYearsReturnsOnlyTheVerifiedCanonicalBox() async throws {
        let engine = CalendarEngine()
        engine.syncMonitor.account = .connected("identity")
        engine.mainTz = "America/New_York"
        engine.year = 2026
        var first = event
        first["start"] = ["dateTime": "2026-12-31T23:00:00-05:00"]
        first["end"] = ["dateTime": "2027-01-01T01:00:00-05:00"]
        var moved = event
        moved["start"] = ["date": "2028-03-11"]
        moved["end"] = ["date": "2028-03-14"]
        moved["etag"] = "\"2\""
        let fixture = try ProviderFixture(signIn + [
            (200, ["items": [first], "nextSyncToken": "initial"]),
            (200, calendar), (200, first), (200, moved),
            (200, ["items": [moved], "nextSyncToken": "complete"]),
        ])
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        let canonical = try XCTUnwrap(engine.imported.events.first?.id)
        let continuation = try XCTUnwrap(engine.imported.events.last?.id)
        XCTAssertNotEqual(continuation, canonical)
        var edit = try session.editEvent(boxID: continuation)
        edit.draft.allDay = true
        edit.draft.start = try ProviderDates.day("2028-03-11")
        edit.draft.end = try ProviderDates.day("2028-03-14")
        let saved = try await session.commit(edit)
        XCTAssertEqual(saved, canonical)
        XCTAssertNil(session.message)
        XCTAssertFalse(engine.itemExists(continuation))
        XCTAssertTrue(engine.itemExists(canonical))
        XCTAssertEqual(engine.imported.bands.first?.year, 2028)
        try engine.revealAndSelect(id: XCTUnwrap(saved))
        XCTAssertEqual(engine.selectedId, canonical)
    }
}

extension ProviderSessionTests {
    func testDisappearingEventDuringPreflightBlocksBothEditAndDelete() async throws {
        for deleting in [false, true] {
            let engine = makeEngine()
            let fixture = try ProviderFixture(signIn + [
                visible,
                (200, calendar),
                (200, event),
                (412, [:]),
            ]) { ordinal in
                if ordinal == 6 {
                    await MainActor.run {
                        guard let copy = engine.externalSnapshots.first else { return }
                        engine.syncMonitor.externalSnapshots = [
                            .init(provider: copy.provider, accountID: copy.accountID, calendarID: copy.calendarID,
                                  title: copy.title, receivedAt: copy.receivedAt.addingTimeInterval(1),
                                  from: copy.from, to: copy.to, events: []),
                        ]
                    }
                }
            }
            let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
            _ = await connect(session)
            let source = try XCTUnwrap(session.accounts.first?.calendars.first)
            await session.select(source)
            let id = try XCTUnwrap(engine.externalSnapshots.first?.events.first?.boxID)
            var edit = try session.editEvent(boxID: id)
            edit.draft.title = "No longer valid"
            do {
                try await session.commit(edit, deleting: deleting)
                XCTFail("Stale write was accepted")
            } catch { XCTAssertEqual(error as? ProviderFailure, .conflict) }
            let calls = await fixture.calls
            XCTAssertTrue(calls.allSatisfy { $0.httpMethod == "GET" || $0.url?.host == "oauth2.googleapis.com" })
            XCTAssertEqual(calls.count, 6)
        }
    }
}

/// Enter the same session during a suspended preflight without timing sleeps.
@MainActor
private final class OverlappingProviderEdit {
    weak var session: ProviderCalendarSession?
    var edit: ProviderEventEdit?
    var failure: ProviderFailure?

    func submit() async {
        guard let session, let edit else { return XCTFail("Missing simultaneous edit") }
        do {
            try await session.commit(edit)
            XCTFail("Two concurrent writes were accepted")
        } catch { failure = error as? ProviderFailure }
    }
}

extension ProviderSessionTests {
    func testConcurrentSaveRejectsTheSecondWriteAndAnOldEditorCannotOverwriteTheFirst() async throws {
        let engine = makeEngine()
        let competing = OverlappingProviderEdit()
        var updated = event
        updated["summary"] = "First edit"
        updated["etag"] = "\"2\""
        let fixture = try ProviderFixture(signIn + [
            visible, (200, calendar), (200, event), (200, updated),
            (200, ["items": [updated], "nextSyncToken": "after"]),
        ]) { ordinal in
            if ordinal == 6 {
                await competing.submit()
            }
        }
        let session = ProviderCalendarSession(engine: engine, vault: MemoryProviderVault(), transport: fixture)
        _ = await connect(session)
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        await session.select(source)
        let id = try XCTUnwrap(engine.externalSnapshots.first?.events.first?.boxID)
        var first = try session.editEvent(boxID: id)
        var second = first
        first.draft.title = "First edit"
        second.draft.title = "Old editor"
        competing.session = session
        competing.edit = second
        let saved = try await session.commit(first)
        XCTAssertEqual(saved, id)
        XCTAssertEqual(competing.failure, .busy)
        do {
            try await session.commit(second)
            XCTFail("A stale editor made another request")
        } catch { XCTAssertEqual(error as? ProviderFailure, .conflict) }
        let calls = await fixture.calls
        XCTAssertEqual(calls.count, 8)
        XCTAssertEqual(calls.filter { $0.httpMethod == "PATCH" }.count, 1)
        XCTAssertEqual(engine.externalSnapshots.first?.events.first?.title, "First edit")
    }
}
