import CryptoKit
import Foundation

/// A local safety copy, never an entry in the synced registry. The recovery key
/// depends on the journal revisions so redelivery of the same delete is harmless.
public struct CalendarRecovery: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let savedAt: Date

    private struct Header: Decodable {
        let calendar: CalendarMeta
    }

    struct Contents: Codable {
        let calendar: CalendarMeta
        let state: PersistedState
        let copies: [ExternalMirrorRecord]
    }

    static var folder: URL {
        calendarKitBaseDir().appendingPathComponent("calendar-recovery", isDirectory: true)
    }

    private var file: URL {
        Self.folder.appendingPathComponent(id + ".json")
    }

    private static func key(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Read the names only. A malformed copy must not be mistaken for an empty list.
    public static func available() throws -> [Self] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder,
                                                                includingPropertiesForKeys: [
                                                                    .contentModificationDateKey,
                                                                ])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return try files.filter { $0.pathExtension == "json" }.map { url in
            let id = url.deletingPathExtension().lastPathComponent
            guard ExternalMirrorRecord.validKey(id) else { throw CocoaError(.fileReadCorruptFile) }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let header = try JSONDecoder().decode(Header.self, from: data)
            let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return Self(id: id, name: header.calendar.name, savedAt: date ?? .distantPast)
        }.sorted { $0.savedAt > $1.savedAt }
    }

    func read() throws -> Contents {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard Self.key(data) == id else { throw CocoaError(.fileReadCorruptFile) }
        let copy = try JSONDecoder().decode(Contents.self, from: data)
        guard copy.copies.allSatisfy(\.isValid) else { throw CocoaError(.fileReadCorruptFile) }
        return copy
    }

    /// Use only decoded calendar content. Never save provider credentials, import
    /// preferences, cloud cursors or server record caches in a recovery.
    static func save(_ calendar: CalendarMeta, state: PersistedState, mirrors: ExternalMirrorStore) throws {
        let copy = Contents(calendar: calendar, state: state, copies: mirrors.records.sorted { $0.name < $1.name })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(copy)
        let entry = Self(id: key(bytes), name: calendar.name, savedAt: Date())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: entry.file, options: .atomic)
        _ = try entry.read()
    }

    fileprivate func remove() throws {
        try FileManager.default.removeItem(at: file)
    }
}

extension CalendarEngine {
    /// The old zone may already be gone. Let the deletion converge elsewhere,
    /// but retain pending work on this device before unlinking either store.
    func protectLocalEdits(in calendar: CalendarMeta) throws {
        let id = calendar.id
        let active = activeCalendarId == id
        if active {
            commitTxn()
            flushPendingEdits()
            guard syncMonitor.storageIssue == nil, !externalMirrors.storageIssue else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let file = calendarDir(id).appendingPathComponent("data.json")
        let state: PersistedState
        do {
            state = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // No folder is normal for an unopened calendar discovered on a different device.
            guard !active, !FileManager.default.fileExists(atPath: calendarDir(id).path) else { throw error }
            return
        }
        let mirrors = ExternalMirrorStore(calendarID: id)
        guard !mirrors.storageIssue else { throw CocoaError(.fileReadCorruptFile) }
        guard state.unsent?.isEmpty == false || !mirrors.pending.isEmpty ||
            (active && (!unsent.isEmpty || !externalMirrors.pending.isEmpty)) else { return }
        try CalendarRecovery.save(calendar, state: state, mirrors: mirrors)
        syncMonitor.refreshCalendarRecoveries()
    }

    /// Only an explicit restore creates a new iCloud identity. Re-journal all
    /// live rows, even those previously uploaded. No old tombstone can follow.
    @discardableResult
    public func restoreCalendar(_ recovery: CalendarRecovery) throws -> String {
        guard !cloudReadOnly, syncMonitor.storageIssue == nil else { throw CocoaError(.fileWriteNoPermission) }
        let copy = try recovery.read()
        commitTxn()
        flushPendingEdits()
        guard syncMonitor.storageIssue == nil else { throw CocoaError(.fileWriteUnknown) }
        var state = copy.state
        var names = Set(Self.recordDelta(from: nil, to: state).upserts)
        for token in Self.attachmentIds(in: state) {
            if let hash = attachments.resolveHash(forId: token) {
                names.insert(CloudSync.filePrefix + hash)
            }
        }
        state.unsent = Dictionary(uniqueKeysWithValues: names.map { ($0, UploadIntent(delete: false)) })
        let id = "cal-" + UUID().uuidString.lowercased()
        let dir = calendarDir(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        var registered = false
        defer {
            if !registered {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        guard ItemStore(calendarId: id).save(state) else { throw CocoaError(.fileWriteUnknown) }
        var mirrors = ExternalMirrorStore(calendarID: id)
        for snapshot in copy.copies.compactMap(\.snapshot) {
            guard mirrors.publish(snapshot) != nil else { throw CocoaError(.fileWriteUnknown) }
        }
        guard registry.create(name: "\(recovery.name) (recovered)", preparedID: id) != nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        registered = true
        registrySync?.upsertCalendar(id)
        switchCalendar(to: id)
        guard activeCalendarId == id, syncMonitor.storageIssue == nil else { throw CocoaError(.fileReadUnknown) }
        try discardRecovery(recovery)
        return id
    }

    public func discardRecovery(_ recovery: CalendarRecovery) throws {
        try recovery.remove()
        syncMonitor.refreshCalendarRecoveries()
    }
}
