@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class YearBoundaryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private func saveTrip(_ engine: CalendarEngine, repeats: Bool) throws -> String {
        let original = engine.newEntry(on: YMD(2026, 11, 30))
        var draft = original
        draft.kind = .band
        draft.title = "New Year trip"
        draft.track = 2
        draft.end = original.start.addingTimeInterval(3 * 86400)
        draft.notes = "Boarding pass"
        if repeats {
            draft.recurrence = Repeat(kind: "yearly")
        }
        return try engine.saveEntry(draft, original: original)
    }

    func testAllDayContinuationInJanuaryResolvesToOneStoredTrip() throws {
        let engine = CalendarEngine()
        let id = try saveTrip(engine, repeats: false)
        let reopened = CalendarEngine()
        let head = try XCTUnwrap(reopened.displayBands(for: 2026).first { $0.id == id })
        let tail = try XCTUnwrap(reopened.displayBands(for: 2027).first { sourceId(of: $0.id) == id })
        XCTAssertEqual(head.endDay, 31)
        XCTAssertEqual(tail.month, 0)
        XCTAssertEqual(tail.startDay, 1)
        XCTAssertEqual(tail.endDay, 2)
        XCTAssertEqual(tail.track, head.track)
        XCTAssertNotEqual(tail.id, head.id)
        XCTAssertEqual(reopened.entryDraft(for: tail.id), reopened.entryDraft(for: id))
        XCTAssertEqual(reopened.entryDraft(for: tail.id)?.notes, "Boarding pass")
        XCTAssertEqual(reopened.invitationOccurrence(for: tail.id), reopened.invitationOccurrence(for: id))
        XCTAssertEqual(reopened.bandsTouchingMonth(2027, 0).map(\.id), [tail.id])
        XCTAssertTrue(reopened.displayBands(for: 2028).isEmpty)
        XCTAssertEqual(reopened.syncSnapshot().bands.count, 1)
        XCTAssertEqual(reopened.syncSnapshot().bands.first?.endDay, 33)
    }

    func testYearlyContinuationSharesDeleteScopeAndInvitationWithDecember() throws {
        let engine = CalendarEngine()
        let id = try saveTrip(engine, repeats: true)
        let key = occKey(id, YMD(2027, 11, 30))
        let head = try XCTUnwrap(engine.displayBands(for: 2027).first { $0.id == key })
        let tail = try XCTUnwrap(engine.displayBands(for: 2028).first { occurrenceKey(of: $0.id) == key })
        XCTAssertEqual(head.endDay, 31)
        XCTAssertEqual(tail.month, 0)
        XCTAssertEqual(tail.endDay, 2)
        XCTAssertEqual(engine.bandOccurrenceRange(tail.id)?.start, YMD(2027, 11, 30))
        XCTAssertEqual(engine.bandOccurrenceRange(tail.id)?.end, YMD(2028, 0, 2))
        XCTAssertEqual(engine.invitationOccurrence(for: tail.id), engine.invitationOccurrence(for: head.id))
        let target = engine.deleteTarget(for: tail.id)
        XCTAssertFalse(target.atBase)
        XCTAssertEqual(target.occKey, key)
        engine.deleteOccurrence(target.id, target.occKey)
        XCTAssertFalse(engine.displayBands(for: 2027).contains { $0.id == key })
        XCTAssertFalse(engine.displayBands(for: 2028).contains { occurrenceKey(of: $0.id) == key })
        XCTAssertTrue(engine.displayBands(for: 2028).contains { $0.month == 11 })
        XCTAssertTrue(engine.displayBands(for: 2027).contains { $0.month == 0 })
    }

    func testSpanCoveringLeapYearHasNoPhantomDay() throws {
        let engine = CalendarEngine()
        let original = engine.newEntry(on: YMD(2027, 11, 31))
        var draft = original
        draft.kind = .band
        draft.title = "Sabbatical"
        draft.end = DeadlineTZ.instant(2029, 0, 2, 0)
        let id = try engine.saveEntry(draft, original: original)
        let leap = try XCTUnwrap(engine.displayBands(for: 2028).first)
        XCTAssertEqual(sourceId(of: leap.id), id)
        XCTAssertEqual(leap.endDay, 366)
        XCTAssertEqual(engine.bandsTouchingMonth(2028, 11).count, 1)
        let january = try XCTUnwrap(engine.displayBands(for: 2029).first)
        XCTAssertEqual(january.endDay, 2)
        XCTAssertNotEqual(leap.id, january.id)
        XCTAssertTrue(engine.displayBands(for: 2030).isEmpty)
    }

    func testTimedTailIsTappableOnTheCorrectJanuaryFirst() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        let original = engine.newEntry(on: YMD(2026, 11, 31), hour: 23.5)
        var draft = original
        draft.title = "Fireworks"
        draft.end = original.start.addingTimeInterval(7200)
        let id = try engine.saveEntry(draft, original: original)
        let first = try XCTUnwrap(engine.eventsOn(2026, 11, 31).first { $0.id == id })
        XCTAssertEqual(first.endHour, 24)
        XCTAssertTrue(engine.eventsOn(2026, 0, 1).isEmpty)
        let tail = try XCTUnwrap(engine.eventsOn(2027, 0, 1).first { $0.id == id })
        XCTAssertEqual(tail.startHour, 0)
        XCTAssertEqual(tail.endHour, 1.5)
        XCTAssertEqual(tail.year, 2027)
        XCTAssertTrue(engine.displayEvents(for: 2027).isEmpty)
        XCTAssertEqual(engine.entryDraft(for: tail.id)?.start, original.start)
    }

    func testImportedAndRepeatingTailsStayInTheirOwnYear() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        engine.imported.events = [
            TimedEvent(id: "external-fireworks", year: 2026, month: 11, day: 31, startHour: 23,
                       endHour: 25, title: "Fireworks", color: "blue"),
        ]
        let original = engine.newEntry(on: YMD(2026, 11, 31), hour: 23.5)
        var draft = original
        draft.title = "New Year ferry"
        draft.recurrence = Repeat(kind: "yearly", n: 1)
        let id = try engine.saveEntry(draft, original: original)
        for year in [2026, 2027, 2028] {
            let day = engine.eventsOn(year, 0, 1)
            XCTAssertTrue(day.allSatisfy { $0.year == year && $0.startHour == 0 })
            switch year {
            case 2026: XCTAssertTrue(day.isEmpty)
            case 2027: XCTAssertEqual(Set(day.map(\.id)), [id, "external-fireworks"])
            default: XCTAssertEqual(day.map(\.id), [occKey(id, YMD(2027, 11, 31))])
            }
        }
    }
}
