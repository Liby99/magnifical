import CloudKit
import Foundation

/// A completion event alone carries no success flag. Accumulate zone and
/// record results. An explicit call must also return without throwing.
struct SyncAttempt {
    private(set) var explicit = false
    private var outcome: Bool?

    mutating func begin(explicit request: Bool) {
        // A willFetch/willSend callback can follow the start of an explicit call.
        if explicit, !request {
            return
        }
        explicit = request
        outcome = nil
    }

    mutating func record(success: Bool) {
        outcome = (outcome ?? true) && success
    }

    mutating func finish(returned: Bool? = nil, allowEmpty: Bool = true) -> Bool? {
        guard !explicit || returned != nil else { return nil }
        defer { self = SyncAttempt() }
        if let returned {
            if !returned {
                return false
            }
            if allowEmpty {
                return outcome ?? true
            }
        }
        return outcome
    }
}

@MainActor
final class CloudSyncProgress {
    private let source: SyncMonitor.Source
    private var fetch = SyncAttempt()
    private var send = SyncAttempt()
    private var busy = false

    init(_ source: SyncMonitor.Source) {
        self.source = source
    }

    func observe(_ event: CKSyncEngine.Event, zone: CKRecordZone.ID, monitor: SyncMonitor) {
        switch event {
        case .willFetchChanges: fetch.begin(explicit: false)
        case let .didFetchRecordZoneChanges(e) where e.zoneID == zone:
            fetch.record(success: e.error == nil)
        case .didFetchChanges:
            if let result = fetch.finish() {
                monitor.finish(source, .download, succeeded: result)
            }
        case .willSendChanges: send.begin(explicit: false)
        case let .sentRecordZoneChanges(e):
            let failed = !e.failedRecordSaves.isEmpty || e.failedRecordDeletes.values
                .contains { $0.code != .unknownItem }
            if failed || !e.savedRecords.isEmpty || !e.deletedRecordIDs.isEmpty || !e.failedRecordDeletes.isEmpty {
                send.record(success: !failed)
            }
        case let .sentDatabaseChanges(e):
            let failed = !e.failedZoneSaves.isEmpty || e.failedZoneDeletes.values.contains {
                $0.code != .zoneNotFound && $0.code != .unknownItem
            }
            if failed || !e.savedZones.isEmpty || !e.deletedZoneIDs.isEmpty || !e.failedZoneDeletes.isEmpty {
                send.record(success: !failed)
            }
        case .didSendChanges:
            if let result = send.finish() {
                monitor.finish(source, .upload, succeeded: result)
            }
        default: break
        }
    }

    /// Avoid interleaving explicit cycles. The registry and the active calendar
    /// can still work concurrently. A lifecycle change detaches the old engine.
    func refresh(_ engine: CKSyncEngine, zone: CKRecordZone.ID, monitor: SyncMonitor, readOnly: Bool,
                 isCurrent: @escaping @MainActor () -> Bool) {
        guard !busy, isCurrent() else { return }
        busy = true
        monitor.setRunning(source, true)
        Task {
            defer {
                busy = false
                if isCurrent() {
                    monitor.setRunning(source, false)
                }
            }
            guard isCurrent() else { return }
            fetch.begin(explicit: true)
            var fetched = true
            do { try await engine.fetchChanges(.init(scope: .zoneIDs([zone]))) }
            catch {
                fetched = false
                cloudLog.error("iCloud fetch failed with code \((error as NSError).code)")
            }
            guard isCurrent() else { return }
            if let result = fetch.finish(returned: fetched) {
                monitor.finish(source, .download, succeeded: result)
            }
            guard !readOnly else { return }
            send.begin(explicit: true)
            var sent = true
            do { try await engine.sendChanges() }
            catch {
                sent = false
                cloudLog.error("iCloud send failed with code \((error as NSError).code)")
            }
            guard isCurrent() else { return }
            let pending = source == .registry ? monitor.registryPending : monitor.pendingUploadCount + monitor
                .externalPending
            if let result = send.finish(returned: sent, allowEmpty: pending == 0) {
                monitor.finish(source, .upload, succeeded: result)
            }
        }
    }
}
