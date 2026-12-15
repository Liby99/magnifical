import Foundation
import SwiftUI
import WatchConnectivity
import WatchCalendarCore

#if DEBUG
/// Synthetic simulator controls are parsed only when the explicit fixture flag
/// is present. Never consult defaults, the paired phone or a persisted cache.
struct WatchCalendarFixture: Sendable {
    enum Availability: String, Sendable { case recent, saved, partial }
    static let active = WatchCalendarFixture(arguments: ProcessInfo.processInfo.arguments)
    let zoom: Double
    let fixedDate: Date?
    let availability: Availability

    init?(arguments: [String]) {
        guard arguments.contains("-WatchCalendarFixture") else { return nil }
        func value(_ key: String) -> String? {
            guard let i = arguments.firstIndex(of: key), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        zoom = WatchCalendarFocus.bounded(Double(value("-WatchCalendarZoom") ?? "") ?? 3)
        let cal = Calendar(identifier: .gregorian)
        fixedDate = value("-WatchCalendarDate").flatMap(Int.init).flatMap(cal.watchDate).flatMap {
            cal.date(bySettingHour: 10, minute: 18, second: 0, of: $0)
        }
        availability = Availability(rawValue: value("-WatchCalendarState") ?? "") ?? .recent
    }
}
#endif

/// All decoding, indexing and protected file I/O happen outside Crown interaction.
private actor WatchCalendarStore {
    #if DEBUG
    private let channel: WatchCalendarChannel = .development
    #else
    private let channel: WatchCalendarChannel = .distribution
    #endif
    private var cache: WatchCalendarCache?
    private var needsPersistence = false

    func load(context: Data?, now: Date) -> WatchCalendarIndex? {
        let manager = FileManager.default
        guard var directory = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        directory.appendPathComponent(channel.cacheDirectory, isDirectory: true)
        let file = directory.appendingPathComponent("Calendar.plist")
        var changed = needsPersistence
        if cache == nil {
            if let bytes = try? Data(contentsOf: file) {
                cache = try? WatchCalendarCache(restoring: bytes, now: now, channel: channel)
                // A restored expired record must also lose its title data on disk.
                changed = cache?.index == nil
            }
            if cache == nil { cache = WatchCalendarCache(channel: channel) }
        }

        let previous = cache?.index?.snapshot
        changed = cache?.expire(at: now) == true || changed
        if let context {
            do {
                guard let values = try PropertyListSerialization.propertyList(from: context, format: nil)
                        as? [String: Any] else { return nil }
                changed = try cache?.receive(values, now: now) == true || changed
            } catch {
                // An unreadable new scope may be a sign-out. Never display an older
                // calendar under it, or overwrite the last valid cache with garbage.
                return nil
            }
        }
        if changed, let cache {
            do {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                try cache.encoded().write(to: file, options: [.atomic, .completeFileProtection])
                needsPersistence = false
            } catch {
                // Keep a same-scope fallback only. Neither a reset nor a switch
                // may leave the old calendar available for a later cold launch.
                needsPersistence = true
                let next = cache.index?.snapshot
                if next == nil || next?.senderID != previous?.senderID || next?.scopeID != previous?.scopeID {
                    try? manager.removeItem(at: file)
                }
            }
        }
        return cache?.index
    }
}

@MainActor
final class WatchCalendarReceiver: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var index: WatchCalendarIndex?
    @Published private(set) var reachable = false
    private let store = WatchCalendarStore()
    private var latestRead = 0
    private var focus = Date()
    private var lastRequest: (day: Int, at: Date)?
    private var needsRefresh = false
    private var requestTask: Task<Void, Never>?

    func activate(focusedAt date: Date) {
        focus = date
        #if DEBUG
        if let fixture = WatchCalendarFixture.active {
            if index == nil { index = Self.fixture(now: fixture.fixedDate ?? date, state: fixture.availability) }
            reachable = fixture.availability != .saved
            return
        }
        #endif
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        needsRefresh = true
        if session.activationState == .activated {
            reconcile()
        } else {
            load(context: nil)
            session.activate()
        }
    }

    /// An intentional pan can require a new interval. A Crown turn by itself
    /// never generates provider or file work. Coalesce consecutive touch changes.
    func requestIfNeeded(focusedAt date: Date, details: Bool) {
        focus = date
        requestTask?.cancel()
        guard let index else { return }
        let key = index.calendar.watchDateKey(date)
        if let day = index.days[key], !details || day.hasDetails { return }
        requestTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.requestLatest()
        }
    }

    func discardExpired(at now: Date) {
        guard index?.isExpired(at: now) == true else { return }
        index = nil
        load(context: nil)
    }

    private func reconcile() {
        let session = WCSession.default
        guard session.activationState == .activated else { reachable = false; return }
        if !reachable && session.isReachable { needsRefresh = true }
        reachable = session.isReachable
        let values = session.receivedApplicationContext
        let data = values.isEmpty ? nil : try? PropertyListSerialization.data(
            fromPropertyList: values, format: .binary, options: 0)
        load(context: data)
    }

    private func load(context: Data?) {
        latestRead += 1
        let read = latestRead
        Task { [weak self, store] in
            let result = await store.load(context: context, now: Date())
            guard let self, latestRead == read else { return }
            index = result
            if needsRefresh && reachable { requestLatest() }
        }
    }

    private func requestLatest() {
        #if DEBUG
        guard WatchCalendarFixture.active == nil else { return }
        #endif
        guard reachable else { needsRefresh = true; return }
        let calendar = index?.calendar ?? Calendar(identifier: .gregorian)
        let key = calendar.watchDateKey(focus)
        if let last = lastRequest, last.day == key, Date().timeIntervalSince(last.at) < 5 { return }
        lastRequest = (key, Date())
        needsRefresh = false
        WCSession.default.sendMessage([WatchCalendarWire.requestKey: key], replyHandler: nil) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reachable = false
                self?.needsRefresh = true
            }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor [weak self] in self?.reconcile() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.reconcile() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        // Reading the current session avoids a delayed callback from replacing a newer revision.
        Task { @MainActor [weak self] in self?.reconcile() }
    }

    #if DEBUG
    private static func fixture(now: Date, state: WatchCalendarFixture.Availability) -> WatchCalendarIndex {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let anchor = cal.startOfDay(for: now)
        let base = min(19, max(1, cal.component(.hour, from: now)))
        let checked = state == .saved ? now.addingTimeInterval(-74 * 60) : now
        var days: [WatchCalendarDay] = []
        var events: [WatchCalendarEvent] = []
        for offset in -366...366 {
            guard let date = cal.date(byAdding: .day, value: offset, to: anchor) else { continue }
            let detailed = abs(offset) <= 14
            let slot = abs(offset) % 3 + 1
            let occupied = abs(offset) % 5 != 3
            let incomplete = state == .partial && (offset == 0 || (5...16).contains(offset))
            days.append(.init(date: cal.watchDateKey(date), activity: occupied ? slot : 0,
                              hasDetails: detailed, checkedAt: incomplete ? nil : checked))
            guard occupied && detailed else { continue }
            let titles = ["Studio review", "Press check", "Lunch"]
            for i in 0..<(offset == 0 ? 3 : 1) {
                let hour = base + i * 90 / 60 + abs(offset) % 3
                guard let start = cal.date(bySettingHour: hour, minute: i == 1 ? 30 : 0, second: 0, of: date) else { continue }
                events.append(.init(id: "\(offset)-\(i)", title: titles[(slot - 1 + i) % 3],
                                    start: start, end: start.addingTimeInterval(3600), color: (slot - 1 + i) % 3 + 1))
            }
        }
        return WatchCalendarIndex(.init(senderID: "fixture", scopeID: "fixture", revision: 1, generatedAt: checked,
                                        timeZoneID: cal.timeZone.identifier, days: days, events: events))
    }
    #endif
}
