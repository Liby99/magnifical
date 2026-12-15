import CalendarEngine
import Foundation
import UIKit
import WatchCalendarCore
import WatchConnectivity

/// One publisher for the paired Watch. Application context replaces an older
/// snapshot when offline. No historical event queue can replay an old account.
@MainActor
final class WatchCalendarPublisher: NSObject, WCSessionDelegate {
    private weak var engine: CalendarEngine?
    private let session: WCSession
    private var pending: Task<Void, Never>?
    private var requested: (key: Int, at: Date)?
    private var generation = 0
    private var lastScope: String?
    private let senderID: String
    private let revisionKey: String
    private var active = false

    init?(engine: CalendarEngine) {
        guard !CalendarEngine.isDemoMode, UIDevice.current.userInterfaceIdiom == .phone,
              WCSession.isSupported() else { return nil }
        self.engine = engine
        session = .default
        #if DEBUG
            let channel = "dev-"
        #else
            let channel = "prod-"
        #endif
        let key = "cc.watch." + channel + "sender"
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: key)
        if let saved, saved.hasPrefix(channel) {
            senderID = saved
        } else {
            senderID = channel + UUID().uuidString
            defaults.set(senderID, forKey: key)
        }
        revisionKey = key + ".revision"
        super.init()
    }

    func activate() {
        if !active {
            active = true
            session.delegate = self
            session.activate()
        } else {
            schedule()
        }
    }

    private var installed: Bool {
        session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    /// Coalesce changes before reading the display. A completed older task
    /// cannot publish after a calendar, account, filter or focus change.
    func schedule(at dateKey: Int? = nil, attempt: Int = 0) {
        generation &+= 1
        let ticket = generation
        pending?.cancel()
        guard installed, let engine else { return }
        if let dateKey {
            requested = (dateKey, Date())
        }
        let change = engine.watchCalendarChange
        if change.access == .wait {
            return
        }
        pending = Task { [weak self] in
            guard let self else { return }
            do {
                if attempt > 0 {
                    try await Task.sleep(for: .seconds(1 << attempt))
                } else if change.access == .publish {
                    try await Task.sleep(for: .milliseconds(320))
                }
                guard installed, generation == ticket else { return }
                guard change == engine.watchCalendarChange else { return schedule() }
                if change.access == .clear {
                    try reset()
                    return
                }

                // A range request follows the watch's browsing date briefly.
                // The next foreground session otherwise starts at Today.
                if let requested, Date().timeIntervalSince(requested.at) > 300 {
                    self.requested = nil
                }
                guard let input = engine.watchProjection(focusing: requested?.key) else {
                    if attempt < 3 {
                        schedule(attempt: attempt + 1)
                    }
                    return
                }
                let revision = nextRevision()
                let sender = senderID
                let build = Task.detached(priority: .utility) {
                    let snapshot = try input.snapshot(senderID: sender, revision: revision)
                    let context = try WatchCalendarWire.context(for: snapshot)
                    return try PropertyListSerialization.data(fromPropertyList: context, format: .binary, options: 0)
                }
                let bytes = try await withTaskCancellationHandler(operation: {
                    try await build.value
                }, onCancel: { build.cancel() })
                try Task.checkCancellation()
                guard generation == ticket, installed else { return }
                guard input.change == engine.watchCalendarChange else { return schedule() }
                guard let context = try PropertyListSerialization.propertyList(from: bytes, format: nil)
                    as? [String: Any] else { return }
                try session.updateApplicationContext(context)
                lastScope = engine.activeCalendarId
            } catch is CancellationError {
                return
            } catch {
                guard generation == ticket, installed else { return }
                if lastScope != engine.activeCalendarId || change.access == .clear {
                    try? reset()
                }
                if attempt < 3 {
                    schedule(attempt: attempt + 1)
                }
            }
        }
    }

    private func nextRevision() -> UInt64 {
        let defaults = UserDefaults.standard
        let previous = (defaults.object(forKey: revisionKey) as? NSNumber)?.uint64Value ?? 0
        let sent = session.applicationContext
        let delivered = sent[WatchCalendarWire.senderKey] as? String == senderID
            ? (sent[WatchCalendarWire.revisionKey] as? NSNumber)?.uint64Value ?? 0 : 0
        let revision = max(previous, delivered) + 1
        defaults.set(NSNumber(value: revision), forKey: revisionKey)
        return revision
    }

    private func reset() throws {
        try session.updateApplicationContext(WatchCalendarWire.reset(senderID: senderID, revision: nextRevision()))
        lastScope = nil
        requested = nil
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor [weak self] in self?.schedule() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.schedule() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.pending?.cancel() }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.pending?.cancel()
            self?.requested = nil
            self?.lastScope = nil
            self?.session.activate()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let key = message[WatchCalendarWire.requestKey] as? Int,
              (19_000_101 ... 22_001_231).contains(key), Calendar(identifier: .gregorian).watchDate(key) != nil
        else { return }
        Task { @MainActor [weak self] in self?.schedule(at: key) }
    }
}
