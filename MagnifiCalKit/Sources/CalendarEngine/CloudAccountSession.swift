import CloudKit
import Foundation

/// One confirmed Apple account per on-disk store. If iCloud changes, retain the
/// old store and its unsent operations locally, and never submit them to the
/// newly signed-in account. The same owner can resume even after a cold start.
struct CloudAccountBinding {
    let file: URL

    func confirm(_ name: String) -> CalendarAccount {
        do {
            let fm = FileManager.default
            let exists = fm.fileExists(atPath: file.path)
            let owner = exists ? try String(contentsOf: file, encoding: .utf8) : nil
            let account = CalendarAccount.resolve(userRecordName: name, owner: owner)
            if !exists, case let .connected(key) = account {
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(key.utf8).write(to: file, options: .withoutOverwriting)
            }
            return account
        } catch {
            return .unavailable
        }
    }
}

@MainActor
final class CloudAccountSession {
    private var monitor: Task<Void, Never>?
    private var resolving: Task<CalendarAccount, Never>?
    private var generation = 0

    deinit {
        monitor?.cancel()
        resolving?.cancel()
    }

    func invalidate() {
        generation &+= 1
        resolving?.cancel()
        resolving = nil
    }

    /// Share one identity probe between the calendar and registry engines. A
    /// late completion after a notification must never re-enable either one.
    func confirm(for engine: CalendarEngine, container: CKContainer) async -> Bool {
        if monitor == nil {
            let changes = NotificationCenter.default.notifications(named: .CKAccountChanged)
            monitor = Task { [weak engine] in
                for await _ in changes {
                    guard let engine, !Task.isCancelled else { return }
                    engine.accountDidChange()
                }
            }
        }
        if case .connected = engine.syncMonitor.account {
            return true
        }
        let epoch = generation
        if resolving == nil {
            engine.syncMonitor.account = .resolving
            resolving = Task {
                do {
                    let status = try await container.accountStatus()
                    if status == .noAccount {
                        return .signedOut
                    }
                    guard status == .available, !Task.isCancelled else { return .unavailable }
                    let user = try await container.userRecordID()
                    guard !Task.isCancelled else { return .unavailable }
                    let file = calendarKitBaseDir().appendingPathComponent("cloud-account")
                    return CloudAccountBinding(file: file).confirm(user.recordName)
                } catch {
                    return .unavailable
                }
            }
        }
        guard let result = await resolving?.value, generation == epoch else { return false }
        resolving = nil
        let previous = engine.syncMonitor.account
        engine.syncMonitor.account = result
        if case .connected = result {
            if previous != result {
                engine.didResolveCloudAccount()
            }
            return true
        }
        engine.syncMonitor.isSyncing = false
        return false
    }
}

extension CalendarEngine {
    func accountDidChange() {
        guard !Self.isDemoMode, CloudSync.isEntitled else { return }
        cloudSession.invalidate()
        syncMonitor.account = .resolving
        refreshProviderCalendars()
        syncMonitor.isSyncing = false
        flushPendingEdits()
        stopCloudSync()
        registrySync?.stop()
        registrySync = nil
        enableCloudSyncIfEntitled()
    }

    func didResolveCloudAccount() {
        chrome.contentRevision &+= 1
        refreshProviderCalendars()
    }
}
