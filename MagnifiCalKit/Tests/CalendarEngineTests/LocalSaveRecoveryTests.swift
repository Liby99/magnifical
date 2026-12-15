@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class LocalSaveRecoveryTests: XCTestCase {
    private let fm = FileManager.default

    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private func file(_ id: String) -> URL {
        calendarDir(id).appendingPathComponent("data.json")
    }

    func testUnreadableCalendarIsNotReplacedWithAnEmptyOne() throws {
        let valid = CalendarEngine()
        let url = file(valid.activeCalendarId)
        let initial = valid.newEntry(on: YMD(2027, 1, 9), hour: 10)
        var draft = initial
        draft.title = "Before interruption"
        let id = try valid.saveEntry(draft, original: initial)
        let original = try Data(contentsOf: url)
        let damaged = Data(original.prefix(original.count / 2))
        try damaged.write(to: url, options: .atomic)
        let other = CalendarEngine()
        XCTAssertNotNil(other.syncMonitor.syncIssue)
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        other.flushPendingEdits()
        other.applyRemote(dailyNotes: ["2027-02-09": "Incoming"])
        other.persistNow()
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        try original.write(to: url, options: .atomic)
        other.refreshConnectivity()
        XCTAssertNil(other.syncMonitor.syncIssue)
        XCTAssertEqual(other.items.events.first?.id, id)
        XCTAssertNil(other.items.dailyNotes["2027-02-09"])
    }

    func testFailedSaveKeepsEditAndJournalInMemoryUntilDurable() throws {
        let engine = CalendarEngine()
        let first = engine.activeCalendarId
        let other = try XCTUnwrap(engine.createCalendar(named: "Other"))
        engine.switchCalendar(to: first)
        engine.beginSyncTracking()
        var uploads = [String]()
        engine.onLocalChange = { saved, _ in uploads += saved }
        let url = file(first)
        let backup = url.appendingPathExtension("fixture")
        try fm.moveItem(at: url, to: backup)
        // A directory at the destination forces an atomic save to fail without disk pressure.
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        let day = "2027-04-03"
        engine.setDailyNote(day, "Keep me")
        engine.flushPendingEdits()
        XCTAssertNotNil(engine.syncMonitor.syncIssue)
        XCTAssertTrue(uploads.isEmpty)
        engine.switchCalendar(to: other)
        XCTAssertEqual(engine.activeCalendarId, first)
        XCTAssertEqual(engine.dailyNote(day), "Keep me")
        XCTAssertTrue(uploads.isEmpty)
        try fm.removeItem(at: url)
        try fm.moveItem(at: backup, to: url)
        engine.flushPendingEdits()
        let record = CloudSync.dnoteRecordName(forKey: day)
        XCTAssertEqual(uploads, [record])
        XCTAssertNil(engine.syncMonitor.syncIssue)
        let saved = try XCTUnwrap(ItemStore(calendarId: first).load())
        XCTAssertEqual(saved.dailyNotes?[day], "Keep me")
        XCTAssertEqual(saved.unsent?[record], engine.unsent[record])
        engine.switchCalendar(to: other)
        XCTAssertEqual(engine.activeCalendarId, other)
    }
}
