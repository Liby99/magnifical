@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class EntryDraftTests: XCTestCase {
    override func setUp() {
        super.setUp(); redirectStoreToTemp()
    }

    override func tearDown() {
        unsetenv("CC_DEMO_DATADIR"); super.tearDown()
    }

    func testRoundTripAllKindsAndUndo() throws {
        for kind in CalendarEntryDraft.Kind.allCases {
            let e = CalendarEngine()
            let initial = e.newEntry(on: YMD(2028, 1, 29), hour: 23.5)
            var new = initial
            new.title = "Planning"
            new.notes = "## Agenda\n- [ ] Share the notes #team"
            new.kind = kind
            new.recurrence = Repeat(kind: "weekly", until: "2028-04-02")
            let id = try e.saveEntry(new, original: initial)
            let saved = try XCTUnwrap(e.entryDraft(for: id))
            XCTAssertEqual(saved.kind, kind)
            XCTAssertEqual(saved.startISO, "2028-02-29")
            XCTAssertEqual(saved.notes, new.notes)
            XCTAssertEqual(saved.recurrence, new.recurrence)
            XCTAssertEqual(CalendarEngine().entryDraft(for: id), saved)
            if kind == .timed {
                XCTAssertEqual(saved.end, new.end)
            }
            var edit = saved
            edit.title = "Revised"
            edit.color = "purple"
            _ = try e.saveEntry(edit, original: saved)
            XCTAssertEqual(e.entryDraft(for: id)?.title, "Revised")
            e.undo()
            XCTAssertEqual(e.entryDraft(for: id), saved)
            e.undo()
            XCTAssertNil(e.entryDraft(for: id))
            e.flushPendingEdits()
        }
    }

    func testRejectStaleFormOrWrongCalendar() throws {
        let e = CalendarEngine()
        let id = e.createTimedEvent(year: 2026, month: 2, day: 10, startHour: 8, endHour: 9, title: "Original",
                                    color: "green", anchorTz: "Asia/Tokyo")
        let before = try XCTUnwrap(e.entryDraft(for: id))
        XCTAssertEqual(before.zone, "Asia/Tokyo")
        var edit = before
        edit.notes = "Draft"
        _ = e.updateItem(id: id, title: "Remote")
        XCTAssertThrowsError(try e.saveEntry(edit, original: before))
        XCTAssertEqual(e.entryDraft(for: id)?.title, "Remote")
        _ = e.createCalendar(named: "Other")
        XCTAssertThrowsError(try e.saveEntry(edit, original: before))
        XCTAssertNil(e.entryDraft(for: id))
        XCTAssertNil(e.entryDraft(for: "apple-source"))
    }

    func testInvalidDatesAndDuplicateSubmissionDoNotMutate() throws {
        let e = CalendarEngine()
        let original = e.newEntry()
        var draft = original
        XCTAssertThrowsError(try e.saveEntry(draft, original: original))
        draft.title = "Workshop"
        draft.end = draft.start
        XCTAssertThrowsError(try e.saveEntry(draft, original: original))
        XCTAssertFalse(e.canUndo)
        draft.kind = .band
        try e.saveEntry(draft, original: original)
        XCTAssertThrowsError(try e.saveEntry(draft, original: original))
        XCTAssertEqual(e.items.bands.count, 1)
    }

    func testScopeNotePreservesConflicts() throws {
        let e = CalendarEngine()
        let cal = e.activeCalendarId
        for key in ["2026-05-02", "week:2026-05-03", "month:2026-05"] {
            try e.saveScopeNote(key: key, calendarID: cal, original: "", text: "New")
            XCTAssertThrowsError(try e.saveScopeNote(key: key, calendarID: cal, original: "", text: "Stale"))
            XCTAssertEqual(e.dailyNote(key), "New")
            e.undo()
            XCTAssertEqual(e.dailyNote(key), "")
        }
        e.flushPendingEdits()
    }
}
