@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class SyncContinuityTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    func testRemoteDeliveryInsideLocalSaveWindowDoesNotSwallowEdits() {
        let engine = CalendarEngine()
        engine.beginSyncTracking()
        var outgoing = [String]()
        engine.onLocalChange = { ids, _ in outgoing += ids }
        let id = engine.createTimedEvent(year: 2026, month: 0, day: 1, startHour: 9, endHour: 10,
                                         title: "Local meeting", color: "blue")
        engine.setDailyNote("2026-01-02", "draft")
        engine.applyRemote(dailyNotes: ["2026-01-03": "remote"])
        engine.persistNow()
        XCTAssertEqual(Set(outgoing), [id, "dnote-2026-01-02"])
        XCTAssertEqual(engine.dailyNote("2026-01-03"), "remote")
        XCTAssertEqual(engine.dailyNote("2026-01-02"), "draft")
    }

    func testRemoteBatchIsIdempotentAndDeletionWinsWithinABatch() throws {
        let e = CalendarEngine()
        let s = try BenchStaging.synthetic("dense", year: 2026)
        let deleted = s.events.prefix(800).map(\.id)
        for _ in 0 ..< 2 {
            e.applyRemote(events: s.events + s.events, bands: s.bands, deadlines: s.deadlines, deletedIDs: deleted)
            XCTAssertEqual(e.items.events.count, s.events.count - 800)
            XCTAssertEqual(e.items.bands.count, s.bands.count)
            XCTAssertEqual(e.items.deadlines.count, s.deadlines.count)
        }
    }

    func testJournalSurvivesRestartAndOldAcknowledgementCannotClearLaterEdit() throws {
        let e = CalendarEngine()
        e.beginSyncTracking()
        e.onLocalChange = { _, _ in }
        let day = "2026-02-04"
        let key = CloudSync.dnoteRecordName(forKey: day)
        e.setDailyNote(day, "One")
        e.flushPendingEdits()
        let revision = try XCTUnwrap(e.unsent[key])
        e.setDailyNote(day, "Two")
        e.flushPendingEdits()
        e.acknowledgeUploads([key: revision])
        XCTAssertNotEqual(e.unsent[key], revision)
        let reopened = CalendarEngine()
        reopened.beginSyncTracking()
        var emitted = [String]()
        reopened.onLocalChange = { ids, _ in emitted += ids }
        reopened.replayUploads()
        XCTAssertEqual(emitted, [key])
        XCTAssertNil(reopened.exportState().unsent)
        reopened.applyRemote(dailyNotes: [day: "older remote"])
        XCTAssertEqual(reopened.dailyNote(day), "Two")
        reopened.acknowledgeUploads(reopened.unsent)
        let again = CalendarEngine()
        XCTAssertTrue(again.unsent.isEmpty)
        again.applyRemote(dailyNotes: [day: "new remote"])
        XCTAssertEqual(again.dailyNote(day), "new remote")
    }

    func testDeletionSurvivesReopenAndUndoCanReplaceDeleteWithSave() throws {
        let e = CalendarEngine()
        e.beginSyncTracking()
        e.onLocalChange = { _, _ in }
        let id = e.createDeadline(year: 2026, month: 3, day: 1, hour: 17, title: "Reminder", color: "red")
        e.flushPendingEdits()
        e.acknowledgeUploads(e.unsent)
        let row = try XCTUnwrap(e.items.deadlines.first)
        e.remove(id)
        e.flushPendingEdits()
        let deleted = try XCTUnwrap(e.unsent[id])
        XCTAssertTrue(deleted.delete)
        let reopened = CalendarEngine()
        reopened.applyRemote(deadlines: [row])
        XCTAssertTrue(reopened.items.deadlines.isEmpty)
        XCTAssertTrue(reopened.unsent[id]?.delete == true)
        e.undo()
        e.flushPendingEdits()
        e.acknowledgeUploads([id: deleted])
        XCTAssertEqual(e.unsent[id]?.delete, false)
        XCTAssertEqual(e.items.deadlines, [row])
    }

    func testCalendarSwitchAndAckWhileAnotherEditIsDebouncing() {
        let e = CalendarEngine()
        e.beginSyncTracking()
        e.onLocalChange = { _, _ in }
        e.setDailyNote("2026-01-01", "first")
        e.flushPendingEdits()
        let first = e.unsent
        e.setDailyNote("2026-01-02", "second")
        e.acknowledgeUploads(first)
        let cal = e.activeCalendarId
        _ = e.createCalendar(named: "Other")
        XCTAssertTrue(e.unsent.isEmpty)
        XCTAssertEqual(e.dailyNote("2026-01-01"), "")
        e.switchCalendar(to: cal)
        XCTAssertEqual(e.dailyNote("2026-01-02"), "second")
        XCTAssertEqual(Set(e.unsent.keys), ["dnote-2026-01-02"])
    }

    func testRemoteEventsSurviveLocalUndoAndRedo() {
        let e = CalendarEngine()
        let id = e.createBand(year: 2026, month: 5, track: 2, startDay: 1, endDay: 4, title: "Trip", color: "blue")
        e.applyRemote(dailyNotes: ["2026-03-02": "From another device"])
        e.undo()
        XCTAssertNil(e.kind(of: id))
        XCTAssertEqual(e.dailyNote("2026-03-02"), "From another device")
        e.applyRemote(dailyNotes: ["2026-03-02": "Second version"])
        e.redo()
        XCTAssertNotNil(e.kind(of: id))
        XCTAssertEqual(e.dailyNote("2026-03-02"), "Second version")
    }

    func testNotesAlonePreventVirginAdoption() {
        let e = CalendarEngine()
        let cal = e.activeCalendarId
        e.setDailyNote("2026-02-05", "Keep this calendar active")
        e.applyRemoteCalendars(
            upserts: [CalendarMeta(id: "cal-a", name: "Other", createdAt: .now, order: 0)],
            deletes: []
        )
        XCTAssertEqual(e.activeCalendarId, cal)
    }
}
