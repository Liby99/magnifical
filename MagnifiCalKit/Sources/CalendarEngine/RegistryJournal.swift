import Foundation

/// The list of calendars has its own CloudKit zone. Changes made while signed
/// out or before startup completes need to survive independently of that engine.
struct RegistryJournal {
    let file: URL
    private(set) var outstanding: [String: UploadIntent]
    private(set) var writeFailed = false
    private var sending: [String: UploadIntent] = [:]

    init(file: URL) {
        self.file = file
        outstanding = (try? JSONDecoder().decode([String: UploadIntent].self,
                                                 from: Data(contentsOf: file))) ?? [:]
    }

    mutating func record(_ id: String, delete: Bool) {
        outstanding[id] = UploadIntent(delete: delete)
        persist()
    }

    mutating func begin(_ id: String) {
        sending[id] = outstanding[id]
    }

    mutating func acknowledge(_ id: String, deleted: Bool) {
        guard let sent = sending[id], sent.delete == deleted else { return }
        sending[id] = nil
        guard outstanding[id] == sent else { return }
        outstanding[id] = nil
        persist()
    }

    private mutating func persist() {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(outstanding).write(to: file, options: .atomic)
            writeFailed = false
        } catch {
            writeFailed = true
        }
    }
}

/// Keep fetched list entries until their local write succeeds. The sync engine
/// must not persist a new download cursor while an incoming change is waiting.
struct RegistryInbox {
    private var upserts: [CalendarMeta] = []
    private var deletes: Set<String> = []

    private(set) var waitingForZone = false
    var isEmpty: Bool { upserts.isEmpty && deletes.isEmpty }

    /// The server may acknowledge a save to an old zone while this device
    /// is still trying to protect the pending changes in a recovery file.
    @MainActor func updateRemovalHolds(_ monitor: SyncMonitor) {
        monitor.pendingCalendarRemovals = deletes.subtracting([CalendarRegistry.mainId])
    }

    /// Do not adopt a calendar from a partial page. The successful end of the
    /// registry zone fetch is the first point where primary order is known.
    mutating func receivePage(upserts: [CalendarMeta], deletes: [String]) {
        receive(upserts: upserts, deletes: deletes)
        waitingForZone = !isEmpty
    }

    @MainActor mutating func finishZone(success: Bool, engine: CalendarEngine) {
        guard success else { return }
        waitingForZone = false
        apply(to: engine)
    }

    mutating func discard(_ id: String) {
        upserts.removeAll { $0.id == id }
        deletes.remove(id)
    }

    mutating func receive(upserts incoming: [CalendarMeta], deletes removals: [String]) {
        for row in incoming {
            discard(row.id)
            upserts.append(row)
        }
        for id in removals {
            discard(id)
            deletes.insert(id)
        }
    }

    @MainActor mutating func apply(to engine: CalendarEngine) {
        updateRemovalHolds(engine.syncMonitor)
        guard !waitingForZone else { return }
        if !isEmpty, engine.applyRemoteCalendars(upserts: upserts, deletes: deletes.sorted()) {
            self = RegistryInbox()
            updateRemovalHolds(engine.syncMonitor)
        }
        engine.syncMonitor.listDownloadBlocked = !isEmpty
    }
}
