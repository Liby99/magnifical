import CalendarEngine
@testable import CalendarRender
import XCTest

@MainActor
final class TaskEditingTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let key = "2026-12-15"

    override func setUp() {
        super.setUp()
        setenv("CC_DEMO_DATADIR", folder.path, 1)
    }

    override func tearDown() {
        unsetenv("CC_DEMO_DATADIR")
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    func testDelayedDashboardTapDoesNotCompleteADifferentTaskAtSamePosition() throws {
        let engine = CalendarEngine()
        engine.setDailyNote(key, "- [ ] Buy tickets")
        let captured = try XCTUnwrap(engine.todoFeed(today: key).first)
        engine.setDailyNote(key, "- [ ] Buy fruit\n- [ ] Buy tickets")
        NativeDashPanel.toggleTodo(engine, captured)
        XCTAssertEqual(engine.dailyNote(key), "- [ ] Buy fruit\n- [ ] Buy tickets")
        XCTAssertEqual(engine.todoFeed(today: key).first(where: { $0.line == 1 })?.raw, "- [ ] Buy fruit")
    }

    func testOneDashboardToggleIsOneUndoAndDoesNotBlockNewEdits() throws {
        let engine = CalendarEngine()
        engine.setDailyNote(key, "- [ ] Morning train")
        let row = try XCTUnwrap(engine.todoFeed(today: key).first)
        NativeDashPanel.toggleTodo(engine, row)
        XCTAssertTrue(engine.dailyNote(key).hasPrefix("- [x] Morning train done:"))
        engine.undo()
        XCTAssertEqual(engine.dailyNote(key), "- [ ] Morning train")
        engine.redo()
        XCTAssertTrue(engine.dailyNote(key).hasPrefix("- [x] Morning train done:"))
    }

    func testEventTaskIgnoresStaleLineEvenIfItStillBelongsToSameEvent() throws {
        let engine = CalendarEngine()
        let id = engine.createTimedEvent(year: 2026, month: 11, day: 15,
                                         startHour: 10, endHour: 11, title: "Visit", color: "blue")
        engine.setNotes(id, "- [ ] Call ahead")
        let previous = try XCTUnwrap(engine.todoFeed(today: key).first)
        engine.setNotes(id, "- [ ] Check in")
        NativeDashPanel.rewriteTodoLine(engine, previous) { TodoIndex.removeTodoLine($0, line: $1) }
        XCTAssertEqual(engine.notes(id), "- [ ] Check in")
    }

    func testSelectedTasksRefreshAsOneUndoableChange() {
        let engine = CalendarEngine()
        let before = "- [ ] Morning train\n- [ ] Evening ferry"
        engine.setDailyNote(key, before)
        let rows = engine.todoFeed(today: key)
        let anchors = Set(rows.map { NativeDashPanel.anchor($0) })
        XCTAssertEqual(anchors.count, 2)
        NativeDashPanel.toggleSelected(engine, target: true, anchors: anchors)
        XCTAssertEqual(engine.todoFeed(today: key).filter(\.done).count, 2)
        engine.undo()
        XCTAssertEqual(engine.dailyNote(key), before)
    }
}
