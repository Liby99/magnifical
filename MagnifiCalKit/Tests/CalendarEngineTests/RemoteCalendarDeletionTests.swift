@testable import CalendarEngine
import Foundation
import XCTest

@MainActor
final class RemoteCalendarDeletionTests: XCTestCase {
    private let day = "2027-01-08"
    private let fm = FileManager.default
    private var root: URL {
        calendarKitBaseDir()
    }

    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? fm.removeItem(at: root)
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private func editing(_ engine: CalendarEngine) throws -> String {
        let id = try XCTUnwrap(engine.createCalendar(named: "Field work"))
        engine.beginSyncTracking()
        engine.onLocalChange = { _, _ in }
        engine.setDailyNote(day, "Unsent change")
        return id
    }

    func testDamagedInactiveCalendarDefersDeletionAndRetriesAfterRepair() throws {
        let engine = CalendarEngine()
        let id = try XCTUnwrap(engine.createCalendar(named: "Other"))
        engine.switchCalendar(to: CalendarRegistry.mainId)
        let url = calendarDir(id).appendingPathComponent("data.json")
        let saved = try Data(contentsOf: url)
        let damaged = Data(saved.prefix(6))
        try damaged.write(to: url, options: .atomic)
        var inbox = RegistryInbox()
        inbox.receive(upserts: [], deletes: [id])
        inbox.apply(to: engine)
        XCTAssertTrue(engine.syncMonitor.listDownloadBlocked)
        XCTAssertTrue(engine.allCalendars.contains { $0.id == id })
        XCTAssertEqual(try Data(contentsOf: url), damaged)
        try saved.write(to: url, options: .atomic)
        inbox.apply(to: engine)
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertFalse(engine.syncMonitor.listDownloadBlocked)
        XCTAssertFalse(fm.fileExists(atPath: calendarDir(id).path))
    }

    func testFailedRecoveryWriteKeepsActiveDocumentAndCursor() throws {
        let engine = CalendarEngine()
        let id = try editing(engine)
        let blocked = root.appendingPathComponent("calendar-recovery")
        try Data([42]).write(to: blocked)
        var inbox = RegistryInbox()
        inbox.receive(upserts: [], deletes: [id])
        inbox.apply(to: engine)
        XCTAssertFalse(inbox.isEmpty)
        XCTAssertTrue(engine.syncMonitor.listDownloadBlocked)
        XCTAssertEqual(engine.activeCalendarId, id)
        XCTAssertEqual(engine.dailyNote(day), "Unsent change")
        XCTAssertEqual(try ItemStore(calendarId: id).read()?.dailyNotes?[day], "Unsent change")
        let receipt = engine.unsent
        XCTAssertFalse(receipt.isEmpty)
        engine.acknowledgeUploads(receipt)
        XCTAssertEqual(engine.unsent, receipt, "A receipt from the removed zone cannot consume the last edit")
        try fm.removeItem(at: blocked)
        inbox.apply(to: engine)
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertFalse(engine.syncMonitor.listDownloadBlocked)
        XCTAssertEqual(engine.activeCalendarId, CalendarRegistry.mainId)
        XCTAssertEqual(try CalendarRecovery.available().map(\.name), ["Field work"])
    }

    func testNewerRemoteRowReleasesOnlyItsOwnUploadHold() throws {
        let engine = CalendarEngine()
        let id = try editing(engine)
        let field = try XCTUnwrap(engine.activeCalendar)
        let blocked = root.appendingPathComponent("calendar-recovery")
        try Data([42]).write(to: blocked)
        var inbox = RegistryInbox()
        inbox.receive(upserts: [], deletes: [id])
        inbox.apply(to: engine)
        let receipt = engine.unsent
        engine.switchCalendar(to: CalendarRegistry.mainId)
        engine.beginSyncTracking()
        engine.onLocalChange = { _, _ in }
        engine.setDailyNote(day, "Another calendar")
        engine.flushPendingEdits()
        XCTAssertFalse(engine.unsent.isEmpty)
        engine.acknowledgeUploads(engine.unsent)
        XCTAssertTrue(engine.unsent.isEmpty)
        try fm.removeItem(at: blocked)
        inbox.receive(upserts: [field], deletes: [])
        inbox.apply(to: engine)
        XCTAssertTrue(inbox.isEmpty)
        engine.switchCalendar(to: id)
        XCTAssertEqual(engine.unsent, receipt)
        engine.acknowledgeUploads(receipt)
        XCTAssertTrue(engine.unsent.isEmpty)
        XCTAssertTrue(try CalendarRecovery.available().isEmpty)
    }

    func testDelayedEditIsArchivedOnceThenRestoredUnderNewIdentity() throws {
        let engine = CalendarEngine()
        let id = try editing(engine)
        let main = CalendarRegistry.mainId
        let key = CloudSync.dnoteRecordName(forKey: day)
        engine.flushPendingEdits()
        let receipt = engine.unsent
        XCTAssertNotNil(receipt[key])
        engine.setDailyNote(day, "Last character!")
        engine.saveSyncState(Data([17]))
        XCTAssertTrue(engine.applyRemoteCalendars(upserts: [], deletes: [id, id]))
        XCTAssertEqual(engine.activeCalendarId, main)
        XCTAssertEqual(engine.allCalendars.map(\.id), [main])
        XCTAssertFalse(fm.fileExists(atPath: calendarDir(id).path))
        XCTAssertTrue(engine.applyRemoteCalendars(upserts: [], deletes: [id]))
        let reopened = CalendarEngine()
        let available = try CalendarRecovery.available()
        XCTAssertEqual(available.map(\.name), ["Field work"])
        let recovery = try XCTUnwrap(available.first)
        XCTAssertEqual(try recovery.read().state.dailyNotes?[day], "Last character!")
        XCTAssertEqual(reopened.dailyNote(day), "")
        let newID = try reopened.restoreCalendar(recovery)
        XCTAssertNotEqual(newID, id)
        XCTAssertEqual(reopened.activeCalendarId, newID)
        XCTAssertEqual(reopened.activeCalendarName, "Field work (recovered)")
        XCTAssertEqual(reopened.dailyNote(day), "Last character!")
        XCTAssertNil(reopened.loadSyncState())
        XCTAssertTrue(try CalendarRecovery.available().isEmpty)
        XCTAssertThrowsError(try reopened.restoreCalendar(recovery))
        reopened.acknowledgeUploads(receipt)
        XCTAssertNotNil(reopened.unsent[key])
        XCTAssertNotEqual(reopened.unsent[key], receipt[key])
        XCTAssertEqual(CalendarEngine().dailyNote(day), "Last character!")
    }

    func testInactiveDirtyCalendarSurvivesRelaunchWithItsAttachments() throws {
        let engine = CalendarEngine()
        let id = try editing(engine)
        let receipt = try engine.attachments.importData(Data("notes".utf8), suggestedName: "report.txt")
        engine.setDailyNote(day, receipt.markdown)
        engine.switchCalendar(to: CalendarRegistry.mainId)
        engine.setDailyNote(day, "Unrelated")
        engine.flushPendingEdits()
        let restarted = CalendarEngine()
        XCTAssertTrue(restarted.applyRemoteCalendars(upserts: [], deletes: [id]))
        XCTAssertEqual(restarted.dailyNote(day), "Unrelated")
        let later = Date().addingTimeInterval(CalendarEngine.attachmentSweepGrace + 60)
        XCTAssertEqual(restarted.sweepAttachments(now: later).referenced, 1)
        XCTAssertNotNil(restarted.attachments.url(forId: receipt.id))
        let saved = try XCTUnwrap(CalendarRecovery.available().first)
        try restarted.restoreCalendar(saved)
        XCTAssertEqual(restarted.dailyNote(day), receipt.markdown)
        XCTAssertTrue(restarted.unsent.keys.contains { $0.hasPrefix(CloudSync.filePrefix) })
        XCTAssertFalse(restarted.unsent.values.contains { $0.delete })
        restarted.switchCalendar(to: CalendarRegistry.mainId)
        XCTAssertEqual(restarted.dailyNote(day), "Unrelated")
    }

    func testAlreadyUploadedAndUnopenedCalendarsDoNotCreateRecoveries() throws {
        let engine = CalendarEngine()
        let id = try editing(engine)
        engine.flushPendingEdits()
        engine.acknowledgeUploads(engine.unsent)
        let unopened = CalendarMeta(id: "cal-unopened", name: "Projects", createdAt: .now, order: 3)
        XCTAssertTrue(engine.applyRemoteCalendars(upserts: [unopened], deletes: []))
        XCTAssertFalse(fm.fileExists(atPath: calendarDir(unopened.id).path))
        XCTAssertTrue(engine.applyRemoteCalendars(upserts: [], deletes: [id, unopened.id, CalendarRegistry.mainId]))
        XCTAssertTrue(try CalendarRecovery.available().isEmpty)
        XCTAssertEqual(engine.allCalendars.map(\.id), [CalendarRegistry.mainId])
    }

    func testPendingProviderDisplayCopyOnClosedCalendarKeepsEvents() throws {
        let engine = CalendarEngine()
        let id = try XCTUnwrap(engine.createCalendar(named: "Visits"))
        typealias Snapshot = ExternalCalendarSnapshot
        let start = Date(timeIntervalSince1970: 1_785_000_000)
        let item = Snapshot.Event(id: Snapshot.opaqueID("local fixture"), title: "Visit",
                                  start: start, end: start.addingTimeInterval(3600), allDay: false)
        let snapshot = Snapshot(provider: .google, accountID: Snapshot.opaqueID("test"),
                                calendarID: Snapshot.opaqueID("visits"), title: "Calendar",
                                receivedAt: start, from: start, to: start.addingTimeInterval(86400), events: [item])
        engine.acceptExternalCalendar(snapshot)
        XCTAssertEqual(engine.externalMirrors.pending.count, 1)
        engine.switchCalendar(to: CalendarRegistry.mainId)
        XCTAssertTrue(engine.applyRemoteCalendars(upserts: [], deletes: [id]))
        let recovery = try XCTUnwrap(CalendarRecovery.available().first)
        try engine.restoreCalendar(recovery)
        XCTAssertEqual(engine.externalSnapshots.first?.events.first?.title, "Visit")
        XCTAssertEqual(engine.externalMirrors.pending.count, 1)
        XCTAssertNotEqual(engine.activeCalendarId, id)
    }

    func testUnreadableDisplayCopyAndBadRecoveryFailClosed() throws {
        let engine = CalendarEngine()
        let id = try editing(engine)
        let dir = calendarDir(id).appendingPathComponent("display-copies")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("display-" + ExternalCalendarSnapshot.opaqueID("demo") + ".json")
        try Data("truncated".utf8).write(to: file)
        XCTAssertFalse(engine.applyRemoteCalendars(upserts: [], deletes: [id]))
        XCTAssertEqual(engine.activeCalendarId, id)
        XCTAssertTrue(try CalendarRecovery.available().isEmpty)
        try fm.removeItem(at: file)
        XCTAssertTrue(engine.applyRemoteCalendars(upserts: [], deletes: [id]))
        let recovery = try XCTUnwrap(CalendarRecovery.available().first)
        let path = CalendarRecovery.folder.appendingPathComponent(recovery.id + ".json")
        let backup = try Data(contentsOf: path)
        try (backup + Data([32])).write(to: path, options: .atomic)
        XCTAssertThrowsError(try engine.restoreCalendar(recovery))
        XCTAssertTrue(engine.sweepAttachments().incomplete)
        XCTAssertEqual(engine.allCalendars.count, 1)
        try backup.write(to: path, options: .atomic)
        try engine.discardRecovery(recovery)
        XCTAssertFalse(engine.sweepAttachments().incomplete)
        XCTAssertTrue(try CalendarRecovery.available().isEmpty)
    }

    func testFailedListWriteDoesNotConsumeRecoveryOrLeaveAnUnregisteredFolder() throws {
        let engine = CalendarEngine()
        let id = try editing(engine)
        XCTAssertTrue(engine.applyRemoteCalendars(upserts: [], deletes: [id]))
        let recovery = try XCTUnwrap(CalendarRecovery.available().first)
        let list = root.appendingPathComponent("calendars.json")
        let saved = try Data(contentsOf: list)
        let calendars = root.appendingPathComponent("calendars")
        let before = try fm.contentsOfDirectory(atPath: calendars.path)
        try Data("unavailable".utf8).write(to: list, options: .atomic)
        XCTAssertThrowsError(try engine.restoreCalendar(recovery))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: calendars.path), before)
        XCTAssertEqual(try CalendarRecovery.available(), [recovery])
        try saved.write(to: list, options: .atomic)
        try engine.restoreCalendar(recovery)
        XCTAssertEqual(engine.dailyNote(day), "Unsent change")
    }
}
