// Phase 2 — CloudKit sync via CKSyncEngine.
//
// The engine's in-memory value arrays stay the source of truth for the running app;
// this layer mirrors them to the CloudKit PRIVATE database (the user's own devices,
// keyed to their Apple ID — no server to run). CKSyncEngine owns scheduling, push
// delivery, retry, and change-tracking state; we own the item↔CKRecord mapping and
// conflict policy (last-writer-wins, favouring the local edit).
//
// Only started when the process actually carries the iCloud entitlement, so the
// unsigned `CalendarMac` dev binary stays local-only and never touches CloudKit.

import CalendarGeometry
import CloudKit
import Foundation
import os
import Security

/// Sync diagnostics (Xcode console / `log stream`, subsystem dev.magnifical.calendar,
/// category "cloud"). This layer used to be SILENT — `try?` swallowed every fetch error,
/// which made an empty first fetch on a fresh device undiagnosable (the 2026-08 phone
/// empty-calendar hunt). Shared with RegistrySync.
let cloudLog = Logger(subsystem: "dev.magnifical.calendar", category: "cloud")

/// Developer maintenance (Settings ▸ Developer): enumerate every zone in the private database and
/// delete the ones belonging to NO registered calendar — migration leftovers whose records linger
/// invisibly server-side (and, before inbound zone-filtering, resurrected deleted events). Never
/// touches registered calendars' zones, the Registry zone, or CloudKit's default zone. Reports the
/// pruned zone names. Caveat for multi-device users: a calendar created on another device whose
/// registry entry hasn't synced here yet would LOOK orphaned — sync all devices first.
@MainActor public func pruneOrphanCloudZones(completion: @escaping @Sendable (Result<[String], Error>) -> Void) {
    guard let list = try? CalendarRegistry.readExisting() else {
        completion(.failure(CocoaError(.fileReadCorruptFile)))
        return
    }
    var keep = Set(list.map(\.id))
    keep.insert("Registry") // RegistrySync's zone
    keep.insert(CKRecordZone.default().zoneID.zoneName)
    let db = CKContainer(identifier: CloudSync.containerID).privateCloudDatabase
    db.fetchAllRecordZones { zones, err in
        if let err {
            completion(.failure(err)); return
        }
        let orphans = (zones ?? []).map(\.zoneID).filter { !keep.contains($0.zoneName) }
        guard !orphans.isEmpty else {
            completion(.success([])); return
        }
        let op = CKModifyRecordZonesOperation(recordZonesToSave: nil, recordZoneIDsToDelete: orphans)
        op.modifyRecordZonesResultBlock = { result in
            switch result {
            case .success: completion(.success(orphans.map(\.zoneName)))
            case let .failure(e): completion(.failure(e))
            }
        }
        db.add(op)
    }
}

@MainActor
final class CloudSync: NSObject, CKSyncEngineDelegate {
    /// DELIBERATELY the legacy id — do NOT "fix" to match the dev.magnifical.calendar bundle id.
    /// Container ids are invisible to users and freely attach to any app id on the same team;
    /// every user's private database lives HERE, and moving containers would mean a client-side
    /// re-upload of all records from every device. The 2026-08 bundle-id rename kept it on purpose.
    static let containerID = "iCloud.dev.libirabu.calendar"

    // WEAK, not unowned: CKSyncEngine retains this delegate (and we retain it back), so CloudSync can
    // outlive the CalendarEngine that created it — a late callback (e.g. saveState) would then read a
    // dangling `unowned` and crash. Weak + guard makes those callbacks no-op once the engine is gone.
    private weak var engine: CalendarEngine?
    private let container: CKContainer
    /// Each MagnifiCal calendar syncs to its OWN CloudKit zone (zoneName = the calendar id), so calendars are
    /// disjoint on the server and deleting one = deleting its zone. The active calendar's CloudSync points
    /// here; switching calendars tears this down and starts a new CloudSync for the new zone.
    private let zoneID: CKRecordZone.ID
    private var syncEngine: CKSyncEngine!
    private var starting = false
    private let progress = CloudSyncProgress(.calendar)
    private var mirrorRecovery: Task<Void, Never>?
    private var inFlight: [String: UploadIntent] = [:]
    private let mirrorUploads = FileManager.default.temporaryDirectory
        .appendingPathComponent("calendar-upload-" + UUID().uuidString, isDirectory: true)

    /// Read-only mode (the iPhone viewer): fetch + apply remote changes, but NEVER send — no
    /// initial full push, no onLocalChange wiring, and nextRecordZoneChangeBatch returns nil so
    /// nothing can reach the server even if a change were enqueued somehow.
    private let readOnly: Bool

    /// System-fields cache: id → CKRecord carrying the server change-tag. Materialized
    /// records start from these so saves don't spuriously hit `serverRecordChanged`.
    private var knownRecords: [String: CKRecord] = [:]

    /// Census accessors (StoreCensus.swift): sync-layer state without exposing the internals.
    var recordCacheCount: Int {
        knownRecords.count
    }

    var pendingSendCount: Int {
        syncEngine?.state.pendingRecordZoneChanges.count ?? -1
    }

    private let recordCacheURL: URL

    init(engine: CalendarEngine, calendarId: String, readOnly: Bool = false) {
        self.engine = engine
        self.readOnly = readOnly
        self.container = CKContainer(identifier: CloudSync.containerID)
        self.zoneID = CKRecordZone.ID(zoneName: calendarId, ownerName: CKCurrentUserDefaultName)
        // Per-calendar record cache, beside that calendar's data.json / syncState.bin.
        self.recordCacheURL = calendarDir(calendarId).appendingPathComponent("records.plist")
        super.init()
    }

    /// True only when this binary is signed with the iCloud container entitlement.
    /// Reading it via SecTask is crash-safe (unlike constructing a CKContainer for a
    /// container the process isn't entitled to, which throws an uncatchable exception).
    static var isEntitled: Bool {
        guard !CalendarTestSession.isolated else { return false }
        #if targetEnvironment(simulator)
            // Unsigned simulator builds cannot initialize CKContainer. Opt into
            // live development sync explicitly with an entitled simulator build.
            return ProcessInfo.processInfo.environment["CC_SIMULATOR_CLOUD"] == "1"
        #elseif os(iOS)
            // iOS apps are always signed with their entitlements (a real build carries the
            // iCloud container), and SecTaskCreateFromSelf is macOS-only. So on iOS, sync is on.
            return true
        #else
            guard let task = SecTaskCreateFromSelf(nil) else { return false }
            let key = "com.apple.developer.icloud-container-identifiers" as CFString
            return SecTaskCopyValueForEntitlement(task, key, nil) != nil
        #endif
    }

    /// ── Status (for the settings UI) ──────────────────────────────────────────────
    /// Instance-free connectivity probe. Not entitled → `.localOnly` without ever building a
    /// CKContainer (which would throw for an unentitled process). Otherwise map the account status.
    static func iCloudStatus() async -> ICloudStatus {
        guard isEntitled else { return .localOnly }
        let status = await (try? CKContainer(identifier: containerID).accountStatus()) ?? .couldNotDetermine
        switch status {
        case .available: return .available
        case .noAccount: return .noAccount
        case .restricted: return .restricted
        case .temporarilyUnavailable: return .unavailable
        case .couldNotDetermine: return .unknown
        @unknown default: return .unknown
        }
    }

    /// ── Lifecycle ─────────────────────────────────────────────────────────────────
    func startIfAccountAvailable() async {
        guard !starting, syncEngine == nil, engine != nil else { return }
        starting = true
        defer { starting = false }
        guard let engine, await engine.cloudSession.confirm(for: engine, container: container),
              self.engine === engine, engine.cloud === self else { return }
        loadRecordCache()

        let savedState = loadState()
        let config = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: savedState,
            delegate: self
        )
        syncEngine = CKSyncEngine(config)
        cloudLog
            .notice(
                "CloudSync[\(self.zoneID.zoneName, privacy: .public)] started (readOnly \(self.readOnly), freshState \(savedState == nil))"
            )

        if !readOnly {
            engine.onLocalChange = { [weak self] upserts, deletes in
                self?.localChanged(upserts: upserts, deletes: deletes)
            }
        }
        startPeriodicSync()

        // First run on this device: create the zone and push everything we have. On a
        // fresh second device this set is small/empty and the initial fetch fills it in.
        // Read-only: never — the phone contributes nothing; the Mac creates the zone.
        if savedState == nil, !readOnly {
            #if os(iOS)
                // Existing phones can hold a stale, viewer-era mirror. Only edits
                // made on this device should ever be offered to the server.
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            #else
                enqueueFullPush(engine)
            #endif
        }
        engine.replayUploads()
        if !readOnly { localChanged(upserts: engine.externalMirrors.pending, deletes: []) }
        syncNow()
    }

    /// Enqueue the zone + EVERY local record — the first-run offer. Also the recovery path when
    /// the server side never accepted the records (e.g. sends failing silently against an
    /// undeployed production schema): the saved sync state believes everything is synced, so
    /// nothing would ever re-enqueue on its own. Conflicts resolve by the house policy (local
    /// wins), so re-offering records the server DOES have is harmless.
    private func enqueueFullPush(_ engine: CalendarEngine) {
        guard let syncEngine else { return }
        syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        let snap = engine.syncSnapshot()
        // Standalone overlay records for imported events the user has customized (color/promote/notes/tags).
        // Series overlays AND per-occurrence exclusions (the make-local-copy "exdate") — any
        // imported-key rich entry carrying user-authored data.
        let overlayIDs = (snap.rich ?? [:])
            .filter { CalendarEngine.hasImportedPrefix($0.key) && CalendarEngine.hasUserOverlay($0.value) }
            .map(\.key)
        let noteIDs = (snap.dailyNotes ?? [:]).filter { !$0.value.isEmpty }
            .map { Self.dnoteRecordName(forKey: $0.key) }
        // Attachment blobs referenced by this calendar's notes (present locally — an
        // unresolvable prefix has nothing to upload).
        let fileIDs = CalendarEngine.attachmentIds(in: snap)
            .compactMap { engine.attachments.resolveHash(forId: $0).map { Self.filePrefix + $0 } }
        let ids = engine.externalMirrors.names + snap.events.map(\.id) + snap.bands.map(\.id) + snap.deadlines.map(\.id)
            + overlayIDs + noteIDs + fileIDs + [CalendarEngine.trackNamesRecordID]
        syncEngine.state.add(pendingRecordZoneChanges: ids.map { .saveRecord(recordID(for: $0)) })
        cloudLog.notice("CloudSync[\(self.zoneID.zoneName, privacy: .public)] full push enqueued: \(ids.count) records")
    }

    /// Settings ▸ Developer ▸ "Push Everything to iCloud" (active calendar's zone + records).
    /// Also prunes STUCK pending sends aimed at foreign zones — the production bring-up found
    /// years-old queue entries for the legacy "Calendar" zone and for other calendars' zones,
    /// which retry (and fail "Zone Not Found") on every send, forever: this instance only ever
    /// creates ITS OWN zone, so those entries can never succeed here. Each calendar's own
    /// records are (re)offered by running the button with that calendar active.
    func pushEverything() {
        guard !readOnly, let engine, let syncEngine else { return }
        // Shed EVERY cached record first: the cache can carry another environment's change
        // tags (dev↔prod), which the server rejects as unknownItem — records then vanished
        // silently via the old give-up branch. Fresh tagless records create cleanly; ones the
        // server truly has come back serverRecordChanged and converge through local-wins.
        knownRecords.removeAll()
        saveRecordCache()
        let foreign = syncEngine.state.pendingRecordZoneChanges.filter { change in
            switch change {
            case let .saveRecord(id), let .deleteRecord(id): id.zoneID != zoneID
            @unknown default: false
            }
        }
        if !foreign.isEmpty {
            syncEngine.state.remove(pendingRecordZoneChanges: foreign)
            cloudLog
                .notice(
                    "CloudSync[\(self.zoneID.zoneName, privacy: .public)] pruned \(foreign.count) stuck pending sends aimed at foreign zones"
                )
        }
        enqueueFullPush(engine)
        syncNow()
    }

    func retryPending() {
        guard !readOnly, syncEngine != nil, let engine else { return }
        engine.replayUploads()
        localChanged(upserts: engine.externalMirrors.pending, deletes: [])
    }

    func syncNow() {
        guard let syncEngine else {
            Task { [weak self] in await self?.startIfAccountAvailable() }
            return
        }
        guard let engine else { return }
        if engine.externalMirrors.retryLocalStorage() {
            engine.externalCopiesChanged()
            if !readOnly { localChanged(upserts: engine.externalMirrors.pending, deletes: []) }
        }
        retryMissingMirrors()
        progress.refresh(syncEngine, zone: zoneID, monitor: engine.syncMonitor, readOnly: readOnly) { [weak self] in
            self?.syncEngine === syncEngine
        }
    }

    /// CKSyncEngine can advance its change cursor even when a CKAsset was
    /// missing or damaged. Retry only those ids on startup and subsequent syncs.
    private func retryMissingMirrors() {
        guard mirrorRecovery == nil, let engine, let scope = engine.cloudAccountScope,
              !engine.externalMirrors.listingFailed, !engine.externalMirrors.downloads.isEmpty else { return }
        let tickets = engine.externalMirrors.downloads
        let database = container.privateCloudDatabase
        mirrorRecovery = Task { [weak self, weak engine] in
            guard let self, let engine else { return }
            defer { self.mirrorRecovery = nil }
            await ExternalMirrorRecovery.fetch(tickets, in: self.zoneID, current: { name, ticket in
                self.engine === engine && engine.cloud === self && engine.cloudAccountScope == scope
                    && engine.activeCalendarId == self.zoneID.zoneName
                    && engine.externalMirrors.wantsDownload(name, ticket: ticket)
            }, load: { id in
                try await database.record(for: id)
            }, receive: { record in
                self.knownRecords[record.recordID.recordName] = record
                if self.receiveMirror(record) { engine.externalCopiesChanged() }
                self.saveRecordCache()
            })
        }
    }

    /// Detach before switching calendars so late callbacks cannot update the new calendar.
    func stop() {
        engine?.syncMonitor.setRunning(.calendar, false)
        mirrorRecovery?.cancel()
        mirrorRecovery = nil
        periodicTimer?.invalidate(); periodicTimer = nil
        engine?.onLocalChange = nil
        engine = nil
        syncEngine = nil
        try? FileManager.default.removeItem(at: mirrorUploads)
    }

    /// CKSyncEngine already syncs on push, but pushes aren't always delivered (no APNs, backgrounded,
    /// throttled). A modest periodic fetch backstops that and keeps "last synced" moving predictably.
    private var periodicTimer: Timer?
    private static let periodInterval: TimeInterval = 300 // 5 minutes
    private func startPeriodicSync() {
        periodicTimer?.invalidate()
        periodicTimer = Timer.scheduledTimer(withTimeInterval: Self.periodInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncNow() }
        }
    }

    /// ── Outbound: local edits → pending CloudKit changes ──────────────────────────
    private func localChanged(upserts: [String], deletes: [String]) {
        guard let syncEngine else {
            cloudLog.error("dnote[3-enqueue] DROPPED — no syncEngine (upserts \(upserts.count))")
            return
        }
        let dn = upserts.filter { $0.hasPrefix(Self.dnotePrefix) }
        if !dn.isEmpty {
            cloudLog.notice("dnote[3-enqueue] \(dn.joined(separator: " "), privacy: .public)")
        }
        var pending: [CKSyncEngine.PendingRecordZoneChange] = []
        pending += upserts.map { .saveRecord(recordID(for: $0)) }
        pending += deletes.map { .deleteRecord(recordID(for: $0)) }
        for id in deletes {
            knownRecords[id] = nil
        }
        // Latest intent wins, including undo of a deletion before the next send.
        let obsolete: [CKSyncEngine.PendingRecordZoneChange] =
            upserts.map { .deleteRecord(recordID(for: $0)) } + deletes.map { .saveRecord(recordID(for: $0)) }
        syncEngine.state.remove(pendingRecordZoneChanges: obsolete)
        syncEngine.state.add(pendingRecordZoneChanges: pending)
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        if readOnly || self.syncEngine !== syncEngine || engine?.cloudAccountScope == nil
            || engine?.syncMonitor.storageIssue != nil
            || engine?.syncMonitor.pendingCalendarRemovals.contains(zoneID.zoneName) == true {
            return nil
        } // hard block: a read-only client sends NOTHING
        let scope = context.options.scope
        let raw = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        // Dedupe per record id: the same record gets queued repeatedly (edit bursts, conflict
        // re-enqueues), and a batch holding one id twice is rejected WHOLESALE by the server
        // ("You can't save the same record twice") — poisoning every send, so no local edit ever
        // reaches iCloud. One change per id; a pending delete beats a stale save.
        var deletes = Set<CKRecord.ID>()
        for change in raw {
            if case let .deleteRecord(id) = change {
                deletes.insert(id)
            }
        }
        var seen = Set<CKRecord.ID>()
        let pending = raw.filter { change in
            switch change {
            case let .saveRecord(id):
                !deletes.contains(id) && engine?.externalMirrors.downloads[id.recordName] == nil
                    && seen.insert(id).inserted
            case let .deleteRecord(id): seen.insert(id).inserted
            @unknown default: true
            }
        }
        guard !pending.isEmpty, let engine else { return nil }
        let dnPending = pending.compactMap { change -> String? in
            if case let .saveRecord(id) = change, id.recordName.hasPrefix(Self.dnotePrefix) {
                return id.recordName
            }
            return nil
        }
        if !dnPending.isEmpty {
            cloudLog.notice("dnote[4-batch] \(dnPending.joined(separator: " "), privacy: .public)")
        }
        let snap = engine.syncSnapshot()
        // Materialize up front on the main actor (touches knownRecords); the provider
        // closure, which CKSyncEngine calls off-actor, only reads the plain dictionary.
        var records: [CKRecord.ID: CKRecord] = [:]
        for change in pending {
            if case let .saveRecord(id) = change {
                records[id] = materialize(id, from: snap)
            }
        }
        for change in pending {
            switch change {
            case let .saveRecord(id), let .deleteRecord(id):
                if id.zoneID == zoneID { inFlight[id.recordName] = engine.unsent[id.recordName] }
            @unknown default: break
            }
        }
        let resolved = records // immutable capture for the off-actor provider closure
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            resolved[recordID]
        }
    }

    /// ── Delegate event pump ───────────────────────────────────────────────────────
    /// Scope fetches to THIS calendar's zone — the registry has its own engine (RegistrySync),
    /// and other calendars' zones are none of this engine's business (see the zone filter in
    /// applyFetched, which this makes cheap as well as correct).
    func nextFetchChangesOptions(_ context: CKSyncEngine.FetchChangesContext,
                                 syncEngine: CKSyncEngine) async -> CKSyncEngine.FetchChangesOptions {
        var opts = CKSyncEngine.FetchChangesOptions()
        opts.scope = .zoneIDs([zoneID])
        return opts
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard self.syncEngine === syncEngine, let monitor = engine?.syncMonitor else { return }
        progress.observe(event, zone: zoneID, monitor: monitor)
        switch event {
        case let .stateUpdate(e):
            if engine?.externalMirrors.canSaveCursor == true { saveState(e.stateSerialization) }
        case let .accountChange(e):
            handleAccountChange(e)
        case let .fetchedRecordZoneChanges(e):
            cloudLog
                .notice(
                    "CloudSync[\(self.zoneID.zoneName, privacy: .public)] fetched \(e.modifications.count) modifications, \(e.deletions.count) deletions"
                )
            applyFetched(modifications: e.modifications, deletions: e.deletions)
        case let .sentRecordZoneChanges(e):
            if !e.savedRecords.isEmpty || !e.deletedRecordIDs.isEmpty || !e.failedRecordSaves.isEmpty {
                cloudLog
                    .notice(
                        "CloudSync[\(self.zoneID.zoneName, privacy: .public)] sent: \(e.savedRecords.count) saved, \(e.deletedRecordIDs.count) deleted, \(e.failedRecordSaves.count) failed"
                    )
            }
            handleSent(e)
        case .didFetchChanges, .didSendChanges, .fetchedDatabaseChanges, .sentDatabaseChanges,
             .willFetchChanges, .willFetchRecordZoneChanges,
             .didFetchRecordZoneChanges, .willSendChanges:
            break
        @unknown default:
            break
        }
    }

    private func handleAccountChange(_ e: CKSyncEngine.Event.AccountChange) {
        switch e.changeType {
        case .signOut, .switchAccounts:
            engine?.accountDidChange()
        case .signIn:
            break
        @unknown default:
            break
        }
    }

    /// ── Inbound: server records → engine ──────────────────────────────────────────
    private func applyFetched(
        modifications: [CKDatabase.RecordZoneChange.Modification],
        deletions: [CKDatabase.RecordZoneChange.Deletion]
    ) {
        var events: [TimedEvent] = [], bands: [BandEvent] = [], deadlines: [Deadline] = []
        var rich: [String: RichFields] = [:]
        var dailyNotes: [String: String] = [:]
        var trackNames: [[String]]? = nil
        var attachmentsArrived = 0
        var displayChanged = false
        // LOCAL WINS: any record with a pending (un-pushed) local change is NEWER here than on the
        // server — applying the fetched copy would revert the user's edit under their cursor (the
        // "rename keeps reverting" bug: the echo landed inside commitTxn's 0.6s window, turned the
        // edit into a detected no-op, and even suppressed the persist). Skip those records entirely
        // — including their knownRecords tag, so our eventual push conflicts (serverRecordChanged)
        // and re-pushes the local copy over the server's. Display NEVER waits on, nor is dictated
        // by, the cloud; the server converges to us.
        engine?.flushPendingEdits()
        var locallyDirty = Set((syncEngine?.state.pendingRecordZoneChanges ?? []).map { change -> String in
            switch change {
            case let .saveRecord(id), let .deleteRecord(id): id.recordName
            @unknown default: ""
            }
        })
        if let engine { locallyDirty.formUnion(engine.unsent.keys) }
        // ZONE FILTER: a CKSyncEngine fetches the WHOLE private database, but this CloudSync owns
        // exactly ONE calendar zone. Without the filter, records living in OTHER zones (another
        // calendar, or a legacy/migration leftover) merged into this calendar on every fetch —
        // and since deletes target THIS zone (recordID(for:)), the server answered unknownItem
        // and the ghosts resurrected on the next fetch, forever.
        for m in modifications where m.record.recordID.zoneID == zoneID
            && (!locallyDirty.contains(m.record.recordID.recordName)
                || m.record.recordType == ExternalMirrorAsset.type) {
            let r = m.record
            let name = r.recordID.recordName
            knownRecords[name] = r
            switch r.recordType {
            case ExternalMirrorAsset.type:
                if receiveMirror(r) { displayChanged = true }
            case "TimedEvent": if let v = decodeEvent(r) {
                    events.append(v); rich[name] = readRich(r)
                }
            case "BandEvent": if let v = decodeBand(r) {
                    bands.append(v); rich[name] = readRich(r)
                }
            case "Deadline": if let v = decodeDeadline(r) {
                    deadlines.append(v); rich[name] = readRich(r)
                }
            case "TrackNames": trackNames = decodeTrackNames(r)
            case "Overlay": rich[name] = readRich(r) // imported-event overlay: no body, merges into richById
            case "DailyNote":
                if let key = (r["key"] as? String) ?? Self.dnoteKey(fromRecordName: name),
                   let text = r["text"] as? String {
                    dailyNotes[key] = text
                }
            case "NoteFile":
                // Attachment blob arriving: hash-verify into the CAS (adoptRemote drops a
                // payload that doesn't match its declared sha256). Repainted below.
                if let hash = r["sha256"] as? String,
                   let asset = r["payload"] as? CKAsset, let file = asset.fileURL,
                   engine?.attachments.adoptRemote(
                       fileURL: file, declaredHash: hash,
                       name: r["name"] as? String ?? "file",
                       uti: r["uti"] as? String ?? "public.data"
                   ) == true {
                    attachmentsArrived += 1
                }
            default: break
            }
        }
        // Same local-wins rule for deletions: a server delete of a record we're about to save
        // must not remove it locally — our pending save recreates it server-side.
        let deletedNames = deletions.filter { $0.recordID.zoneID == zoneID }
            .map(\.recordID.recordName).filter { !locallyDirty.contains($0) }
        for id in deletedNames {
            knownRecords[id] = nil
        }
        // A deleted NoteFile record means THAT CALENDAR stopped referencing the blob — the
        // LOCAL blob is never deleted from the cloud side (the P3 sweep is the only local-
        // space authority), and file- names must not reach applyRemote as item ids.
        for name in deletedNames where name.hasPrefix(ExternalMirrorRecord.prefix) {
            guard let engine else { continue }
            if engine.externalMirrors.receiveDeletion(name) { displayChanged = true }
            engine.syncMonitor.externalStoreError = engine.externalMirrors.storageIssue
        }
        if displayChanged { engine?.externalCopiesChanged() }
        let deletedIDs = deletedNames.filter {
            !$0.hasPrefix(Self.filePrefix) && !$0.hasPrefix(ExternalMirrorRecord.prefix)
        }
        saveRecordCache()
        if !events.isEmpty || !bands.isEmpty || !deadlines.isEmpty || trackNames != nil || !deletedIDs.isEmpty
            || !rich.isEmpty || !dailyNotes.isEmpty {
            engine?.applyRemote(events: events, bands: bands, deadlines: deadlines,
                                trackNames: trackNames, deletedIDs: deletedIDs, rich: rich,
                                dailyNotes: dailyNotes)
        }
        if attachmentsArrived > 0 {
            cloudLog.notice("CloudSync[\(self.zoneID.zoneName, privacy: .public)] adopted \(attachmentsArrived) attachment blob(s)")
            engine?.attachmentsDidArrive() // repaint waiting cards (no note text changed)
        }
    }

    /// A refresh can race a removal or a more recent fetch from another
    /// authorized device. Compare the payloads before deciding which to send.
    private func receiveMirror(_ record: CKRecord) -> Bool {
        guard let engine else { return false }
        let changed = engine.externalMirrors.receiveAsset(record)
        let name = record.recordID.recordName
        engine.syncMonitor.externalPending = engine.externalMirrors.pending.count
        engine.syncMonitor.externalStoreError = engine.externalMirrors.storageIssue
        if !readOnly {
            let edit = CKSyncEngine.PendingRecordZoneChange.saveRecord(record.recordID)
            if engine.externalMirrors.downloads[name] == nil && engine.externalMirrors.pending.contains(name) {
                syncEngine.state.add(pendingRecordZoneChanges: [edit])
            } else {
                syncEngine.state.remove(pendingRecordZoneChanges: [edit])
            }
        }
        return changed
    }

    private func handleSent(_ e: CKSyncEngine.Event.SentRecordZoneChanges) {
        for saved in e.savedRecords {
            knownRecords[saved.recordID.recordName] = saved
            if saved.recordType == ExternalMirrorAsset.type, let engine,
               !engine.syncMonitor.pendingCalendarRemovals.contains(zoneID.zoneName),
               let raw = saved["revision"] as? String, let revision = UUID(uuidString: raw) {
                let name = saved.recordID.recordName
                engine.externalMirrors.acknowledge(name, revision: revision)
                engine.syncMonitor.externalPending = engine.externalMirrors.pending.count
                try? FileManager.default.removeItem(at: mirrorUploads
                    .appendingPathComponent(revision.uuidString + ".json"))
                if engine.externalMirrors.pending.contains(name), !readOnly {
                    localChanged(upserts: [name], deletes: [])
                }
            }
            if saved.recordID.recordName.hasPrefix(Self.dnotePrefix) {
                cloudLog.notice("dnote[6-saved] \(saved.recordID.recordName, privacy: .public) ✓ server accepted")
            }
        }
        guard !readOnly else { saveRecordCache(); return } // unreachable (nothing sends) — belt and braces
        var receipts: [String: UploadIntent] = [:]
        func accept(_ id: CKRecord.ID, delete: Bool) {
            guard id.zoneID == zoneID, let sent = inFlight[id.recordName], sent.delete == delete else { return }
            receipts[id.recordName] = sent
            inFlight[id.recordName] = nil
        }
        for saved in e.savedRecords { accept(saved.recordID, delete: false) }
        for id in e.deletedRecordIDs { accept(id, delete: true) }
        // A missing record already satisfies a deletion (e.g. after a replay).
        for (id, error) in e.failedRecordDeletes where error.code == .unknownItem {
            accept(id, delete: true)
            syncEngine.state.remove(pendingRecordZoneChanges: [.deleteRecord(id)])
        }
        engine?.acknowledgeUploads(receipts)
        for fail in e.failedRecordSaves {
            let name = fail.record.recordID.recordName
            // STUCK-QUEUE KILL SWITCH: pending sends aimed at OTHER zones (the legacy
            // "Calendar" zone, other calendars) can never converge from this instance — and
            // every failure branch just recycled them: serverRecordChanged adopted-and-
            // re-enqueued (an endless oplock loop when the zone exists, as in dev),
            // zoneNotFound re-added blindly (when it doesn't, as in production). The churn
            // starved everything queued behind them — the 2026-09-04 "DailyNote never
            // appears" hunt. Whatever the error: a foreign-zone failure is dropped, logged.
            if name.hasPrefix(Self.dnotePrefix) {
                cloudLog
                    .error(
                        "dnote[6-FAILED] \(name, privacy: .public): code \(fail.error.code.rawValue) — \(fail.error.localizedDescription, privacy: .public)"
                    )
            }
            guard fail.record.recordID.zoneID == zoneID else {
                // CKSyncEngine keeps FAILED saves pending until explicitly removed — logging
                // without removal meant the whole doomed set rode along in EVERY batch,
                // failing oplock and taking innocent same-zone records down with it.
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(fail.record.recordID)])
                cloudLog
                    .notice(
                        "CloudSync[\(self.zoneID.zoneName, privacy: .public)] dropping stuck foreign-zone send \(name, privacy: .public) (zone \(fail.record.recordID.zoneID.zoneName, privacy: .public), \(fail.error.code.rawValue))"
                    )
                continue
            }
            if engine?.unsent[name]?.delete == true {
                // A delete superseded this failed save while it was in flight.
                engine?.replayUploads([name])
                continue
            }
            switch fail.error.code {
            case .serverRecordChanged:
                // Adopt the server change-tag, then re-enqueue our save so the local edit
                // wins (last-writer-wins, local-favoured). Rare for a single user.
                if let server = fail.error.serverRecord {
                    knownRecords[name] = server
                    if server.recordType == ExternalMirrorAsset.type {
                        if receiveMirror(server) { engine?.externalCopiesChanged() }
                        continue
                    }
                }
                syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(fail.record.recordID)])
            case .zoneNotFound, .userDeletedZone:
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(fail.record.recordID)])
            case .unknownItem:
                // "recordChangeTag specified, but record not found": our cached copy carries a
                // change tag from ANOTHER environment (the dev↔prod split) — the server has
                // never seen this record. Shed the poisoned cache entry and re-offer once as a
                // fresh, tagless record; with no cached tag left this cannot loop.
                if knownRecords[name] != nil {
                    knownRecords[name] = nil
                    syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(fail.record.recordID)])
                    cloudLog
                        .notice(
                            "CloudSync[\(self.zoneID.zoneName, privacy: .public)] shed stale change tag on \(name, privacy: .public), re-offering"
                        )
                } else {
                    syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(fail.record.recordID)])
                    cloudLog
                        .error(
                            "CloudSync[\(self.zoneID.zoneName, privacy: .public)] giving up on \(name, privacy: .public): unknownItem with no cached tag"
                        )
                }
            case .serverRejectedRequest:
                // Permanent — but never again silently: this branch ate records for days.
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(fail.record.recordID)])
                cloudLog
                    .error(
                        "CloudSync[\(self.zoneID.zoneName, privacy: .public)] giving up on \(name, privacy: .public): serverRejectedRequest"
                    )
            default:
                break // transient — CKSyncEngine retries automatically
            }
        }
        saveRecordCache()
    }

    /// ── Item ⇄ CKRecord mapping ───────────────────────────────────────────────────
    private func recordID(for name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    /// Daily/scope notes sync as their own "DailyNote" records (they had NO record type at
    /// all — the 2026-09-04 census found 35 notes on the Mac, forever 0 on the phone, taking
    /// the NOTE tab and every note-sourced todo with them). Record name = "dnote-" + the
    /// storage key with ":" sanitized ("week:2026-08-16" → "dnote-week_2026-08-16"); the true
    /// key rides in a field and the sanitization is reversible (keys never contain "_").
    static let dnotePrefix = "dnote-"
    /// NoteFile records (attachment blobs, design §6): record name = "file-" + the blob's FULL
    /// sha256; fields sha256/name/uti/bytes + the CKAsset payload. One record per (calendar,
    /// blob): every zone whose notes reference a hash carries its own copy, so removing a
    /// calendar's zone can never break another calendar's attachments.
    static let filePrefix = "file-"

    static func dnoteRecordName(forKey key: String) -> String {
        dnotePrefix + key.replacingOccurrences(of: ":", with: "_")
    }

    static func dnoteKey(fromRecordName name: String) -> String? {
        guard name.hasPrefix(dnotePrefix) else { return nil }
        let raw = String(name.dropFirst(dnotePrefix.count))
        if raw.hasPrefix("week_") {
            return "week:" + raw.dropFirst(5)
        }
        if raw.hasPrefix("month_") {
            return "month:" + raw.dropFirst(6)
        }
        return raw
    }

    private func base(_ name: String, _ type: CKRecord.RecordType) -> CKRecord {
        knownRecords[name] ?? CKRecord(recordType: type, recordID: recordID(for: name))
    }

    /// ── Full-fidelity fields (notes/tags/recurrence/…) the lean item types don't carry ──
    /// Write them onto the record, clearing any that are absent so an edit can't leave a stale value.
    private func writeRich(_ r: CKRecord, _ rf: RichFields?) {
        r["notes"] = rf?.notes as CKRecordValue?
        r["tags"] = ((rf?.tags.isEmpty == false) ? rf?.tags : nil) as CKRecordValue?
        r["repeatJSON"] = rf?.repeatJSON as CKRecordValue?
        r["promoteTrack"] = rf?.promoteTrack.map { NSNumber(value: $0) } as CKRecordValue?
        r["originTz"] = rf?.originTz as CKRecordValue?
        r["source"] = (rf?.source ?? "manual") as NSString
        r["hidden"] = ((rf?.hidden ?? false) ? 1 : 0) as NSNumber
        r["createdByAI"] = ((rf?.createdByAI ?? false) ? 1 : 0) as NSNumber
        r["colorOverride"] = rf?.colorOverride as CKRecordValue?
        r["userHidden"] = ((rf?.userHidden ?? false) ? 1 : 0) as NSNumber
        // Per-occurrence notes (recurring "This Event" notes), as a JSON string field. This was
        // MISSING: the record round-trip dropped them, and since inbound sync replaces richById
        // wholesale, every fetched echo wiped locally-saved occurrence notes.
        r["occurrenceNotesJSON"] = (rf?.occurrenceNotes)
            .flatMap { try? JSONEncoder().encode($0) }
            .flatMap { String(data: $0, encoding: .utf8) } as CKRecordValue?
    }

    private func readRich(_ r: CKRecord) -> RichFields {
        var rf = readRichBase(r)
        rf.occurrenceNotes = (r["occurrenceNotesJSON"] as? String)
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }
        return rf
    }

    private func readRichBase(_ r: CKRecord) -> RichFields {
        RichFields(
            notes: r["notes"] as? String,
            tags: (r["tags"] as? [String]) ?? [],
            repeatJSON: r["repeatJSON"] as? String,
            promoteTrack: r["promoteTrack"] as? Int,
            originTz: r["originTz"] as? String,
            source: (r["source"] as? String) ?? "manual",
            hidden: ((r["hidden"] as? Int) ?? 0) != 0,
            createdByAI: ((r["createdByAI"] as? Int) ?? 0) != 0,
            colorOverride: r["colorOverride"] as? String,
            userHidden: ((r["userHidden"] as? Int) ?? 0) != 0
        )
    }

    /// Build the CKRecord to save for `recordID` from the current snapshot, or nil if the
    /// item is gone (a stale save that a matching delete will resolve).
    private func materialize(_ id: CKRecord.ID, from snap: PersistedState) -> CKRecord? {
        let name = id.recordName
        if name.hasPrefix(ExternalMirrorRecord.prefix) {
            guard let value = engine?.externalMirrors.record(name) else { return nil }
            let record = base(name, ExternalMirrorAsset.type)
            do {
                try ExternalMirrorAsset.encode(value, into: record, folder: mirrorUploads)
                return record
            } catch {
                engine?.syncMonitor.externalStoreError = true
                return nil
            }
        }
        if name == CalendarEngine.trackNamesRecordID {
            let r = base(name, "TrackNames")
            r["json"] = jsonString(snap.monthTrackNames ?? []) as CKRecordValue?
            return r
        }
        if name.hasPrefix(Self.filePrefix) {
            // Attachment blob: the payload streams straight from the CAS (the blob path is
            // content-addressed and immutable, so it stays valid for the async upload).
            let hash = String(name.dropFirst(Self.filePrefix.count))
            guard let store = engine?.attachments, let url = store.url(forId: hash),
                  let meta = store.meta(forId: hash) else {
                cloudLog.error("NoteFile materialize NIL for \(name.prefix(21), privacy: .public)… — blob absent")
                return nil
            }
            let r = base(name, "NoteFile")
            r["sha256"] = hash as NSString
            r["name"] = meta.name as NSString
            r["uti"] = meta.uti as NSString
            r["bytes"] = meta.bytes as NSNumber
            r["payload"] = CKAsset(fileURL: url)
            return r
        }
        if let key = Self.dnoteKey(fromRecordName: name) {
            // Note gone/emptied since enqueue → nothing to save (the delta emits a DELETE for
            // clears; a dropped save here is the correct no-op, not a silent loss).
            guard let text = snap.dailyNotes?[key], !text.isEmpty else {
                cloudLog
                    .error(
                        "dnote[5-materialize] NIL for \(name, privacy: .public) — key absent/empty in snapshot (notes in snap: \(snap.dailyNotes?.count ?? -1))"
                    )
                return nil
            }
            let r = base(name, "DailyNote")
            r["key"] = key as NSString
            r["text"] = text as NSString
            cloudLog.notice("dnote[5-materialize] built \(name, privacy: .public) (\(text.count) chars)")
            return r
        }
        if let e = snap.events.first(where: { $0.id == name }) {
            let r = base(name, "TimedEvent")
            r["year"] = e.year as NSNumber; r["month"] = e.month as NSNumber; r["day"] = e.day as NSNumber
            r["startHour"] = Double(e.startHour) as NSNumber; r["endHour"] = Double(e.endHour) as NSNumber
            r["title"] = e.title as NSString; r["color"] = e.color as NSString
            r["anchorTz"] = e
                .anchorTz as CKRecordValue? // the event's timezone anchor — must round-trip or it stops converting
            writeRich(r, snap.rich?[name]); return r
        }
        if let b = snap.bands.first(where: { $0.id == name }) {
            let r = base(name, "BandEvent")
            r["year"] = b.year as NSNumber; r["month"] = b.month as NSNumber; r["track"] = b.track as NSNumber
            r["startDay"] = b.startDay as NSNumber; r["endDay"] = b.endDay as NSNumber
            r["title"] = b.title as NSString; r["color"] = b.color as NSString
            writeRich(r, snap.rich?[name]); return r
        }
        if let d = snap.deadlines.first(where: { $0.id == name }) {
            let r = base(name, "Deadline")
            r["year"] = d.year as NSNumber; r["month"] = d.month as NSNumber; r["day"] = d.day as NSNumber
            r["hour"] = Double(d.hour) as NSNumber; r["title"] = d.title as NSString; r["color"] = d.color as NSString
            r["originTz"] = d.originTz as CKRecordValue?
            r["anchorTz"] = d.anchorTz as CKRecordValue? // timezone anchor — must round-trip or it stops converting
            writeRich(r, snap.rich?[name]); return r
        }
        // No body of ours: a user overlay on an imported event — the SERIES key (color / promote /
        // notes / tags / hide) or a PER-OCCURRENCE key (the make-local-copy exclusion, userHidden).
        // Sync it as a standalone "Overlay" record so it reaches the other devices.
        if CalendarEngine.hasImportedPrefix(name), let rf = snap.rich?[name] {
            let r = base(name, "Overlay")
            writeRich(r, rf); return r
        }
        return nil
    }

    private func decodeEvent(_ r: CKRecord) -> TimedEvent? {
        guard let month = r["month"] as? Int, let day = r["day"] as? Int,
              let sh = r["startHour"] as? Double, let eh = r["endHour"] as? Double,
              let title = r["title"] as? String, let color = r["color"] as? String else { return nil }
        return TimedEvent(id: r.recordID.recordName, year: (r["year"] as? Int) ?? 0, month: month, day: day,
                          startHour: CGFloat(sh), endHour: CGFloat(eh), title: title, color: color,
                          // Legacy records (pre-anchor) carried device-local wall-clock → default to the device zone
                          // rather than nil, so a fetched item keeps converting without waiting for an app restart.
                          anchorTz: (r["anchorTz"] as? String) ?? DeadlineTZ.concrete("auto"))
    }

    private func decodeBand(_ r: CKRecord) -> BandEvent? {
        guard let year = r["year"] as? Int, let month = r["month"] as? Int, let track = r["track"] as? Int,
              let sd = r["startDay"] as? Int, let ed = r["endDay"] as? Int,
              let title = r["title"] as? String, let color = r["color"] as? String else { return nil }
        return BandEvent(id: r.recordID.recordName, year: year, month: month, track: track,
                         startDay: sd, endDay: ed, title: title, color: color)
    }

    private func decodeDeadline(_ r: CKRecord) -> Deadline? {
        guard let year = r["year"] as? Int, let month = r["month"] as? Int, let day = r["day"] as? Int,
              let hour = r["hour"] as? Double, let title = r["title"] as? String,
              let color = r["color"] as? String else { return nil }
        return Deadline(id: r.recordID.recordName, year: year, month: month, day: day,
                        hour: CGFloat(hour), title: title, color: color, originTz: r["originTz"] as? String,
                        anchorTz: (r["anchorTz"] as? String) ?? DeadlineTZ.concrete("auto"))
    }

    private func decodeTrackNames(_ r: CKRecord) -> [[String]]? {
        guard let json = r["json"] as? String, let data = json.data(using: .utf8),
              let names = try? JSONDecoder().decode([[String]].self, from: data) else { return nil }
        return names
    }

    private func jsonString(_ names: [[String]]) -> String {
        (try? String(data: JSONEncoder().encode(names), encoding: .utf8) ?? "") ?? ""
    }

    /// ── Persistence: CKSyncEngine state + record-metadata cache ───────────────────
    private func loadState() -> CKSyncEngine.State.Serialization? {
        guard let data = engine?.loadSyncState() else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }

    private func saveState(_ s: CKSyncEngine.State.Serialization) {
        engine?.saveSyncState(try? JSONEncoder().encode(s))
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
