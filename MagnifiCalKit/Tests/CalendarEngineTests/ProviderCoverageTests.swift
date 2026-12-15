@testable import CalendarEngine
import XCTest

/// Already selected on this device. A date request must never send a write,
/// modify selection, launch sign-in or require edit access.
private struct CoverageVault: ProviderVault {
    let provider: CalendarProvider

    func read(scope: String) async throws -> [ProviderConnection] {
        let account = ExternalCalendarSnapshot.opaqueID(provider.rawValue, "fixture")
        return [.init(id: account, registration: provider.fixtureRegistration, label: "A",
                      refreshToken: "device-only",
                      selected: [ExternalCalendarSnapshot.opaqueID(account, "source-key"): "Library"])]
    }

    func write(_ connections: [ProviderConnection], scope: String) async throws {
        XCTFail("Unexpected grant change")
    }
}

@MainActor
final class ProviderCoverageTests: XCTestCase {
    typealias Object = [String: Any]
    typealias Reply = ProviderFixture.Reply

    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private let token: Reply = (200, ["access_token": "fixture", "token_type": "Bearer", "expires_in": 3600])
    private let graph = "https://graph.microsoft.com/v1.0/me/calendarView/delta?"

    private func list(_ provider: CalendarProvider) -> Reply {
        let source: Object = provider == .google ?
            ["id": "source-key", "summary": " Source-Key ", "accessRole": "reader"] :
            ["id": "source-key", "name": "Source-Key", "isDefaultCalendar": true, "canEdit": false]
        return (200, [provider == .google ? "items" : "value": [source]])
    }

    private func page(_ provider: CalendarProvider, _ items: [Object], more: Bool = false) -> Reply {
        if provider == .google {
            return (200, ["items": items, more ? "nextPageToken" : "nextSyncToken": more ? "page-two" : "cursor"])
        }
        return (200, ["value": items, more ? "@odata.nextLink" : "@odata.deltaLink":
                graph + (more ? "$skiptoken=page-two" : "$deltatoken=cursor")])
    }

    private func event(_ provider: CalendarProvider, id: String, year: Int, slot: Int? = nil) -> Object {
        let start = "\(year)-01-01T00:30:00Z"
        let end = "\(year)-01-01T01:30:00Z"
        var event: Object = ["id": id, "start": ["dateTime": start], "end": ["dateTime": end],
                             provider == .google ? "summary" : "subject": "Meeting \(year)"]
        if let slot {
            let original = "\(slot)-01-01T00:30:00Z"
            if provider == .google {
                event["recurringEventId"] = "raw-master"
                event["originalStartTime"] = ["dateTime": original]
            } else {
                event["seriesMasterId"] = "raw-master"
                event["originalStart"] = original
            }
        }
        return event
    }

    private func engine() -> CalendarEngine {
        let engine = CalendarEngine()
        engine.syncMonitor.account = .connected("identity")
        engine.year = engine.systemYear
        engine.onExternalCalendarSnapshot = { [weak engine] in engine?.syncMonitor.externalSnapshots = [$0] }
        return engine
    }

    func testPreviewIncludesTodayPreviousCoverageAndEveryInterveningDate() throws {
        let initial = try ProviderYearRefresh.years(today: 2026, displayed: 2015, previous: nil)
        XCTAssertEqual(initial, 2014 ... 2027)
        let previous = try ExternalCalendarSnapshot(provider: .google, accountID: "a", calendarID: "c",
                                                    title: "Work", receivedAt: Date(),
                                                    from: ProviderDates.day("2006-05-01"),
                                                    to: ProviderDates.day("2036-01-01"), events: [])
        let years = try ProviderYearRefresh.years(today: 2026, displayed: 2027, selected: 2015, previous: previous)
        XCTAssertEqual(years, 2006 ... 2035)
        let extended = try ProviderYearRefresh.years(today: 2026, displayed: 2027, selected: 2015,
                                                     previous: previous, include: ProviderDates.day("2035-12-31") ..<
                                                         ProviderDates.instant("2036-01-01T00:00:00.001Z"))
        XCTAssertEqual(extended, 2006 ... 2036)
        XCTAssertThrowsError(try ProviderYearRefresh.years(today: 2026, displayed: Int.min, previous: nil))
        XCTAssertThrowsError(try ProviderYearRefresh.years(
            today: 2026,
            displayed: 2024,
            selected: Int.max,
            previous: nil
        ))
    }

    func testPagedFullRefreshCoversGapDeduplicatesMovedOccurrencesAndKeepsEarlierYears() async throws {
        for provider in CalendarProvider.allCases {
            let engine = engine()
            let now = engine.systemYear
            let before = event(provider, id: "old-id", year: now, slot: now)
            let after = event(provider, id: "new-id", year: now - 7, slot: now)
            let existing = event(provider, id: "current", year: now + 1)
            let between = event(provider, id: "middle", year: now - 4)
            let fixture = try ProviderFixture([
                token, list(provider), page(provider, [before, existing]),
                page(provider, [before, existing], more: true),
                page(provider, [after, between]),
                page(provider, [existing, after, between]),
                list(provider), page(provider, []),
            ])
            let session = ProviderCalendarSession(engine: engine, vault: CoverageVault(provider: provider),
                                                  transport: fixture)
            await session.refresh()
            let source = try XCTUnwrap(session.accounts.first?.calendars.first)
            XCTAssertFalse(source.canEdit)
            XCTAssertEqual(source.title, provider.title)
            let id = try XCTUnwrap(engine.externalSnapshots.first?.events.first?.id)
            let earlier = try XCTUnwrap(session.planRefresh(source, around: now - 7))
            XCTAssertEqual(earlier.years, (now - 8) ... (now + 1))
            let success = await session.refresh(earlier)
            XCTAssertTrue(success)
            let first = try XCTUnwrap(engine.externalSnapshots.first)
            XCTAssertEqual(
                first.events.map(\.title),
                ["Meeting \(now - 7)", "Meeting \(now - 4)", "Meeting \(now + 1)"]
            )
            XCTAssertEqual(first.events.first?.id, id)
            XCTAssertEqual(first.from, try ProviderDates.day("\(now - 8)-01-01"))
            let later = try XCTUnwrap(session.planRefresh(source, around: now + 4))
            XCTAssertEqual(later.years, (now - 8) ... (now + 5))
            let expanded = await session.refresh(later)
            XCTAssertTrue(expanded)
            await session.refresh()
            let snapshot = try XCTUnwrap(engine.externalSnapshots.first)
            XCTAssertEqual(snapshot.events, first.events)
            XCTAssertEqual(snapshot.to, try ProviderDates.day("\(now + 6)-01-01"))
            let encoded = try String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self)
            for secret in ["source-key", "raw-master", "old-id", "new-id", "cursor", "page-two"] {
                XCTAssertFalse(encoded.lowercased().contains(secret))
            }
            let calls = await fixture.calls
            XCTAssertEqual(calls.count, 8)
            XCTAssertTrue(calls.dropFirst().allSatisfy { $0.httpMethod == "GET" })
            let firstQuery = try XCTUnwrap(calls[3].url?.query)
            XCTAssertTrue(firstQuery.contains("\(now - 8)-01-01T00:00:00Z"))
            XCTAssertTrue(firstQuery.contains("\(now + 2)-01-01T00:00:00Z"))
            XCTAssertTrue(try XCTUnwrap(calls[4].url?.query).contains("page-two"))
            XCTAssertTrue(try XCTUnwrap(calls[5].url?.query).contains("\(now - 8)-01-01T00:00:00Z"))
            XCTAssertTrue(try XCTUnwrap(calls.last?.url?.query).contains("cursor"))
        }
    }

    func testFailedSecondPagePreservesDisplayAndCursorAndManualRetryDoesAFullRead() async throws {
        for provider in CalendarProvider.allCases {
            let engine = engine()
            let now = engine.systemYear
            let original = event(provider, id: "one", year: now)
            let fixture = try ProviderFixture([
                token, list(provider), page(provider, [original]),
                page(provider, [event(provider, id: "one", year: now + 4)], more: true), (503, [:]),
                list(provider), page(provider, []), page(provider, []),
            ])
            let session = ProviderCalendarSession(engine: engine, vault: CoverageVault(provider: provider),
                                                  transport: fixture)
            await session.refresh()
            let source = try XCTUnwrap(session.accounts.first?.calendars.first)
            let plan = try XCTUnwrap(session.planRefresh(source, around: now + 4))
            let before = engine.externalSnapshots
            let success = await session.refresh(plan)
            XCTAssertFalse(success)
            XCTAssertEqual(engine.externalSnapshots, before)
            XCTAssertEqual(session.problems[source.id], ProviderFailure.busy.errorDescription)
            await session.refresh()
            XCTAssertEqual(engine.externalSnapshots.first?.events, before.first?.events)
            let same = try XCTUnwrap(session.planRefresh(source, around: now))
            let recovered = await session.refresh(same)
            XCTAssertTrue(recovered)
            XCTAssertTrue(try XCTUnwrap(engine.externalSnapshots.first).events.isEmpty)
            let calls = await fixture.calls
            XCTAssertTrue(try XCTUnwrap(calls[6].url?.query).contains("cursor"))
            XCTAssertTrue(try XCTUnwrap(calls[7].url?.query).contains("\(now - 1)-01-01T00:00:00Z"))
        }
    }

    func testCancellingAtTheLastPageDoesNotPublishAReplacementOrAdvanceTheCursor() async throws {
        // Exercise the actual atomic display store, including a fresh offline reader.
        let engine = CalendarEngine()
        engine.syncMonitor.account = .connected("identity")
        let now = engine.systemYear
        let fixture = try ProviderFixture([
            token, list(.google), page(.google, [event(.google, id: "old", year: now)]),
            page(.google, [event(.google, id: "new", year: now - 7)], more: true), page(.google, []),
            list(.google), page(.google, []),
        ]) { ordinal in
            if ordinal == 5 {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let session = ProviderCalendarSession(
            engine: engine,
            vault: CoverageVault(provider: .google),
            transport: fixture
        )
        await session.refresh()
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        let previous = engine.externalSnapshots
        let plan = try XCTUnwrap(session.planRefresh(source, around: now - 7))
        let request = Task { await session.refresh(plan) }
        let success = await request.value
        XCTAssertFalse(success)
        XCTAssertTrue(request.isCancelled)
        XCTAssertFalse(session.isBusy)
        XCTAssertNil(session.message)
        XCTAssertNil(session.problems[source.id])
        XCTAssertEqual(engine.externalSnapshots, previous)
        let reopened = CalendarEngine(cloudReadOnly: true)
        XCTAssertEqual(reopened.externalSnapshots, previous)
        XCTAssertEqual(reopened.externalSnapshots.first?.events.count, 1)
        await session.refresh()
        let calls = await fixture.calls
        XCTAssertTrue(try XCTUnwrap(calls.last?.url?.query).contains("syncToken=cursor"))
        XCTAssertEqual(engine.externalSnapshots.first?.events, previous.first?.events)
    }

    func testInFlightRemoteDeliveryInvalidatesLocalCursorAndStaleConfirmation() async throws {
        let engine = engine()
        let now = engine.systemYear
        let fixture = try ProviderFixture([
            token, list(.google), page(.google, []), page(.google, []),
            list(.google), page(.google, []),
        ]) { ordinal in
            if ordinal == 4 {
                await MainActor.run {
                    guard let old = engine.externalSnapshots.first else { return XCTFail("Missing initial refresh") }
                    let remote = ExternalCalendarSnapshot(provider: .google, accountID: old.accountID,
                                                          calendarID: old.calendarID, title: "Remote",
                                                          receivedAt: old.receivedAt.addingTimeInterval(0.001),
                                                          from: old.from, to: old.to, events: [])
                    engine.syncMonitor.externalSnapshots = [remote]
                }
            }
        }
        let session = ProviderCalendarSession(
            engine: engine,
            vault: CoverageVault(provider: .google),
            transport: fixture
        )
        await session.refresh()
        let source = try XCTUnwrap(session.accounts.first?.calendars.first)
        let plan = try XCTUnwrap(session.planRefresh(source, around: now + 4))
        let result = await session.refresh(plan)
        XCTAssertFalse(result)
        XCTAssertEqual(session.problems[source.id], ProviderFailure.coverageChanged.errorDescription)
        XCTAssertEqual(engine.externalSnapshots.first?.title, "Remote")
        await session.refresh()
        engine.year = now + 8
        let stale = await session.refresh(plan)
        XCTAssertFalse(stale)
        engine.syncMonitor.removedExternalCalendars[source.id] = Date()
        XCTAssertNil(session.planRefresh(source, around: now))
        let calls = await fixture.calls
        XCTAssertEqual(calls.count, 6)
        XCTAssertTrue(try XCTUnwrap(calls[5].url?.query).contains("timeMin="))
    }
}
