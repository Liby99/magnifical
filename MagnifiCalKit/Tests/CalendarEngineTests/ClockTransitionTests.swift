@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class ClockTransitionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    func testActualInstantChoosesTheOffsetOnTransitionDays() {
        let ny = "America/New_York"
        // The transition is already over at 03:30 local but has not yet occurred at 03:30 UTC.
        let march = DeadlineTZ.convertWall(2026, 2, 8, 3.5, from: ny, to: "UTC")
        XCTAssertEqual(march.hour, 7.5, accuracy: 0.001)
        let november = DeadlineTZ.convertWall(2026, 10, 1, 2.5, from: ny, to: "UTC")
        XCTAssertEqual(november.hour, 7.5, accuracy: 0.001)
        let first = DeadlineTZ.convertWall(2026, 10, 1, 1.5, from: ny, to: "UTC")
        XCTAssertEqual(first.hour, 5.5, accuracy: 0.001)
        let la = DeadlineTZ.convertWall(2026, 2, 8, 3.5, from: ny, to: "America/Los_Angeles")
        XCTAssertEqual(la.day, 7)
        XCTAssertEqual(la.hour, 23.5, accuracy: 0.001)
        let end = DeadlineTZ.convertWall(2026, 2, 7, 27.5, from: ny, to: "UTC")
        XCTAssertEqual(end.day, 8)
        XCTAssertEqual(end.hour, 7.5, accuracy: 0.001)
    }

    func testEqualOffsetsBeforeClockChangeCannotHideAnHourShift() {
        let engine = CalendarEngine()
        engine.mainTz = "America/Bogota"
        let event = TimedEvent(id: "e", year: 2026, month: 2, day: 8, startHour: 3.5, endHour: 4.5,
                               title: "Train", color: "blue", anchorTz: "America/New_York")
        let display = engine.displayEvent(event)
        XCTAssertEqual(display.startHour, 2.5)
        XCTAssertEqual(engine.anchorEvent(display), event)
        let due = Deadline(id: "d", year: 2026, month: 2, day: 8, hour: 3.5, title: "Report",
                           color: "red", anchorTz: "America/New_York")
        XCTAssertEqual(engine.displayDeadline(due).hour, 2.5)
        XCTAssertEqual(engine.anchorDeadline(engine.displayDeadline(due)), due)
        XCTAssertNotNil(anchorRangeLabel(display, mainTz: engine.mainTz))
    }

    func testEndpointsAndInvitationsAgreeAcrossSpringAndAutumn() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        for (month, day, start, end, utcStart, utcEnd) in [(2, 8, 1.5, 3.5, 6.5, 7.5), (10, 1, 0.5, 2.5, 4.5, 7.5)] {
            let original = engine.newEntry(on: YMD(2026, month, day), hour: start)
            var draft = original
            draft.title = "Night shift"
            draft.zone = "America/New_York"
            draft.end = DeadlineTZ.instant(2026, month, day, end)
            let id = try engine.saveEntry(draft, original: original)
            let shown = try XCTUnwrap(engine.displayEvents(for: 2026).first { $0.id == id })
            XCTAssertEqual(shown.startHour, utcStart)
            XCTAssertEqual(shown.endHour, utcEnd)
            let saved = try XCTUnwrap(engine.items.events.first { $0.id == id })
            XCTAssertEqual(engine.anchorEvent(shown), saved)
            let invitation = try XCTUnwrap(engine.invitationOccurrence(for: id))
            XCTAssertEqual(invitation.start, DeadlineTZ.instant(2026, month, day, shown.startHour))
            XCTAssertEqual(invitation.end, DeadlineTZ.instant(2026, month, day, shown.endHour))
        }
    }

    func testNonexistentHourAndUnknownZoneCannotBeSaved() {
        let engine = CalendarEngine()
        let original = engine.newEntry(on: YMD(2026, 2, 8), hour: 2.5)
        var draft = original
        draft.title = "Skipped local time"
        draft.zone = "America/New_York"
        XCTAssertNotNil(draft.validationMessage)
        XCTAssertThrowsError(try engine.saveEntry(draft, original: original))
        draft.kind = .deadline
        XCTAssertNotNil(draft.validationMessage)
        draft.kind = .band
        XCTAssertNil(draft.validationMessage)
        draft.kind = .timed
        draft.zone = "Unknown/Missing"
        XCTAssertNotNil(draft.validationMessage)
        XCTAssertTrue(engine.items.events.isEmpty)
    }

    func testChangingDisplayZoneRebuildsCachedCalendarWithoutMovingSource() throws {
        let engine = CalendarEngine()
        engine.mainTz = "America/New_York"
        let original = engine.newEntry(on: YMD(2026, 2, 8), hour: 3.5)
        var draft = original
        draft.title = "First train"
        let id = try engine.saveEntry(draft, original: original)
        XCTAssertEqual(engine.displayEvents(for: 2026).first { $0.id == id }?.day, 8)
        let saved = try XCTUnwrap(engine.entryDraft(for: id))
        engine.mainTz = "America/Los_Angeles"
        let local = try XCTUnwrap(engine.displayEvents(for: 2026).first { $0.id == id })
        XCTAssertEqual(local.day, 7)
        XCTAssertEqual(local.startHour, 23.5)
        XCTAssertEqual(local.endHour, 24.5)
        XCTAssertEqual(engine.entryDraft(for: id), saved)
        XCTAssertEqual(engine.invitationOccurrence(for: id)?.start, DeadlineTZ.instant(2026, 2, 8, 7.5))
    }

    func testRepeatedHourIsVisibleAndSkippedEndTimeIsRejected() {
        let folded = DeadlineTZ.convertRange(2026, 10, 1, 5.5, 6.25, from: "UTC", to: "America/New_York")
        XCTAssertEqual(folded.start, 1.5)
        XCTAssertEqual(folded.end - folded.start, 0.75)
        let engine = CalendarEngine()
        var draft = engine.newEntry(on: YMD(2026, 2, 8), hour: 1.5)
        draft.title = "Shift"
        draft.zone = "America/New_York"
        XCTAssertNotNil(draft.validationMessage)
        draft.end = DeadlineTZ.instant(2026, 2, 8, 3.5)
        XCTAssertNil(draft.validationMessage)
    }

    func testZonePickerUsesTheEventDateAndOnlyOffersAutomaticForDisplay() throws {
        let options = CalendarTimezones.choices(forWallClock: DeadlineTZ.instant(2026, 2, 8, 3.5),
                                                including: "Europe/Lisbon")
        XCTAssertEqual(options.first?.id, "AOE")
        XCTAssertEqual(options.count, Set(options.map(\.id)).count)
        XCTAssertFalse(options.contains { $0.id == "auto" })
        XCTAssertTrue(options.contains { $0.id == "Europe/Lisbon" })
        let ny = try XCTUnwrap(options.first { $0.id == "America/New_York" })
        XCTAssertTrue(ny.label.contains("UTC−4"))
        XCTAssertTrue(ny.label.contains("Boston"))
        let display = CalendarTimezones.choices(forWallClock: nil, including: "America/New_York",
                                                now: DeadlineTZ.instant(2026, 0, 1, 0))
        XCTAssertEqual(display.first?.id, "auto")
        XCTAssertFalse(display.contains { $0.id == "AOE" })
        XCTAssertTrue(display.contains { $0.id == "America/New_York" && $0.label.contains("UTC−5") })
    }

    func testFixedZoneIsPreservedAcrossEditAndDisplayChanges() throws {
        let engine = CalendarEngine()
        engine.mainTz = "America/New_York"
        let original = engine.newEntry(on: YMD(2026, 0, 1), hour: 9)
        var draft = original
        draft.title = "Sakura meeting"
        draft.zone = "Asia/Tokyo"
        let id = try engine.saveEntry(draft, original: original)
        let stored = try XCTUnwrap(engine.entryDraft(for: id))
        XCTAssertEqual(stored.zone, "Asia/Tokyo")
        XCTAssertEqual(stored.start, original.start)
        let shown = try XCTUnwrap(engine.displayEvents(for: 2025).first { $0.id == id })
        XCTAssertEqual(shown.day, 31)
        XCTAssertEqual(shown.startHour, 19)
        engine.mainTz = "Asia/Kolkata"
        XCTAssertEqual(engine.displayEvents(for: 2026).first { $0.id == id }?.startHour, 5.5)
        XCTAssertEqual(engine.entryDraft(for: id), stored)
    }
}
