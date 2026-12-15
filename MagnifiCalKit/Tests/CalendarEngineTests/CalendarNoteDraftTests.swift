@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class CalendarNoteDraftTests: XCTestCase {
    private let stamp = "2028-03-07T11:26:01"

    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private func addSeries(_ engine: CalendarEngine) throws -> String {
        let blank = engine.newEntry(on: YMD(2028, 1, 29), hour: 12)
        var draft = blank
        draft.title = "Weekly planning"
        draft.notes = "- [ ] Check supplies"
        draft.recurrence = Repeat(kind: "weekly", until: "2028-04-05")
        return try engine.saveEntry(draft, original: blank)
    }

    func testOccurrenceAnnotationSurvivesRestartAndDoesNotReplaceSeries() throws {
        let engine = CalendarEngine()
        let id = try addSeries(engine)
        let key = id + "@2028-2-7"
        let initial = try XCTUnwrap(engine.itemNoteDraft(for: key + "~p#seg2", occurrence: true))
        XCTAssertEqual(initial.id, key)
        XCTAssertEqual(initial.text, "")
        try engine.saveNote(initial, text: "- [ ] Buy tickets")
        let stored = try XCTUnwrap(engine.itemNoteDraft(for: key, occurrence: true))
        try engine.toggleNoteTask(stored, line: 1, stamp: stamp)
        let again = CalendarEngine()
        XCTAssertEqual(again.occNote(id, key), "- [x] Buy tickets done:" + stamp)
        XCTAssertEqual(again.itemNoteDraft(for: key)?.text, "- [ ] Check supplies")
        XCTAssertEqual(again.itemNoteDraft(for: id, occurrence: true)?.text, "")
        XCTAssertEqual(again.itemNoteDraft(for: id + "@2028-2-14", occurrence: true)?.text, "")
        engine.undo()
        XCTAssertEqual(engine.occNote(id, key), stored.text)
        engine.undo()
        XCTAssertEqual(engine.occNote(id, key), "")
        XCTAssertEqual(engine.notes(id), "- [ ] Check supplies")
    }

    func testScopeTaskKeepsPhysicalLineAndRejectsDelayedTap() throws {
        let engine = CalendarEngine()
        let key = "week:2028-03-05"
        let text = "# Before\n\n- [ ] Buy tickets\n\n    * [ ] Buy tickets"
        try engine.saveNote(engine.scopeNoteDraft(key: key), text: text)
        let note = engine.scopeNoteDraft(key: key)
        try engine.toggleNoteTask(note, line: 5, stamp: stamp)
        XCTAssertEqual(engine.dailyNote(key), "# Before\n\n- [ ] Buy tickets\n\n    * [x] Buy tickets done:" + stamp)
        XCTAssertThrowsError(try engine.toggleNoteTask(note, line: 3, stamp: stamp))
        let edited = engine.scopeNoteDraft(key: key)
        try engine.toggleNoteTask(edited, line: 5, stamp: stamp)
        XCTAssertEqual(engine.dailyNote(key), text)
        engine.undo()
        XCTAssertEqual(engine.dailyNote(key), edited.text)
    }

    func testStaleSeriesAndOccurrenceCannotOverwriteAnotherDevice() throws {
        let engine = CalendarEngine()
        let id = try addSeries(engine)
        let key = id + "@2028-2-7"
        let oldOccurrence = try XCTUnwrap(engine.itemNoteDraft(for: key, occurrence: true))
        engine.setOccNote(id, key, "A new location")
        XCTAssertThrowsError(try engine.saveNote(oldOccurrence, text: "Stale"))
        let oldSeries = try XCTUnwrap(engine.itemNoteDraft(for: key))
        engine.setNotes(id, "- [ ] Different task")
        XCTAssertThrowsError(try engine.toggleNoteTask(oldSeries, line: 1, stamp: stamp))
        XCTAssertEqual(engine.notes(id), "- [ ] Different task")
        let now = try XCTUnwrap(engine.itemNoteDraft(for: key, occurrence: true))
        engine.deleteOccurrence(id, key)
        XCTAssertThrowsError(try engine.saveNote(now, text: "No longer scheduled"))
        XCTAssertEqual(engine.occNote(id, key), "A new location")
        let remaining = try XCTUnwrap(engine.itemNoteDraft(for: id))
        _ = engine.createCalendar(named: "Other")
        XCTAssertThrowsError(try engine.saveNote(remaining, text: "Wrong calendar"))
        XCTAssertNil(engine.itemNoteDraft(for: id))
    }

    func testReadOnlyAndManagedTasksStayUnchanged() throws {
        let engine = CalendarEngine()
        let key = "month:2028-03"
        let text = "<!-- magnifical:import:begin -->\n- [ ] Vendor\n<!-- magnifical:import:end -->\n- [ ] User"
        try engine.saveNote(engine.scopeNoteDraft(key: key), text: text)
        let note = engine.scopeNoteDraft(key: key)
        XCTAssertThrowsError(try engine.toggleNoteTask(note, line: 2, stamp: stamp))
        XCTAssertEqual(engine.dailyNote(key), text)
        let viewer = CalendarEngine(cloudReadOnly: true)
        XCTAssertThrowsError(try viewer.toggleNoteTask(note, line: 4, stamp: stamp))
        XCTAssertEqual(viewer.dailyNote(key), text)
    }
}
