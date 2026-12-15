// CalendarEngine+Persistence — the data lifecycle: store save/load deltas, the cloud-sync
// seam (CKSyncEngine control + inbound applyRemote), anchor migration, and bulk
// import/export (.mdc backups, .ics, replaceAll).

import CalendarGeometry
import CoreGraphics
import Foundation

extension CalendarEngine {
    /// Start CloudKit sync when this build carries the iCloud entitlement (the signed
    /// CalendarApp). The unsigned CalendarMac dev binary isn't entitled → no-op, local-only.
    func enableCloudSyncIfEntitled() {
        // NEVER sync in a recording/demo session: it would pull the user's real iCloud calendar into the
        // throwaway store (a privacy leak into GIFs), defeating the isolation. Mirrors importAppleCalendar's
        // demo guard.
        guard CloudSync.isEntitled, !Self.isDemoMode, syncMonitor.storageIssue != .unreadable else { return }
        syncMonitor.activate(registry.activeId)
        let c = CloudSync(engine: self, calendarId: registry.activeId, // sync the ACTIVE calendar's zone
                          readOnly: cloudReadOnly)
        cloud = c
        // Start tracking before the async account probe. Offline changes still
        // land in the per-calendar journal even if CloudKit takes hours to start.
        beginSyncTracking()
        Task { await c.startIfAccountAvailable() }
        // The calendar LIST syncs independently of which calendar is open — started once, kept across
        // switches (stopCloudSync leaves it alone).
        if registrySync == nil {
            let rs = RegistrySync(engine: self, readOnly: cloudReadOnly)
            registrySync = rs
            Task { await rs.start() }
        }
    }

    /// Developer maintenance: re-offer the ACTIVE calendar's zone+records and the whole calendar
    /// registry to the server. The recovery path for a server that never accepted the data
    /// (undeployed production schema, wiped environment): saved sync state believes everything
    /// is synced, so only an explicit re-enqueue can backfill. Local-wins conflicts make it
    /// safe to run against a server that has some of the records. Per-calendar: switch
    /// calendars and run again to backfill the others.
    public func pushEverythingToCloud() {
        registrySync?.pushEverything()
        cloud?.pushEverything()
    }

    /// Nudge a cloud fetch/push (foreground, periodic, or the Connectivity menu's "Sync Now").
    public func syncNow() {
        retryCalendarStorage()
        guard syncMonitor.storageIssue == nil else { return }
        flushPendingEdits()
        guard syncMonitor.storageIssue == nil else { return }
        refreshProviderCalendars()
        cloud?.syncNow()
        registrySync?.syncNow()
    }

    /// "Sync Now" from the Connectivity menu: refresh BOTH external sources — re-import Apple Calendar and
    /// fetch/push iCloud — and reflect progress in the monitor. No-op cloud in the local-only dev build.
    public func refreshConnectivity() {
        retryCalendarStorage()
        guard syncMonitor.storageIssue == nil else { return }
        importAppleCalendar()
        importICSFeeds(urls: icsFeedURLs?() ?? [])
        cloud?.retryPending()
        registrySync?.retryPending()
        syncNow()
    }

    /// Current iCloud connectivity, for the settings UI. Instance-free (the settings window
    /// doesn't share the running engine) — reads the entitlement + CloudKit account status.
    /// CloudKit types stay contained in CloudSync; this just re-exports the module enum.
    public static func iCloudStatus() async -> ICloudStatus {
        guard !isDemoMode else { return .localOnly }
        return await CloudSync.iCloudStatus()
    }

    /// A fixed anchor for a freshly created item: the current view (main) zone, resolved to a concrete
    /// id so it never drifts with the device (a stored anchor must not be "auto").
    var anchorNow: String {
        DeadlineTZ.concrete(mainTz)
    } // internal: +Extensions files stamp anchors

    /// One-time backfill so every timed event and deadline carries an explicit `anchorTz` — the display
    /// pipeline needs it to convert into the current view zone. Legacy items stored their wall-clock in
    /// the main tz, so the anchor IS the (resolved) main tz and the stored hours stay valid untouched.
    /// A deadline that carried a legacy `originTz` is RE-ANCHORED to that origin (its `hour` was the
    /// main-tz equivalent, so we re-express it as the origin wall-clock), preserving both the instant and
    /// the "(AOE 23:59)" label. Idempotent — items that already have an anchor are skipped.
    func migrateAnchors() {
        let main = DeadlineTZ.concrete(mainTz)
        var changed = false
        for i in items.events.indices where items.events[i].anchorTz == nil {
            items.events[i].anchorTz = main; changed = true
        }
        for i in items.deadlines.indices where items.deadlines[i].anchorTz == nil {
            let d = items.deadlines[i]
            if let origin = d.originTz,
               DeadlineTZ.iana(origin) != DeadlineTZ.iana(mainTz) {
                let w = DeadlineTZ.convertWall(d.year, d.month, d.day, d.hour, from: mainTz, to: origin)
                items.deadlines[i].year = w.year; items.deadlines[i].month = w.month
                items.deadlines[i].day = w.day; items.deadlines[i].hour = w.hour
                items.deadlines[i].anchorTz = DeadlineTZ.concrete(origin)
            } else {
                items.deadlines[i].anchorTz = main
            }
            items.deadlines[i].originTz = nil // folded into anchorTz; the legacy field is retired
            changed = true
        }
        if changed {
            persistNow()
        }
    }

    /// ── Persistence ─────────────────────────────────────────────────────────────
    /// Reopen only the original document. A missing file after a read error is not a new calendar.
    public func retryCalendarStorage() {
        switch syncMonitor.storageIssue {
        case .unreadable:
            let reopeningList = !registry.isOpen
            if reopeningList {
                registry.open()
                guard registry.isOpen else { return }
                store = ItemStore(calendarId: registry.activeId)
                syncMonitor.listChangeFailed = false
            }
            restoreItemsFromStore(requiringExistingFile: !reopeningList)
            guard syncMonitor.storageIssue == nil else { return }
            caches.editGen &+= 1
            caches.deadlineGen &+= 1
            caches.noteGen &+= 1
            noteEdits.gen &+= 1
            chrome.contentRevision &+= 1
            undoStack.removeAll()
            redoStack.removeAll()
            pendingUndo = nil
            migrateAnchors()
            restoreExternalCalendars()
            enableCloudSyncIfEntitled()
            refreshProviderCalendars()
            wake()
        case .unsaved:
            persistNow()
        case nil:
            break
        }
    }

    func persistNow() {
        cancelPendingPersistence()
        guard syncMonitor.storageIssue != .unreadable else { return }
        flushTagCacheSync() // the persisted rich.tags cache must reflect the latest note text
        let state = PersistedState(
            events: items.events,
            bands: items.bands,
            deadlines: items.deadlines,
            monthTrackNames: items.trackNames,
            rich: items.richById,
            dailyNotes: items.dailyNotes
        )
        persistLocalChanges(state)
        NotificationScheduler.shared.requestResync() // data changed → re-plan the pending window
    }

    /// A synced attachment blob landed (no note text changed): repaint every preview whose
    /// "waiting for iCloud" card can now show content. Same bump pair setDailyNote uses.
    public func attachmentsDidArrive() {
        caches.noteGen &+= 1
        noteEdits.gen &+= 1
        wake()
    }

    /// Every attachment id (token hash prefix) referenced anywhere in a state's notes —
    /// event notes, per-occurrence notes, and daily/weekly/monthly notes. THE derived-refcount
    /// primitive (design §7): the notes are the reference database; nothing is stored.
    static func attachmentIds(in state: PersistedState) -> Set<String> {
        var ids = Set<String>()
        for rf in (state.rich ?? [:]).values {
            if let n = rf.notes {
                ids.formUnion(AttachmentTokens.ids(in: n))
            }
            for n in (rf.occurrenceNotes ?? [:]).values {
                ids.formUnion(AttachmentTokens.ids(in: n))
            }
        }
        for n in (state.dailyNotes ?? [:]).values {
            ids.formUnion(AttachmentTokens.ids(in: n))
        }
        return ids
    }

    /// Diff the freshly-persisted state against what the sync layer last saw and emit the
    /// changed record ids. Persist intents atomically with data before notifying CloudKit.
    private func persistLocalChanges(_ state: PersistedState) {
        guard !cloudReadOnly, cloud != nil || onLocalChange != nil else {
            saveBaseline(state)
            return
        }
        var (up, del) = Self.recordDelta(from: syncedState, to: state)
        // NoteFile records (attachment blobs, design §6): a hash NEWLY referenced by this
        // calendar's notes uploads its blob; a hash no longer referenced ANYWHERE in this
        // calendar deletes its record from this zone (other calendars own their own copies;
        // the LOCAL blob is untouched — the P3 sweep is the only local-space authority).
        // Token ids are hash PREFIXES; records are named by the full hash — unresolvable ids
        // (blob not here yet, e.g. the token synced before its NoteFile) simply skip: there
        // is nothing to upload, and the record wasn't ours to delete.
        let oldRefs = syncedState.map(Self.attachmentIds(in:)) ?? []
        let newRefs = Self.attachmentIds(in: state)
        up += newRefs.subtracting(oldRefs)
            .compactMap { attachments.resolveHash(forId: $0).map { CloudSync.filePrefix + $0 } }
        del += oldRefs.subtracting(newRefs)
            .compactMap { attachments.resolveHash(forId: $0).map { CloudSync.filePrefix + $0 } }
        for name in up { unsent[name] = UploadIntent(delete: false) }
        for name in del { unsent[name] = UploadIntent(delete: true) }
        let recovering = syncMonitor.storageIssue == .unsaved
        saveBaseline(state)
        // A recovery replays the entire journal once in saveBaseline.
        guard !recovering, syncMonitor.storageIssue == nil else { return }
        let dn = up.filter { $0.hasPrefix(CloudSync.dnotePrefix) }
            + del.filter { $0.hasPrefix(CloudSync.dnotePrefix) }.map { "-" + $0 }
        if !dn.isEmpty {
            cloudLog.notice("dnote[2-delta] \(dn.joined(separator: " "), privacy: .public)")
        }
        if !up.isEmpty || !del.isEmpty {
            onLocalChange?(up, del)
        }
    }

    private func saveBaseline(_ state: PersistedState) {
        var disk = state
        if !unsent.isEmpty { disk.unsent = unsent }
        let recovering = syncMonitor.storageIssue == .unsaved
        // The in-memory delta baseline still advances. Incoming rows must never be echoed as
        // local edits, even if storage runs out while receiving them. Keep unsent intents intact.
        syncedState = state
        guard store.save(disk) else {
            syncMonitor.storageIssue = .unsaved
            return
        }
        syncMonitor.storageIssue = nil
        if recovering { replayUploads() }
    }

    /// CKSyncEngine serializes asynchronously. Replay operations it may not have
    /// recorded yet, including an offline deletion with no body left to scan.
    func replayUploads(_ names: Set<String>? = nil) {
        guard !cloudReadOnly, syncMonitor.storageIssue == nil, let onLocalChange else { return }
        var up = [String](), del = [String]()
        for (name, intent) in unsent where names?.contains(name) ?? true {
            if intent.delete { del.append(name) } else { up.append(name) }
        }
        if !up.isEmpty || !del.isEmpty { onLocalChange(up, del) }
    }

    /// Only accept the revision that actually went on the wire. Acking a save
    /// while another edit is debouncing must not persist it as a remote baseline.
    func acknowledgeUploads(_ sent: [String: UploadIntent]) {
        guard !syncMonitor.pendingCalendarRemovals.contains(activeCalendarId) else { return }
        var changed = false
        var newer = Set<String>()
        for (name, revision) in sent {
            guard let current = unsent[name] else { continue }
            if current == revision {
                unsent[name] = nil
                changed = true
            } else {
                newer.insert(name)
            }
        }
        if changed, let syncedState { saveBaseline(syncedState) }
        if !newer.isEmpty { replayUploads(newer) }
    }

    static func recordDelta(from old: PersistedState?,
                            to new: PersistedState) -> (upserts: [String], deletes: [String]) {
        var upserts: [String] = [], deletes: [String] = []
        func diff<T: Equatable>(_ o: [T], _ n: [T], _ id: (T) -> String) {
            let oldByID = Dictionary(o.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
            let newByID = Dictionary(n.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
            for (k, v) in newByID where oldByID[k] != v {
                upserts.append(k)
            }
            for k in oldByID.keys where newByID[k] == nil {
                deletes.append(k)
            }
        }
        diff(old?.events ?? [], new.events, \.id)
        diff(old?.bands ?? [], new.bands, \.id)
        diff(old?.deadlines ?? [], new.deadlines, \.id)
        if (old?.monthTrackNames ?? []) != (new.monthTrackNames ?? []) {
            upserts.append(trackNamesRecordID)
        }
        // Rich-field changes that DIDN'T move a body (a note/tag/promote/color edit) still need to sync:
        //   • a normal item id → re-save its body record (rich rides on it)
        //   • an imported SERIES key → its own standalone "Overlay" record (no body of ours to ride on)
        //   • an imported PER-OCCURRENCE key → the `hidden` dedup flag alone is local churn, but a
        //     USER-authored exclusion (userHidden — the make-local-copy "exdate") must reach other
        //     devices too, as its own Overlay record, or the occurrence resurrects there.
        let oldRich = old?.rich ?? [:], newRich = new.rich ?? [:]
        for k in Set(oldRich.keys).union(newRich.keys) {
            let o = oldRich[k], n = newRich[k]
            if o == n {
                continue
            }
            if isApplePerOccurrenceKey(k) {
                let keepO = o.map(hasUserOverlay) ?? false
                let keepN = n.map(hasUserOverlay) ?? false
                guard keepO || keepN else { continue } // dedup-only churn stays local
                if keepN {
                    upserts.append(k)
                } else {
                    deletes.append(k)
                }
            } else if isAppleSeriesKey(k) {
                // Only user-authored overlays are worth an iCloud record (skip managed-note-only churn).
                let keep = n.map(hasUserOverlay) ?? false
                if keep {
                    upserts.append(k)
                } else {
                    deletes.append(k)
                }
            } else {
                upserts.append(k) // normal item: re-materialize its body with the new rich
            }
        }
        // Daily/scope notes: their own DailyNote records (a cleared note = a server delete).
        let oldNotes = old?.dailyNotes ?? [:], newNotes = new.dailyNotes ?? [:]
        for k in Set(oldNotes.keys).union(newNotes.keys) {
            let o = oldNotes[k], n = newNotes[k]
            if o == n {
                continue
            }
            if (n ?? "").isEmpty {
                deletes.append(CloudSync.dnoteRecordName(forKey: k))
            } else {
                upserts.append(CloudSync.dnoteRecordName(forKey: k))
            }
        }
        let delSet = Set(deletes)
        upserts = Array(Set(upserts).subtracting(delSet))
        deletes = Array(delSet)
        return (upserts, deletes)
    }

    /// ── Cloud-sync seam: inbound + accessors (Phase 1) ────────────────────────────
    /// Snapshot of everything the sync layer needs to materialize records.
    public func syncSnapshot() -> PersistedState {
        PersistedState(
            events: items.events,
            bands: items.bands,
            deadlines: items.deadlines,
            monthTrackNames: items.trackNames,
            rich: items.richById,
            dailyNotes: items.dailyNotes
        )
    }

    /// Capture the current state as the sync baseline (call when the cloud layer attaches,
    /// so the first local edit emits an incremental delta rather than the whole store).
    public func beginSyncTracking() {
        syncedState = syncSnapshot()
    }

    public func loadSyncState() -> Data? {
        store.loadSyncState()
    }

    public func saveSyncState(_ data: Data?) {
        guard syncMonitor.storageIssue == nil else { return }
        store.saveSyncState(data)
    }

    /// ── Bulk import / export (File menu: .ics / .mdc) ──────────────────────────────────
    /// The full local dataset, for writing a .mdc backup. (Same shape the sync layer snapshots.)
    public func exportState() -> PersistedState {
        syncSnapshot()
    }

    /// Append imported items (e.g. from an .ics file) as editable seed items — ONE undoable step.
    public func importItems(events: [TimedEvent] = [], bands: [BandEvent] = [],
                            deadlines: [Deadline] = [], rich: [String: RichFields] = [:]) {
        guard !events.isEmpty || !bands.isEmpty || !deadlines.isEmpty else { return }
        beginTxn()
        items.events.append(contentsOf: events)
        items.bands.append(contentsOf: bands)
        items.deadlines.append(contentsOf: deadlines)
        for (k, v) in rich {
            items.richById[k] = v
        }
        commitTxn()
    }

    /// Replace the ENTIRE local dataset (restoring a .mdc backup) — ONE undoable step, so an accidental
    /// import can be undone. Bumps the caches + persists, exactly like `restore`.
    public func replaceAll(_ s: PersistedState) {
        commitTxn()
        undoStack.append(editState); if undoStack.count > 100 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
        wake(); caches.editGen &+= 1; caches.deadlineGen &+= 1
        items.events = s.events; items.bands = s.bands; items.deadlines = s.deadlines
        items.richById = s.rich ?? [:]
        if let tn = s.monthTrackNames {
            items.trackNames = tn
        }
        items.dailyNotes = s.dailyNotes ?? [:]
        selectedId = nil
        schedulePersist()
    }

    /// Write the whole calendar to a `.mdc` backup (a zip mirroring the web export), including
    /// every attachment THIS calendar's notes reference (other calendars keep their own blobs;
    /// a still-syncing blob exports its token only and heals from the cloud after restore).
    public func exportMDC(to url: URL) throws {
        let state = exportState()
        var entries: [MDCBackup.FileEntry] = []
        var packed: Set<String> = []
        for id in Self.attachmentIds(in: state) {
            guard let hash = attachments.resolveHash(forId: id), !packed.contains(hash),
                  let meta = attachments.meta(forId: hash),
                  let blob = attachments.url(forId: hash),
                  let data = try? Data(contentsOf: blob) else { continue }
            packed.insert(hash)
            entries.append(MDCBackup.FileEntry(hash: hash, name: meta.name, uti: meta.uti,
                                               data: data))
        }
        let files = try MDCBackup.encode(state, exportedAt: Date(), attachments: entries)
        try Zipper.write(files, to: url)
    }

    /// Restore a `.mdc` (or the web's `.zip`) backup — replaces the entire local dataset
    /// (undoable). Attachment payloads land in the CAS hash-verified (a tampered entry is
    /// dropped; its token then shows the waiting card, recoverable from the cloud).
    public func importMDC(from url: URL) throws {
        let files = try Zipper.read(url)
        let state = try MDCBackup.decode(files)
        replaceAll(state)
        var adopted = 0
        for f in MDCBackup.decodeAttachments(files)
            where attachments.adoptData(f.data, declaredHash: f.hash, name: f.name, uti: f.uti) {
            adopted += 1
        }
        if adopted > 0 {
            attachmentsDidArrive() // any waiting card repaints into content
        }
    }

    /// Import an `.ics` file's events as editable items. Returns how many were added.
    @discardableResult
    public func importICS(from url: URL) throws -> Int {
        try importICS(text: String(contentsOf: url, encoding: .utf8), provenance: url.lastPathComponent)
    }

    /// Import `.ics` TEXT (e.g. from the clipboard) as editable items. Returns how many were added.
    @discardableResult
    public func importICS(text: String, provenance: String) throws -> Int {
        let (events, bands, rich) = ICSImport.items(from: text, provenance: provenance)
        importItems(events: events, bands: bands, rich: rich)
        return events.count + bands.count
    }

    /// Apply records fetched from the cloud. Upserts replace/insert by id; deletes remove.
    /// Deliberately bypasses undo history and the local-delta emit — this IS the synced
    /// state, so it must not echo back out or land on the undo stack.
    public func applyRemote(events: [TimedEvent] = [], bands: [BandEvent] = [],
                            deadlines: [Deadline] = [], trackNames newNames: [[String]]? = nil,
                            deletedIDs: [String] = [], rich: [String: RichFields] = [:],
                            dailyNotes: [String: String] = [:]) {
        guard syncMonitor.storageIssue != .unreadable else { return }
        flushPendingEdits()
        let dirty = Set(unsent.keys)
        let events = events.filter { !dirty.contains($0.id) }
        let bands = bands.filter { !dirty.contains($0.id) }
        let deadlines = deadlines.filter { !dirty.contains($0.id) }
        let rich = rich.filter { !dirty.contains($0.key) }
        let dailyNotes = dailyNotes.filter { !dirty.contains(CloudSync.dnoteRecordName(forKey: $0.key)) }
        let deleted = Set(deletedIDs).subtracting(dirty)
        let noteDeletes = deleted.compactMap(CloudSync.dnoteKey(fromRecordName:))
        let tracks = dirty.contains(Self.trackNamesRecordID) ? nil : newNames
        guard !events.isEmpty || !bands.isEmpty || !deadlines.isEmpty || !rich.isEmpty
                || !dailyNotes.isEmpty || !deleted.isEmpty || tracks != nil else { return }
        wake()
        caches.editGen &+= 1
        caches.deadlineGen &+= 1
        if !dailyNotes.isEmpty || !noteDeletes.isEmpty {
            caches.noteGen &+= 1
            noteEdits.gen &+= 1
        }

        // Rebase whole-state undo snapshots too. Otherwise undoing a local
        // action would delete the other device's most recent additions.
        func merging(_ base: EditState) -> EditState {
            var state = base
            Self.merge(&state.events, events, deleting: deleted)
            Self.merge(&state.bands, bands, deleting: deleted)
            Self.merge(&state.deadlines, deadlines, deleting: deleted)
            if !rich.isEmpty { state.rich.merge(rich) { _, new in new } }
            if !dailyNotes.isEmpty { state.dailyNotes.merge(dailyNotes) { _, new in new } }
            for name in deleted { state.rich[name] = nil }
            for key in noteDeletes { state.dailyNotes[key] = nil }
            if let tracks, tracks.count == 12, tracks.allSatisfy({ $0.count == 4 }) {
                state.trackNames = tracks
            }
            return state
        }

        chrome.contentRevision &+= 1
        let updated = merging(editState)
        items.events = updated.events
        items.bands = updated.bands
        items.deadlines = updated.deadlines
        items.richById = updated.rich
        items.trackNames = updated.trackNames
        items.dailyNotes = updated.dailyNotes
        undoStack = undoStack.map(merging)
        redoStack = redoStack.map(merging)
        pendingUndo = pendingUndo.map(merging)
        if let selectedId, deleted.contains(sourceId(of: selectedId)) { select(nil) }
        saveBaseline(syncSnapshot())
        NotificationScheduler.shared.requestResync()
        if !deleted.isEmpty { onExternalDataChange?() }
    }

    /// Linear per batch even on first download. Preserve stable display order,
    /// last modification per ID and the original delete-wins rule.
    private static func merge<T: Identifiable>(_ rows: inout [T], _ updates: [T],
                                               deleting deleted: Set<String>) where T.ID == String {
        if !updates.isEmpty {
            var indices = Dictionary(rows.indices.map { (rows[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
            for row in updates {
                if let i = indices[row.id] {
                    rows[i] = row
                } else {
                    indices[row.id] = rows.count
                    rows.append(row)
                }
            }
        }
        if !deleted.isEmpty { rows.removeAll { deleted.contains($0.id) } }
    }
}
