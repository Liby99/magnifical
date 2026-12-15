@testable import CalendarEngine
import Foundation
import XCTest

@MainActor
final class RegistryRecoveryTests: XCTestCase {
    private var url: URL { calendarKitBaseDir().appendingPathComponent("calendars.json") }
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

    func testTruncatedRegistryProtectsSelectionAndReopensAfterRepair() throws {
        let original = CalendarEngine()
        let other = try XCTUnwrap(original.createCalendar(named: "Family"))
        let key = "2027-04-20"
        original.setDailyNote(key, "Train tickets")
        original.flushPendingEdits()
        let data = try Data(contentsOf: url)
        let damaged = Data(data.prefix(9))
        try damaged.write(to: url, options: .atomic)
        let reopen = CalendarEngine()
        XCTAssertNotNil(reopen.syncMonitor.storageIssue)
        _ = reopen.createCalendar(named: "Something else")
        reopen.persistNow()
        reopen.retryCalendarStorage()
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        try data.write(to: url, options: .atomic)
        reopen.retryCalendarStorage()
        XCTAssertNil(reopen.syncMonitor.syncIssue)
        XCTAssertEqual(reopen.activeCalendarId, other)
        XCTAssertEqual(reopen.dailyNote(key), "Train tickets")
        XCTAssertEqual(reopen.allCalendars.map(\.name), ["Main", "Family"])
    }

    func testTemporaryListFailureCannotRemoveACalendarDirectory() throws {
        let engine = CalendarEngine()
        let other = try XCTUnwrap(engine.createCalendar(named: "Other"))
        engine.switchCalendar(to: CalendarRegistry.mainId)
        let file = calendarDir(other).appendingPathComponent("data.json")
        let before = try Data(contentsOf: file)
        let backup = url.appendingPathExtension("fixture")
        try fm.moveItem(at: url, to: backup)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        engine.registry.remove(other)
        XCTAssertEqual(try Data(contentsOf: file), before)
        engine.renameCurrentCalendar("Changed")
        XCTAssertNotNil(engine.syncMonitor.syncIssue)
        try fm.removeItem(at: url)
        try fm.moveItem(at: backup, to: url)
        engine.renameCurrentCalendar("Renamed")
        XCTAssertEqual(engine.activeCalendarName, "Renamed")
        XCTAssertNil(engine.syncMonitor.syncIssue)
    }

    func testUnreadableCalendarCannotMakeAnAttachmentLookUnreferenced() throws {
        let engine = CalendarEngine()
        let original = engine.activeCalendarId
        let token = try engine.attachments.importData(Data("ticket".utf8), suggestedName: "receipt.txt")
        engine.setDailyNote("2026-12-20", token.markdown)
        _ = engine.createCalendar(named: "Other")
        let file = calendarDir(original).appendingPathComponent("data.json")
        let data = try Data(contentsOf: file)
        try Data("incomplete".utf8).write(to: file, options: .atomic)
        let later = Date().addingTimeInterval(CalendarEngine.attachmentSweepGrace + 300)
        XCTAssertEqual(engine.sweepAttachments(now: later).swept, 0)
        XCTAssertNotNil(engine.attachments.url(forId: token.id))
        try data.write(to: file, options: .atomic)
        XCTAssertEqual(engine.sweepAttachments(now: later).referenced, 1)
    }

    func testFailedIncomingListWaitsForRetryAndKeepsTheLatestChange() throws {
        let engine = CalendarEngine()
        engine.setDailyNote("2026-09-09", "Keep this calendar active")
        let backup = url.appendingPathExtension("fixture")
        try fm.moveItem(at: url, to: backup)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        var inbox = RegistryInbox()
        var first = CalendarMeta(id: "cal-incoming", name: "Old", createdAt: .now, order: 1)
        let second = CalendarMeta(id: "cal-cancelled", name: "Cancelled", createdAt: .now, order: 2)
        inbox.receive(upserts: [first, second], deletes: [])
        inbox.apply(to: engine)
        XCTAssertFalse(inbox.isEmpty)
        XCTAssertTrue(engine.syncMonitor.listDownloadBlocked)
        first.name = "Family"
        inbox.receive(upserts: [first], deletes: [second.id])
        try fm.removeItem(at: url)
        try fm.moveItem(at: backup, to: url)
        inbox.apply(to: engine)
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertNil(engine.syncMonitor.syncIssue)
        XCTAssertEqual(engine.allCalendars.map(\.name), ["Main", "Family"])
        XCTAssertEqual(engine.dailyNote("2026-09-09"), "Keep this calendar active")
    }

    func testMissingListWithExistingDocumentsIsNotAnEmptyInstallation() throws {
        let engine = CalendarEngine()
        let named = try XCTUnwrap(engine.createCalendar(named: "Personal"))
        let list = try Data(contentsOf: url)
        try fm.removeItem(at: url)
        let reopened = CalendarEngine()
        XCTAssertEqual(reopened.syncMonitor.storageIssue, .unreadable)
        XCTAssertFalse(fm.fileExists(atPath: url.path))
        try list.write(to: url, options: .atomic)
        reopened.refreshConnectivity()
        XCTAssertEqual(reopened.activeCalendarId, named)
        XCTAssertNil(reopened.syncMonitor.storageIssue)
    }

    func testInvalidRegistryCannotChangeActiveOrRemoveMain() throws {
        let engine = CalendarEngine()
        let some = try XCTUnwrap(engine.createCalendar(named: "Second"))
        XCTAssertFalse(engine.registry.remove(some))
        XCTAssertFalse(engine.registry.remove(CalendarRegistry.mainId))
        let initially = try Data(contentsOf: url)
        for invalidID in ["", ".", "..", "../different", "Registry", "MAIN", "main"] {
            let entry = CalendarMeta(id: invalidID, name: "Other", createdAt: .now, order: 1)
            let main = try XCTUnwrap(engine.registry.meta(CalendarRegistry.mainId))
            let invalid = try JSONEncoder().encode([main, entry])
            try invalid.write(to: url, options: .atomic)
            XCTAssertThrowsError(try CalendarRegistry.readExisting())
            let reopened = CalendarEngine()
            XCTAssertEqual(reopened.syncMonitor.storageIssue, .unreadable)
            XCTAssertEqual(try Data(contentsOf: url), invalid)
            try initially.write(to: url, options: .atomic)
        }
    }
}
