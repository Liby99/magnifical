// Cross-device sync of the CALENDAR LIST (not any calendar's contents). Each calendar's events live in
// its own zone (see CloudSync); this is a separate, always-on CKSyncEngine on a shared "Registry" zone
// holding one small record per calendar (id / name / createdAt / order). It lets a second device DISCOVER
// which calendars exist and their names even while those calendars are closed — opening one then syncs its
// items from its own zone. Local create/rename/remove enqueue an upsert/delete here; inbound changes merge
// into calendars.json (CalendarRegistry) and refresh the menu.
//
// Only started on the entitled signed build; the unsigned dev binary never touches CloudKit.

import CloudKit
import Foundation

@MainActor
final class RegistrySync: NSObject, CKSyncEngineDelegate {
    private static let recordType = "Calendar"
    private weak var engine: CalendarEngine?
    private let container: CKContainer
    private let zoneID = CKRecordZone.ID(zoneName: "Registry", ownerName: CKCurrentUserDefaultName)
    private var syncEngine: CKSyncEngine!
    private var starting = false
    private let progress = CloudSyncProgress(.registry)
    private var journal: RegistryJournal
    private var inbox = RegistryInbox()
    private var knownRecords: [String: CKRecord] = [:]
    private let stateURL: URL
    private let recordCacheURL: URL
    /// Read-only mode (the iPhone viewer): discover calendars, never push the local list. Mirrors
    /// CloudSync.readOnly — see there for the policy.
    private let readOnly: Bool

    init(engine: CalendarEngine, readOnly: Bool = false) {
        self.engine = engine
        self.readOnly = readOnly
        self.container = CKContainer(identifier: CloudSync.containerID)
        let base = calendarKitBaseDir() // beside calendars.json — the registry is app-wide, not per-calendar
        journal = RegistryJournal(file: base.appendingPathComponent("registry-uploads.json"))
        engine.syncMonitor.registryPending = journal.outstanding.count
        self.stateURL = base.appendingPathComponent("registrySync.bin")
        self.recordCacheURL = base.appendingPathComponent("registryRecords.plist")
        super.init()
    }

    /// Start when signed in. On first run, create the zone + push every local calendar; always fetch so a
    /// fresh device discovers calendars created elsewhere.
    func start() async {
        guard !starting, syncEngine == nil else { return }
        starting = true
        defer { starting = false }
        guard let engine, await engine.cloudSession.confirm(for: engine, container: container),
              self.engine === engine, engine.registrySync === self else { return }
        loadRecordCache()
        let savedState = loadState()
        let config = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase, stateSerialization: savedState, delegate: self
        )
        syncEngine = CKSyncEngine(config)
        if savedState == nil, !readOnly {
            #if os(iOS)
                // A new mobile installation should discover the server's registry
                // before offering edits. Its placeholder Main must not rename an
                // existing Mac calendar or revive a removed calendar.
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            #else
                enqueueFullPush(engine)
            #endif
        }
        if !readOnly { for id in journal.outstanding.keys { enqueue(id) } }
        cloudLog.notice("RegistrySync started (readOnly \(self.readOnly), freshState \(savedState == nil))")
        syncNow()
    }

    /// See CloudSync.enqueueFullPush — the registry's recovery path for a never-populated server.
    private func enqueueFullPush(_ engine: CalendarEngine) {
        guard let syncEngine else { return }
        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        syncEngine.state
            .add(pendingRecordZoneChanges: engine.allCalendars.map { .saveRecord(recordID(for: $0.id)) })
        cloudLog.notice("RegistrySync full push enqueued: \(engine.allCalendars.count) calendars")
    }

    /// Settings ▸ Developer ▸ "Push Everything to iCloud" (the calendar registry's half).
    /// Drops the cached server records for the re-offered ids first: the cache can carry
    /// ANOTHER environment's change tags (the dev↔prod split), which the server rejects as
    /// "Unknown Item — recordChangeTag specified, but record not found" — the production
    /// bring-up's last blocker. A fresh, tagless record creates cleanly; if the record DOES
    /// exist server-side the send conflicts and the local-wins machinery re-sends over it.
    func pushEverything() {
        guard !readOnly, let engine else { return }
        for c in engine.allCalendars {
            knownRecords[c.id] = nil
        }
        saveRecordCache()
        enqueueFullPush(engine)
        syncNow()
    }

    func stop() {
        engine?.syncMonitor.setRunning(.registry, false)
        engine?.syncMonitor.listDownloadBlocked = false
        engine?.syncMonitor.pendingCalendarRemovals.removeAll()
        engine = nil
        syncEngine = nil
    }

    func retryPending() {
        guard !readOnly else { return }
        for id in journal.outstanding.keys { enqueue(id) }
    }

    func syncNow() {
        guard let syncEngine else {
            Task { [weak self] in await self?.start() }
            return
        }
        guard let engine else { return }
        inbox.apply(to: engine)
        progress.refresh(syncEngine, zone: zoneID, monitor: engine.syncMonitor, readOnly: readOnly) { [weak self] in
            self?.syncEngine === syncEngine
        }
    }

    /// The registry owns only the list, never the calendars' items or assets.
    func nextFetchChangesOptions(_ context: CKSyncEngine.FetchChangesContext,
                                 syncEngine: CKSyncEngine) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        options.scope = .zoneIDs([zoneID])
        return options
    }

    /// ── Local mutations ────────────────────────────────────────────────────────────────────────────
    func upsertCalendar(_ id: String) {
        guard !readOnly else { return }
        journal.record(id, delete: false)
        enqueue(id)
    }

    func removeCalendar(_ id: String) {
        guard !readOnly else { return }
        knownRecords[id] = nil
        journal.record(id, delete: true)
        enqueue(id)
    }

    private func enqueue(_ id: String) {
        if journal.outstanding[id] != nil {
            inbox.discard(id)
            if let engine {
                inbox.updateRemovalHolds(engine.syncMonitor)
            }
            engine?.syncMonitor.listDownloadBlocked = !inbox.isEmpty && !inbox.waitingForZone
        }
        engine?.syncMonitor.registryPending = journal.outstanding.count
        engine?.syncMonitor.registryStorageError = journal.writeFailed
        if journal.writeFailed { cloudLog.error("Unable to persist pending calendar list operations") }
        guard let syncEngine, let current = journal.outstanding[id] else { return }
        let record = recordID(for: id)
        let save = CKSyncEngine.PendingRecordZoneChange.saveRecord(record)
        let remove = CKSyncEngine.PendingRecordZoneChange.deleteRecord(record)
        syncEngine.state.remove(pendingRecordZoneChanges: [current.delete ? save : remove])
        syncEngine.state.add(pendingRecordZoneChanges: [current.delete ? remove : save])
        if current.delete, id != CalendarRegistry.mainId, id != zoneID.zoneName {
            let doomed = CKRecordZone.ID(zoneName: id, ownerName: CKCurrentUserDefaultName)
            syncEngine.state.add(pendingDatabaseChanges: [.deleteZone(doomed)])
        }
    }

    /// ── Outbound: materialize a calendar's record from the local registry ────────────────────────────
    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        if readOnly || self.syncEngine !== syncEngine || engine?.cloudAccountScope == nil {
            return nil
        } // hard block: a read-only client sends NOTHING
        let scope = context.options.scope
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        var records: [CKRecord.ID: CKRecord] = [:]
        for change in pending {
            switch change {
            case let .saveRecord(id):
                records[id] = materialize(id)
                journal.begin(id.recordName)
            case let .deleteRecord(id): journal.begin(id.recordName)
            @unknown default: break
            }
        }
        let resolved = records
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { resolved[$0] }
    }

    private func materialize(_ id: CKRecord.ID) -> CKRecord? {
        let name = id.recordName
        guard let meta = engine?.registry.meta(name)
        else { return nil } // deleted locally → matching delete resolves it
        let r = knownRecords[name] ?? CKRecord(recordType: Self.recordType, recordID: id)
        r["name"] = meta.name as NSString
        r["createdAt"] = meta.createdAt as NSDate
        r["order"] = meta.order as NSNumber
        return r
    }

    /// ── Delegate event pump ──────────────────────────────────────────────────────────────────────
    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard self.syncEngine === syncEngine, let monitor = engine?.syncMonitor else { return }
        progress.observe(event, zone: zoneID, monitor: monitor)
        switch event {
        case let .stateUpdate(e):
            if inbox.isEmpty { saveState(e.stateSerialization) }
        case let .accountChange(e): handleAccountChange(e)
        case let .fetchedRecordZoneChanges(e):
            cloudLog
                .notice("RegistrySync fetched \(e.modifications.count) modifications, \(e.deletions.count) deletions")
            applyFetched(modifications: e.modifications, deletions: e.deletions)
        case let .didFetchRecordZoneChanges(e) where e.zoneID == zoneID:
            if let engine { inbox.finishZone(success: e.error == nil, engine: engine) }
        case let .sentRecordZoneChanges(e):
            if !e.savedRecords.isEmpty || !e.deletedRecordIDs.isEmpty {
                cloudLog
                    .notice(
                        "RegistrySync sent OK: \(e.savedRecords.count) saved, \(e.deletedRecordIDs.count) deleted (\(e.failedRecordSaves.count) failed)"
                    )
            }
            handleSent(e)
        default: break
        }
    }

    private func handleAccountChange(_ e: CKSyncEngine.Event.AccountChange) {
        switch e.changeType {
        case .signOut, .switchAccounts:
            engine?.accountDidChange()
        default: break
        }
    }

    /// ── Inbound: server records → local registry ──────────────────────────────────────────────────
    private func applyFetched(
        modifications: [CKDatabase.RecordZoneChange.Modification],
        deletions: [CKDatabase.RecordZoneChange.Deletion]
    ) {
        var upserts: [CalendarMeta] = []
        for m in modifications where m.record.recordID.zoneID == zoneID {
            let r = m.record
            knownRecords[r.recordID.recordName] = r
            guard journal.outstanding[r.recordID.recordName] == nil,
                  r.recordType == Self.recordType, let name = r["name"] as? String else { continue }
            upserts.append(CalendarMeta(
                id: r.recordID.recordName, name: name,
                createdAt: (r["createdAt"] as? Date) ?? .distantPast,
                order: (r["order"] as? Int) ?? 0
            ))
        }
        let deletes = deletions.filter {
            $0.recordID.zoneID == zoneID && journal.outstanding[$0.recordID.recordName] == nil
        }.map(\.recordID.recordName)
        for id in deletes {
            knownRecords[id] = nil
        }
        saveRecordCache()
        inbox.receivePage(upserts: upserts, deletes: deletes)
        if let engine {
            inbox.updateRemovalHolds(engine.syncMonitor)
        }
    }

    private func handleSent(_ e: CKSyncEngine.Event.SentRecordZoneChanges) {
        for saved in e.savedRecords {
            let name = saved.recordID.recordName
            knownRecords[name] = saved
            journal.acknowledge(name, deleted: false)
            enqueue(name)
        }
        for id in e.deletedRecordIDs {
            knownRecords[id.recordName] = nil
            journal.acknowledge(id.recordName, deleted: true)
            enqueue(id.recordName)
        }
        for (id, error) in e.failedRecordDeletes where error.code == .unknownItem {
            syncEngine.state.remove(pendingRecordZoneChanges: [.deleteRecord(id)])
            journal.acknowledge(id.recordName, deleted: true)
            enqueue(id.recordName)
        }
        for fail in e.failedRecordSaves {
            let id = fail.record.recordID
            if journal.outstanding[id.recordName]?.delete == true {
                enqueue(id.recordName)
                continue
            }
            switch fail.error.code {
            case .serverRecordChanged:
                if let server = fail.error.serverRecord {
                    knownRecords[id.recordName] = server
                }
                syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .zoneNotFound, .userDeletedZone:
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .unknownItem:
                // Cross-environment change tag (see CloudSync.handleSent) — shed + re-offer once.
                if knownRecords[id.recordName] != nil {
                    knownRecords[id.recordName] = nil
                    syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
                    cloudLog
                        .notice("RegistrySync shed stale change tag on \(id.recordName, privacy: .public), re-offering")
                } else {
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
                    cloudLog
                        .error(
                            "RegistrySync giving up on \(id.recordName, privacy: .public): unknownItem with no cached tag"
                        )
                }
            default: break
            }
        }
        saveRecordCache()
    }

    /// ── Persistence ────────────────────────────────────────────────────────────────────────────────
    private func recordID(for name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    private func loadState() -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func saveState(_ s: CKSyncEngine.State.Serialization) {
        try? JSONEncoder().encode(s).write(to: stateURL, options: .atomic)
    }

    private func loadRecordCache() {
        guard let data = try? Data(contentsOf: recordCacheURL),
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil))
              as? [String: Data] else { return }
        for (id, d) in dict {
            guard let coder = try? NSKeyedUnarchiver(forReadingFrom: d) else { continue }
            coder.requiresSecureCoding = true
            if let rec = CKRecord(coder: coder) {
                knownRecords[id] = rec
            }
            coder.finishDecoding()
        }
    }

    private func saveRecordCache() {
        var dict: [String: Data] = [:]
        for (id, rec) in knownRecords {
            let coder = NSKeyedArchiver(requiringSecureCoding: true)
            rec.encodeSystemFields(with: coder)
            dict[id] = coder.encodedData
        }
        let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try? data?.write(to: recordCacheURL, options: .atomic)
    }
}
