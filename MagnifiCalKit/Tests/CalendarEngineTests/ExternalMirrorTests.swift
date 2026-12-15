@testable import CalendarEngine
import CalendarGeometry
import CloudKit
import XCTest

@MainActor
final class ExternalMirrorTests: XCTestCase {
    typealias Snapshot = ExternalCalendarSnapshot
    let id = Snapshot.opaqueID("testing-calendar")
    let account = Snapshot.opaqueID("testing-account")
    let start = DeadlineTZ.instant(2026, 0, 1, 0)

    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private func date(_ day: Double) -> Date {
        start.addingTimeInterval(day * 86400)
    }

    private func sample(_ code: String, _ day: Double, title: String = "Harbor", allDay: Bool = false,
                        hours: Double = 1) -> Snapshot.Event {
        Snapshot.Event(id: Snapshot.opaqueID(id, code), title: title,
                       start: date(day), end: date(day).addingTimeInterval(hours * 3600), allDay: allDay)
    }

    private func snapshot(_ events: [Snapshot.Event], revision: Double = 1,
                          from: Double = 0, to: Double = 366) -> Snapshot {
        Snapshot(provider: .google, accountID: account, calendarID: id, title: "Synthetic",
                 receivedAt: date(revision), from: date(from), to: date(to), events: events)
    }

    private func store(_ name: String) -> ExternalMirrorStore {
        ExternalMirrorStore(folder: calendarKitBaseDir().appendingPathComponent(name))
    }

    func testColdStartAndUnauthenticatedReceiverCanDisplaySearchButCannotEdit() async throws {
        let event = sample("sailing", 121.5)
        let allDay = sample("festival", 120, title: "Festival", allDay: true, hours: 72)
        let copy = snapshot([event, allDay])
        var mac = store("Mac")
        let outbound = try XCTUnwrap(mac.publish(copy))
        let asset = CKRecord(recordType: ExternalMirrorAsset.type, recordID: CKRecord.ID(recordName: outbound.name))
        try ExternalMirrorAsset.encode(outbound, into: asset, folder: calendarKitBaseDir())
        XCTAssertEqual(Set(asset.allKeys()), ["schema", "revision", "digest", "payload"])
        let received = try XCTUnwrap(ExternalMirrorAsset.decode(asset))
        let phone = CalendarEngine(cloudReadOnly: true)
        XCTAssertTrue(phone.externalMirrors.receive(received))
        XCTAssertFalse(phone.externalMirrors.receive(received))
        phone.externalCopiesChanged()
        XCTAssertEqual(phone.pendingUploadCount, 0)
        let restarted = CalendarEngine(cloudReadOnly: true)
        restarted.mainTz = "America/New_York"
        let rendered = try XCTUnwrap(restarted.displayEvents(for: 2026).first)
        XCTAssertEqual(rendered.startHour, 8)
        XCTAssertEqual(rendered.id, event.boxID)
        XCTAssertTrue(restarted.isImported(rendered.id))
        XCTAssertNil(restarted.entryDraft(for: rendered.id))
        let band = try XCTUnwrap(restarted.displayBands(for: 2026).first)
        XCTAssertEqual(band.id, allDay.boxID)
        XCTAssertEqual(band.endDay - band.startDay, 2)
        let search = await restarted.search("Harbor")
        XCTAssertEqual(search.hits.first?.id, event.boxID)
        restarted.mainTz = "Asia/Tokyo"
        XCTAssertEqual(restarted.displayEvents(for: 2026).first?.startHour, 21)
        XCTAssertEqual(restarted.displayBands(for: 2026).first, band)
        XCTAssertTrue(restarted.syncSnapshot().events.isEmpty)
        XCTAssertTrue(restarted.syncSnapshot().bands.isEmpty)
        XCTAssertFalse(try String(decoding: JSONEncoder().encode(restarted.syncSnapshot()), as: UTF8.self)
            .contains("Harbor"))
    }

    func testDamagedPayloadOrMismatchedRecordNeverReplacesGoodCalendar() throws {
        var db = store("Testing")
        let original = try XCTUnwrap(db.publish(snapshot([sample("e", 3)])))
        let record = CKRecord(recordType: ExternalMirrorAsset.type, recordID: CKRecord.ID(recordName: original.name))
        try ExternalMirrorAsset.encode(original, into: record, folder: calendarKitBaseDir())
        record["digest"] = Data([0x01]) as NSData
        XCTAssertNil(ExternalMirrorAsset.decode(record))
        let duplicate = sample("d", 6)
        XCTAssertNil(db.publish(snapshot([duplicate, duplicate], revision: 3)))
        XCTAssertNil(db.publish(snapshot([sample("bad", 10, hours: -1)], revision: 4)))
        XCTAssertEqual(store("Testing").record(original.name), original)
        let other = CKRecord(recordType: ExternalMirrorAsset.type, recordID: CKRecord.ID(recordName: "wrong"))
        XCTAssertThrowsError(try ExternalMirrorAsset.encode(original, into: other, folder: calendarKitBaseDir()))
    }

    func testWindowReplacementMovesEditsAndRetainsOutOfRangeEvents() throws {
        var mac = store("Mac")
        let before = sample("first", 3)
        let old = try XCTUnwrap(mac.publish(snapshot([before, sample("dropped", 10), sample("moved", 30)])))
        let moved = sample("moved", 11, title: "Updated")
        let new = try XCTUnwrap(mac.publish(snapshot([moved], revision: 2, from: 10, to: 20)))
        XCTAssertEqual(new.snapshot?.events, [moved, before])
        XCTAssertNil(mac.publish(snapshot([], revision: 1)))
        var rebooted = store("Mac")
        rebooted.acknowledge(old.name, revision: old.revision)
        XCTAssertEqual(rebooted.pending, [new.name])
        rebooted.acknowledge(new.name, revision: new.revision)
        XCTAssertTrue(store("Mac").pending.isEmpty)
        XCTAssertFalse(rebooted.receive(old))
        XCTAssertEqual(rebooted.record(new.name), new)
    }

    func testDisjointFetchesArriveInEitherOrderAndExplicitlyExposeGaps() throws {
        var mac = store("Mac")
        var phone = store("Phone")
        let early = sample("A", 5)
        let late = sample("B", 25)
        let left = try XCTUnwrap(mac.publish(snapshot([early], revision: 1, from: 0, to: 10)))
        let right = try XCTUnwrap(phone.publish(snapshot([late], revision: 3, from: 20, to: 30)))
        XCTAssertTrue(mac.receive(right))
        XCTAssertTrue(phone.receive(left))
        let combined = try XCTUnwrap(mac.record(left.name)?.snapshot)
        XCTAssertEqual(combined, phone.record(left.name)?.snapshot)
        XCTAssertEqual(combined.events, [late, early])
        XCTAssertEqual(combined.coverageGaps, [DateInterval(start: date(10), end: date(20))])
        XCTAssertEqual(combined.oldestRefresh, date(1))
        let restarted = store("Phone")
        XCTAssertEqual(restarted.record(left.name)?.snapshot, combined)
        XCTAssertEqual(restarted.pending, [left.name])

        // A third device has the middle interval, fetched before the newest
        // slice. Its copy should fill only that hole.
        var tablet = store("iPad")
        let middle = sample("C", 15)
        let gap = try XCTUnwrap(tablet.publish(snapshot([middle], revision: 2, from: 10, to: 20)))
        XCTAssertTrue(mac.receive(gap))
        let filled = try XCTUnwrap(mac.record(left.name))
        XCTAssertTrue(tablet.receive(filled))
        XCTAssertTrue(phone.receive(filled))
        XCTAssertEqual(tablet.record(left.name)?.snapshot, filled.snapshot)
        XCTAssertEqual(phone.record(left.name)?.snapshot, filled.snapshot)
        XCTAssertEqual(filled.snapshot?.events, [late, early, middle])
        XCTAssertEqual(filled.snapshot?.coverageGaps, [])
        XCTAssertFalse(mac.receive(left))
        XCTAssertFalse(mac.receive(right))
        XCTAssertFalse(mac.receive(gap))
        XCTAssertEqual(mac.record(left.name), filled)
        let whole = try XCTUnwrap(mac.publish(snapshot([late], revision: 4, from: 0, to: 30)))
        XCTAssertNil(whole.snapshot?.refreshWindows)
        XCTAssertEqual(whole.snapshot?.oldestRefresh, date(4))
        XCTAssertEqual(whole.snapshot?.events, [late])
    }

    func testLateCopyReplacesOnlyItsOlderSlicesAndRetainsNewerDeletion() throws {
        var mac = store("Mac")
        var tablet = store("Tablet")
        let before = sample("before", 5)
        let toDelete = sample("deleted", 22)
        let first = try XCTUnwrap(mac.publish(snapshot([before, toDelete], revision: 1, from: 0, to: 30)))
        let middle = sample("before", 10, title: "Rescheduled")
        let older = try XCTUnwrap(tablet.publish(snapshot([middle, toDelete], revision: 2, from: 0, to: 30)))
        let empty = try XCTUnwrap(mac.publish(snapshot([], revision: 3, from: 20, to: 30)))
        XCTAssertTrue(mac.receive(older))
        XCTAssertTrue(tablet.receive(empty))
        let result = try XCTUnwrap(mac.record(first.name)?.snapshot)
        XCTAssertEqual(result, tablet.record(first.name)?.snapshot)
        XCTAssertEqual(result.events, [middle])
        XCTAssertTrue(result.coverageGaps.isEmpty)
        XCTAssertEqual(result.oldestRefresh, date(2))
        XCTAssertFalse(mac.receive(first))
        XCTAssertEqual(mac.record(first.name)?.snapshot, result)
    }

    func testInvalidOrOverlappingMetadataAndDuplicateRowsNeverWipeDisplay() throws {
        var mac = store("Mac")
        let first = sample("keep", 4)
        let copy = try XCTUnwrap(mac.publish(snapshot([first])))
        var bad = snapshot([], revision: 3, from: 1, to: 10)
        bad.refreshWindows = [.init(from: date(1), to: date(7), refreshed: date(2)),
                              .init(from: date(6), to: date(10), refreshed: date(3))]
        XCTAssertFalse(bad.validCoverage)
        XCTAssertNil(mac.publish(bad))
        XCTAssertNil(mac.publish(snapshot([first, first], revision: 4, from: 2, to: 6)))
        XCTAssertEqual(mac.record(copy.name), copy)
        let legacy = try JSONEncoder().encode(snapshot([first]))
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("refreshWindows"))
        XCTAssertEqual(try JSONDecoder().decode(Snapshot.self, from: legacy).coverageGaps, [])
    }

    func testTombstoneBeatsLateRefreshAndRequiresOptInAcrossDevices() throws {
        var mac = store("Mac")
        var phone = store("Phone")
        let original = try XCTUnwrap(mac.publish(snapshot([sample("a", 5)])))
        XCTAssertTrue(phone.receive(original))
        let deleted = try XCTUnwrap(phone.remove(id, at: date(2)))
        let delayed = try XCTUnwrap(mac.publish(snapshot([sample("b", 6)], revision: 3)))
        XCTAssertFalse(phone.receive(delayed))
        XCTAssertTrue(mac.receive(deleted))
        XCTAssertNil(mac.publish(snapshot([sample("c", 7)], revision: 4)))
        XCTAssertTrue(mac.pending.isEmpty)
        let resubscribed = try XCTUnwrap(mac.publish(snapshot([sample("d", 8)], revision: 5), resume: true))
        XCTAssertTrue(phone.receive(resubscribed))
        XCTAssertFalse(phone.receive(deleted))
        XCTAssertEqual(store("Phone").record(original.name), resubscribed)
    }

    func testSwitchAndLateCalendarCallbackKeepCopiesIsolated() throws {
        let engine = CalendarEngine()
        let first = engine.activeCalendarId
        let late = try XCTUnwrap(engine.onExternalCalendarSnapshot)
        late(snapshot([sample("a", 3)]))
        XCTAssertEqual(engine.pendingUploadCount, 1)
        _ = engine.createCalendar(named: "Second")
        late(snapshot([sample("b", 5)], revision: 2))
        XCTAssertTrue(engine.externalSnapshots.isEmpty)
        XCTAssertTrue(engine.imported.events.isEmpty)
        XCTAssertEqual(engine.pendingUploadCount, 0)
        engine.switchCalendar(to: first)
        XCTAssertEqual(engine.externalSnapshots.first?.events.first?.id, sample("a", 3).id)
        engine.onRemoveExternalCalendar?(id)
        XCTAssertTrue(engine.imported.events.isEmpty)
        XCTAssertNotNil(engine.externalCalendarRemoved(at: id))
        engine.onExternalCalendarSnapshot?(snapshot([], revision: 3))
        XCTAssertTrue(engine.externalSnapshots.isEmpty)
        engine.resumeExternalCalendar(id)
        engine.onExternalCalendarSnapshot?(snapshot([], revision: 4))
        XCTAssertEqual(engine.externalSnapshots.count, 1)
        XCTAssertNil(engine.externalCalendarRemoved(at: id))
    }

    func testMultiDayTimedAndAllDaySpansCrossYearsWithoutLosingLastDay() {
        var rows = ExternalDisplayRows()
        let timed = sample("late", 364.875, hours: 29)
        rows.append(timed, zone: "UTC")
        XCTAssertEqual(rows.timed.map(\.year), [2026, 2027, 2027])
        XCTAssertEqual(rows.timed.map(\.startHour), [21, 0, 0])
        XCTAssertEqual(rows.timed.map(\.endHour), [24, 24, 2])
        XCTAssertEqual(Set(rows.timed.map(\.id)).count, 3)
        let band = sample("festival", 364, allDay: true, hours: 72)
        rows.append(band, zone: "Pacific/Honolulu")
        XCTAssertEqual(rows.bands.map(\.year), [2026, 2027])
        XCTAssertEqual(rows.bands.map(\.endDay), [31, 2])
    }

    func testDamagedDisplayFileClearsItsWarningOnlyAfterValidRedelivery() throws {
        let folder = calendarKitBaseDir().appendingPathComponent("Received")
        var source = store("Mac")
        let record = try XCTUnwrap(source.publish(snapshot([sample("flight", 10)])))
        var first = ExternalMirrorStore(folder: folder)
        XCTAssertTrue(first.receive(record))
        let file = folder.appendingPathComponent(record.name + ".json")
        try Data("truncated".utf8).write(to: file, options: .atomic)
        var reopened = ExternalMirrorStore(folder: folder)
        XCTAssertTrue(reopened.storageIssue)
        XCTAssertTrue(reopened.records.isEmpty)
        XCTAssertTrue(reopened.receive(record))
        XCTAssertFalse(reopened.storageIssue)
        XCTAssertEqual(ExternalMirrorStore(folder: folder).records, [record])
    }

    func testMissingDisplayAssetCannotAdvanceSuccessfulFetchDate() throws {
        let suite = "test.MagnifiCal." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = SyncMonitor(cloudEnabled: true, defaults: defaults)
        monitor.activate("main")
        monitor.account = .connected("account")
        monitor.finish(.calendar, .download, succeeded: true, at: start)
        monitor.externalStoreError = true
        monitor.finish(.calendar, .download, succeeded: true, at: date(3))
        XCTAssertEqual(monitor.lastSyncedAt, start)
        monitor.externalStoreError = false
        monitor.finish(.calendar, .download, succeeded: true, at: date(4))
        XCTAssertEqual(monitor.lastSyncedAt, date(4))
    }

    func testOnlyMissingSourceIsFetchedAfterRestartWithoutProviderCredentials() async throws {
        let zone = CKRecordZone.ID(zoneName: "main", ownerName: CKCurrentUserDefaultName)
        var source = store("Mac")
        let old = try XCTUnwrap(source.publish(snapshot([sample("old", 10)])))
        let new = try XCTUnwrap(source.publish(snapshot([sample("new", 12)], revision: 4)))
        let id = CKRecord.ID(recordName: new.name, zoneID: zone)
        let incomplete = CKRecord(recordType: ExternalMirrorAsset.type, recordID: id)
        let asset = CKRecord(recordType: ExternalMirrorAsset.type, recordID: id)
        try ExternalMirrorAsset.encode(new, into: asset, folder: calendarKitBaseDir())
        var phone = store("phone")
        XCTAssertTrue(phone.receive(old))
        XCTAssertFalse(phone.receiveAsset(incomplete))
        XCTAssertTrue(phone.storageIssue)
        XCTAssertTrue(phone.canSaveCursor)
        XCTAssertEqual(phone.records, [old])
        let marker = calendarKitBaseDir().appendingPathComponent("phone/\(new.name).retry")
        XCTAssertEqual(try Data(contentsOf: marker), Data())
        var restarted = store("phone")
        XCTAssertEqual(Set(restarted.downloads.keys), [new.name])
        XCTAssertEqual(restarted.records, [old])
        var requested: [CKRecord.ID] = []
        await ExternalMirrorRecovery.fetch(restarted.downloads, in: zone, current: {
            restarted.downloads[$0] == $1
        }, load: { requestedID in
            requested.append(requestedID)
            return asset
        }, receive: { record in
            XCTAssertTrue(restarted.receiveAsset(record))
        })
        XCTAssertEqual(requested, [id])
        XCTAssertTrue(restarted.downloads.isEmpty)
        XCTAssertTrue(restarted.pending.isEmpty)
        XCTAssertFalse(restarted.storageIssue)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(store("phone").records, [new])
    }

    func testUnrelatedRefreshAndLateResponsesCannotResolveAnotherTicket() async throws {
        let zone = CKRecordZone.ID(zoneName: "main", ownerName: CKCurrentUserDefaultName)
        let other = CKRecordZone.ID(zoneName: "second", ownerName: CKCurrentUserDefaultName)
        var source = store("source")
        let value = try XCTUnwrap(source.publish(snapshot([sample("kept", 25)])))
        let name = value.name
        var phone = store("receiver")
        XCTAssertTrue(phone.receive(value))
        phone.requireDownload(name)
        let unrelated = ExternalMirrorRecord.prefix + Snapshot.opaqueID("another")
        phone.requireDownload(unrelated)
        XCTAssertFalse(phone.receiveDeletion(unrelated))
        XCTAssertTrue(phone.storageIssue)
        let ticket = try XCTUnwrap(phone.downloads[name])
        var delivered = false
        await ExternalMirrorRecovery.fetch(phone.downloads, in: zone, current: {
            phone.downloads[$0] == $1
        }, load: { _ in
            CKRecord(recordType: ExternalMirrorAsset.type, recordID: CKRecord.ID(recordName: name, zoneID: other))
        }, receive: { _ in delivered = true })
        XCTAssertFalse(delivered)
        await ExternalMirrorRecovery.fetch(phone.downloads, in: zone, current: {
            phone.downloads[$0] == $1
        }, load: { id in
            phone.requireDownload(name)
            return CKRecord(recordType: ExternalMirrorAsset.type, recordID: id)
        }, receive: { _ in delivered = true })
        XCTAssertFalse(delivered)
        XCTAssertNotEqual(phone.downloads[name], ticket)
        await ExternalMirrorRecovery.fetch(phone.downloads, in: zone, current: { _, _ in true }, load: { _ in
            throw URLError(.notConnectedToInternet)
        }, receive: { _ in delivered = true })
        XCTAssertFalse(delivered)
        XCTAssertTrue(phone.storageIssue)
        XCTAssertEqual(phone.records, [value])
        XCTAssertTrue(phone.receiveDeletion(name))
        XCTAssertFalse(phone.storageIssue)
        XCTAssertTrue(store("receiver").downloads.isEmpty)
        XCTAssertNil(store("receiver").record(name)?.snapshot)
        XCTAssertTrue(phone.pending.isEmpty)
    }

    func testRetryMarkerWriteFailureBlocksCursorUntilRecordIsRecovered() throws {
        let base = calendarKitBaseDir()
        var receiver = store("locked")
        let folder = base.appendingPathComponent("locked")
        try Data().write(to: folder)
        var source = store("source")
        let value = try XCTUnwrap(source.publish(snapshot([sample("kept", 25)])))
        XCTAssertFalse(receiver.receive(value))
        XCTAssertTrue(receiver.storageIssue)
        XCTAssertFalse(receiver.canSaveCursor)
        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(receiver.receive(value))
        XCTAssertTrue(receiver.canSaveCursor)
        XCTAssertTrue(receiver.downloads.isEmpty)
        XCTAssertFalse(receiver.storageIssue)
        XCTAssertEqual(store("locked").records, [value])
    }

    func testInvalidMarkerNamesCannotLeaveTheDisplayFolder() {
        var receiver = store("phone")
        for key in ["../accidental", "", "display-../outside", "display-\(id)/more", "other-\(id)"] {
            receiver.requireDownload(key)
        }
        XCTAssertTrue(receiver.downloads.isEmpty)
        XCTAssertFalse(receiver.storageIssue)
    }

    func testUnavailableFolderRetainsIncomingWorkUntilStorageCanBeRead() throws {
        let fm = FileManager.default
        let base = calendarKitBaseDir()
        let folder = base.appendingPathComponent("blocked")
        let hidden = base.appendingPathComponent("previous")
        var source = store("source")
        var visible = store("blocked")
        let old = try XCTUnwrap(source.publish(snapshot([sample("old", 11)])))
        XCTAssertTrue(visible.receive(old))
        try fm.moveItem(at: folder, to: hidden)
        try Data().write(to: folder)
        var reopened = store("blocked")
        XCTAssertTrue(reopened.listingFailed)
        XCTAssertFalse(reopened.canSaveCursor)
        let unavailable = ExternalMirrorRecord.prefix + Snapshot.opaqueID("still missing")
        reopened.requireDownload(unavailable)
        XCTAssertFalse(reopened.receiveDeletion(old.name))
        XCTAssertFalse(reopened.retryLocalStorage())
        try fm.removeItem(at: folder)
        try fm.moveItem(at: hidden, to: folder)
        XCTAssertTrue(reopened.retryLocalStorage())
        XCTAssertTrue(reopened.canSaveCursor)
        XCTAssertEqual(Set(reopened.downloads.keys), [unavailable])
        let restarted = store("blocked")
        XCTAssertEqual(Set(restarted.downloads.keys), [unavailable])
        XCTAssertNil(try XCTUnwrap(restarted.record(old.name)).snapshot)
    }

    func testConflictDoesNotPermanentlyBlockValidOriginalRevision() throws {
        var source = store("source")
        let old = try XCTUnwrap(source.publish(snapshot([sample("old", 12)])))
        var phone = store("phone")
        XCTAssertTrue(phone.receive(old))
        let wrong = Snapshot(provider: .google, accountID: Snapshot.opaqueID("another account"),
                             calendarID: id, title: "Other", receivedAt: date(4), from: date(0),
                             to: date(366), events: [])
        var other = store("other")
        XCTAssertFalse(try phone.receive(XCTUnwrap(other.publish(wrong))))
        XCTAssertTrue(phone.storageIssue)
        XCTAssertFalse(phone.receive(old))
        XCTAssertFalse(phone.storageIssue)
        XCTAssertEqual(phone.records, [old])
    }
}
