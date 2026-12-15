// Multiple calendars ("documents"). Each calendar is a disjoint MagnifiCal with its own on-disk store
// (calendars/<id>/); exactly one is active at a time, and opening one shows only its content. The list
// of calendars persists to calendars.json; the active id + recently-opened list are per-device
// (UserDefaults). A pre-multi-calendar install (one data.json at the root) is migrated into a "Main"
// calendar on first run, so existing data + iCloud state carry over untouched.

import Foundation

/// One calendar's identity. `id` is stable and names its data directory; `name` is the user-facing label.
public struct CalendarMeta: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var name: String
    public let createdAt: Date
    public var order: Int
    public init(id: String, name: String, createdAt: Date, order: Int) {
        self.id = id; self.name = name; self.createdAt = createdAt; self.order = order
    }
}

struct CalendarRegistry {
    /// The default "Main" calendar's FIXED id (see bootstrap). Main is the anchor calendar:
    /// it maps every device to the same iCloud zone and can never be removed.
    static let mainId = PrefKeys.mainCalendarId

    private let registryURL: URL
    private let defaults: UserDefaults
    private(set) var isOpen = false

    init(defaults: UserDefaults = .standard) {
        registryURL = calendarKitBaseDir().appendingPathComponent("calendars.json")
        self.defaults = defaults
        open()
    }

    /// ── calendars.json ────────────────────────────────────────────────────────────────────────────
    private static func validId(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 255 && id != "Registry"
            && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    private static func validate(_ list: [CalendarMeta]) throws {
        guard !list.isEmpty, list.allSatisfy({ validId($0.id) }),
              Set(list.map { $0.id.lowercased() }).count == list.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    /// Read without bootstrapping. A maintenance task must never assume a missing list is empty.
    static func readExisting(
        at url: URL = calendarKitBaseDir().appendingPathComponent("calendars.json")
    ) throws -> [CalendarMeta] {
        let data = try Data(contentsOf: url)
        let list = try JSONDecoder().decode([CalendarMeta].self, from: data)
        try validate(list)
        return list.sorted { $0.order < $1.order }
    }

    private func load() -> [CalendarMeta] {
        guard isOpen else { return [] }
        return (try? Self.readExisting(at: registryURL)) ?? []
    }

    private func save(_ list: [CalendarMeta]) throws {
        try Self.validate(list)
        try FileManager.default.createDirectory(at: calendarKitBaseDir(), withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: registryURL, options: .atomic)
    }

    /// Bootstrap only when there is no registry. Locked, truncated and incompatible
    /// lists leave the selection, local documents and legacy store untouched.
    mutating func open() {
        guard !isOpen else { return }
        do {
            try bootstrap()
            isOpen = true
        } catch {
            storeLog.error("Unable to open the calendar list.")
        }
    }

    private func bootstrap() throws {
        var list: [CalendarMeta]
        do {
            list = try Self.readExisting(at: registryURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let root = calendarKitBaseDir().appendingPathComponent("calendars")
            do {
                let children = try FileManager.default.contentsOfDirectory(atPath: root.path)
                guard !children.contains(where: { $0 != Self.mainId && !$0.hasPrefix(".") }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // First launch.
            }
            // The default "Main" uses a FIXED id so every device's Main maps to the same iCloud zone and
            // reconciles (a per-device UUID would fork Main into disjoint zones). Calendars the user creates
            // later get UUID ids, minted once and propagated to other devices via the synced registry.
            let main = CalendarMeta(id: Self.mainId, name: "Main", createdAt: Date(), order: 0)
            try migrateLegacyStore(into: main.id)
            migrateLegacyAppleKeys(into: main.id)
            try save([main])
            defaults.set(main.id, forKey: PrefKeys.calActiveId)
            list = [main]
        }
        if list.first(where: { $0.id == rawActiveId }) == nil {
            defaults.set(list.first!.id, forKey: PrefKeys.calActiveId)
        }
        // Heal pre-existing duplicate names (lists written before uniqueness was enforced —
        // e.g. an adopted cloud "Main" beside the bootstrap "Main"): keep the first of each
        // name in display order, suffix the rest. Local-only, idempotent.
        var seen = Set<String>(), healed = list, changed = false
        for i in healed.indices {
            let fixed = uniqueNameAmong(healed[i].name, taken: seen)
            if fixed != healed[i].name {
                healed[i].name = fixed; changed = true
            }
            seen.insert(fixed.lowercased())
        }
        if changed {
            try save(healed)
        }
    }

    /// A pre-multi-calendar install kept its data.json at the CalendarKit root. Move it into Main's dir.
    /// The old iCloud sync state (syncState.bin / records.plist) is NOT carried over — it referenced the
    /// legacy single "Calendar" zone, whereas Main now syncs to its own zone; Main re-pushes its (migrated,
    /// intact) local data to the new zone on first sync. Delete the stale files so they don't linger.
    private func migrateLegacyStore(into id: String) throws {
        let base = calendarKitBaseDir()
        let dst = calendarDir(id)
        let fm = FileManager.default
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let legacyData = base.appendingPathComponent("data.json")
        if fm.fileExists(atPath: legacyData.path) {
            try fm.moveItem(at: legacyData, to: dst.appendingPathComponent("data.json"))
        }
        for stale in ["syncState.bin", "records.plist"] {
            try? fm.removeItem(at: base.appendingPathComponent(stale))
        }
    }

    /// Carry a pre-multi-calendar install's Apple subscription (global keys) into Main's per-calendar keys.
    private func migrateLegacyAppleKeys(into id: String) {
        if defaults.object(forKey: PrefKeys.legacyAppleEnabled) != nil {
            defaults.set(defaults.bool(forKey: PrefKeys.legacyAppleEnabled), forKey: PrefKeys.appleEnabled(id))
        }
        if let ids = defaults.stringArray(forKey: PrefKeys.legacyAppleCalendars) {
            defaults.set(ids, forKey: PrefKeys.appleCalendars(id))
        }
    }

    private func newId() -> String {
        "cal-" + UUID().uuidString.prefix(8).lowercased()
    }

    /// ── Queries ─────────────────────────────────────────────────────────────────────────────────────
    var all: [CalendarMeta] {
        load()
    }

    func meta(_ id: String) -> CalendarMeta? {
        load().first { $0.id == id }
    }

    private var rawActiveId: String? {
        defaults.string(forKey: PrefKeys.calActiveId)
    }

    /// The active calendar id (always valid after bootstrap).
    var activeId: String {
        if let id = rawActiveId, Self.validId(id) { return id }
        return load().first?.id ?? Self.mainId
    }

    func setActive(_ id: String) {
        defaults.set(id, forKey: PrefKeys.calActiveId); touchRecent(id)
    }

    /// ── Name uniqueness ───────────────────────────────────────────────────────────────────────────
    /// Calendar NAMES are unique (ids are the real identity, but two calendars both called
    /// "Main" — e.g. the bootstrap default beside an adopted cloud primary — are
    /// indistinguishable in every picker). `proposed` comes back untouched when free, else
    /// suffixed with the lowest free counter ("Main 2", "Main 3", …).
    private func uniqueName(_ proposed: String, in list: [CalendarMeta], excluding id: String) -> String {
        uniqueNameAmong(proposed, taken: Set(list.filter { $0.id != id }.map { $0.name.lowercased() }))
    }

    private func uniqueNameAmong(_ proposed: String, taken: Set<String>) -> String {
        let base = proposed.trimmingCharacters(in: .whitespaces)
        if !taken.contains(base.lowercased()) {
            return base
        }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) {
            n += 1
        }
        return "\(base) \(n)"
    }

    /// ── Mutations ─────────────────────────────────────────────────────────────────────────────────
    func create(name: String, preparedID: String? = nil) -> CalendarMeta? {
        var list = load()
        guard let last = list.map(\.order).max(), last < Int.max else { return nil }
        let m = CalendarMeta(id: preparedID ?? newId(), name: uniqueName(name, in: list, excluding: ""),
                             createdAt: Date(), order: last + 1)
        list.append(m)
        guard (try? save(list)) != nil else { return nil }
        return m
    }

    func rename(_ id: String, to name: String) -> Bool {
        var list = load()
        guard let i = list.firstIndex(where: { $0.id == id }) else { return false }
        list[i].name = uniqueName(name, in: list, excluding: id)
        return (try? save(list)) != nil
    }

    /// Apply an incoming batch as one list write. Name collisions are resolved locally.
    func upsertRemote(_ entries: [CalendarMeta]) -> Bool {
        var list = load()
        guard !list.isEmpty else { return false }
        for meta in entries {
            var m = meta
            m.name = uniqueName(meta.name, in: list, excluding: meta.id)
            if let i = list.firstIndex(where: { $0.id == m.id }) {
                list[i] = m
            } else {
                list.append(m)
            }
        }
        return entries.isEmpty || (try? save(list)) != nil
    }

    /// Only unlink data after the selection has moved and the list write succeeded.
    @discardableResult
    func remove(_ id: String, discardUnusedMain: Bool = false) -> Bool {
        let list = load()
        guard id != activeId, id != Self.mainId || discardUnusedMain,
              list.contains(where: { $0.id == id }), list.count > 1,
              (try? save(list.filter { $0.id != id })) != nil else { return false }
        try? FileManager.default.removeItem(at: calendarDir(id))
        setRecents(recentIds.filter { $0 != id })
        return true
    }

    /// ── Recently opened (per device) ────────────────────────────────────────────────────────────────
    private var recentIds: [String] {
        defaults.stringArray(forKey: PrefKeys.calRecents) ?? []
    }

    private func setRecents(_ ids: [String]) {
        defaults.set(ids, forKey: PrefKeys.calRecents)
    }

    func touchRecent(_ id: String) {
        setRecents(Array(([id] + recentIds.filter { $0 != id }).prefix(12)))
    }

    /// Recently-opened calendars OTHER than `active`, most-recent-first, existing only.
    func recents(excluding active: String, limit: Int = 10) -> [CalendarMeta] {
        let byId = Dictionary(load().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return recentIds.filter { $0 != active }.compactMap { byId[$0] }.prefix(limit).map { $0 }
    }
}
