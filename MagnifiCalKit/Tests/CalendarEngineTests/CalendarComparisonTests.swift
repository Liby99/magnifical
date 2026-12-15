@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class CalendarComparisonTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    func testRecordOrderAndEmptyMetadataDoNotAffectComparison() throws {
        let first = TimedEvent(id: "a", year: 2027, month: 0, day: 1, startHour: 8, endHour: 9,
                               title: "Confidential meeting", color: "blue", anchorTz: "Asia/Tokyo")
        var other = first
        other.id = "b"
        other.day = 4
        let mac = PersistedState(events: [first, other], bands: [], deadlines: [],
                                 rich: ["a": RichFields(notes: "Private notes")])
        var phone = mac
        phone.events.reverse()
        phone.rich?["b"] = RichFields()
        phone.dailyNotes = ["2027-01-02": ""]
        let baseline = try CalendarComparison.build(calendar: "main", state: mac, sources: [])
        XCTAssertEqual(baseline, try CalendarComparison.build(calendar: "main", state: phone, sources: []))
        XCTAssertNotEqual(
            baseline.code,
            try CalendarComparison.build(calendar: "second", state: phone, sources: []).code
        )
        XCTAssertFalse(String(reflecting: baseline).contains("Confidential meeting"))
        XCTAssertFalse(String(reflecting: baseline).contains("Private notes"))
        XCTAssertEqual(baseline.code.filter(\.isHexDigit).count, 12)

        // Two devices can have the same counts and still hold different events.
        phone.events[0].startHour = 7
        let changed = try CalendarComparison.build(calendar: "main", state: phone, sources: [])
        XCTAssertNotEqual(baseline.code, changed.code)
        XCTAssertEqual(changed.local.first?.count, baseline.local.first?.count)
        XCTAssertNotEqual(changed.local.first?.code, baseline.local.first?.code)
        XCTAssertEqual(changed.local.dropFirst(), baseline.local.dropFirst())
    }

    func testChangedNotesAndRecurrenceAffectOnlyTheirGroups() throws {
        let item = BandEvent(id: "trip", year: 2026, month: 4, track: 0, startDay: 15,
                             endDay: 19, title: "Trip", color: "green")
        var state = PersistedState(events: [], bands: [item], deadlines: [])
        let original = try CalendarComparison.build(calendar: "main", state: state, sources: [])
        state.rich = [item.id: RichFields(repeatJSON: #"{"kind":"yearly","n":1}"#)]
        state.dailyNotes = ["2026-05-15": "synthetic notes"]
        let after = try CalendarComparison.build(calendar: "main", state: state, sources: [])
        let different = zip(original.local, after.local).filter { $0 != $1 }.map(\.0.id)
        XCTAssertEqual(different, ["details", "notes"])
        XCTAssertNotEqual(original.code, after.code)
    }

    func testOfflineComparisonIgnoresDisplayZoneAndCredentialState() async throws {
        let mac = CalendarEngine()
        mac.mainTz = "Asia/Tokyo"
        let initial = mac.newEntry(on: YMD(2026, 0, 1), hour: 9)
        var meeting = initial
        meeting.title = "Ferry"
        meeting.notes = "Private details"
        _ = try mac.saveEntry(meeting, original: initial)
        let first = try await mac.calendarComparison()
        let phone = CalendarEngine(cloudReadOnly: true)
        phone.mainTz = "America/New_York"
        XCTAssertEqual(phone.displayEvents(for: 2025).first?.day, 31)
        let second = try await phone.calendarComparison()
        XCTAssertEqual(first, second)
        XCTAssertFalse(String(reflecting: second).contains("Ferry"))
        XCTAssertFalse(String(reflecting: second).contains("Private details"))
    }

    func testCopiesIgnorePageOrderAndFetchTimesButDetectHolesAndMoves() throws {
        typealias Snapshot = ExternalCalendarSnapshot
        let start = DeadlineTZ.instant(2026, 0, 1, 0)
        let first = Snapshot.Event(id: "A", title: "Meeting", start: start, end: start.addingTimeInterval(3600))
        let next = Snapshot.Event(id: "B", title: "Concert", start: start.addingTimeInterval(4 * 86400),
                                  end: start.addingTimeInterval(4 * 86400 + 1800))
        func copy(_ offset: Double, _ events: [Snapshot.Event]) -> Snapshot {
            Snapshot(provider: .google, accountID: "private-account", calendarID: "source", title: "Work",
                     receivedAt: start.addingTimeInterval(offset), from: start,
                     to: start.addingTimeInterval(5 * 86400), events: events)
        }
        let local = PersistedState(events: [], bands: [], deadlines: [])
        func report(_ source: Snapshot) throws -> CalendarComparison {
            try CalendarComparison.build(calendar: "main", state: local, sources: [source])
        }
        let baseline = try report(copy(200, [first, next]))
        XCTAssertEqual(baseline, try report(copy(240, [next, first])))
        XCTAssertFalse(String(reflecting: baseline).contains("private-account"))
        XCTAssertFalse(String(reflecting: baseline).contains("Concert"))
        let moved = Snapshot.Event(
            id: "A",
            title: first.title,
            start: first.start,
            end: first.end.addingTimeInterval(60)
        )
        XCTAssertNotEqual(try report(copy(240, [next, moved])).code, baseline.code)
        var incomplete = copy(240, [first, next])
        incomplete.refreshWindows = [
            .init(from: start, to: start.addingTimeInterval(86400), refreshed: incomplete.receivedAt),
            .init(from: next.start, to: incomplete.to, refreshed: incomplete.receivedAt),
        ]
        let check = try report(incomplete)
        XCTAssertEqual(check.copies.first?.gaps, 1)
        XCTAssertEqual(check.copies.first?.count, 2)
        XCTAssertNotEqual(check.code, baseline.code)
        XCTAssertEqual(check.local, baseline.local)
    }

    func testDeveloperCensusDoesNotLeakNamesOrUnrecognizedIdentifiers() throws {
        let engine = CalendarEngine()
        let privateId = try XCTUnwrap(engine.createCalendar(named: "Offsite medical conference"))
        engine.items.events.append(TimedEvent(id: "privatePrefix-contact", year: 2026, month: 0, day: 1,
                                              startHour: 7, endHour: 10, title: "Private event", color: "blue"))
        let report = try JSONSerialization.data(withJSONObject: engine.storeCensus())
        let json = String(decoding: report, as: UTF8.self)
        XCTAssertFalse(json.contains(privateId))
        XCTAssertFalse(json.contains("privatePrefix"))
        XCTAssertFalse(json.contains("Offsite medical conference"))
        XCTAssertFalse(json.contains("Private event"))
        XCTAssertTrue(json.contains("savedOccurrences"))
    }
}
