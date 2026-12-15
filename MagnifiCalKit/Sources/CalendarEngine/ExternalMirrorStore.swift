import Foundation

/// A calendar-sized unit of publication. Only a complete, validated fetch can
/// replace a previous copy. A removal is itself a versioned record, so even a
/// disconnected phone can learn that a copy should disappear after reconnect.
struct ExternalMirrorRecord: Codable, Equatable, Sendable {
    static let prefix = "display-"
    let calendarID: String
    let generation: UInt64
    let revision: UUID
    let changedAt: Date
    let snapshot: ExternalCalendarSnapshot?
    var name: String {
        Self.prefix + calendarID
    }

    static func validKey(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
    }

    static func validName(_ name: String) -> Bool {
        name.hasPrefix(prefix) && validKey(String(name.dropFirst(prefix.count)))
    }

    var isValid: Bool {
        guard Self.validKey(calendarID), changedAt.timeIntervalSince1970.isFinite else { return false }
        guard let snapshot else { return generation > 0 }
        guard snapshot.id == calendarID, Self.validKey(snapshot.accountID), snapshot.validCoverage,
              snapshot.receivedAt == changedAt else { return false }
        var seen = Set<String>()
        return snapshot.events.allSatisfy { event in
            Self.validKey(event.id) && event.start < event.end && seen.insert(event.id).inserted
                && event.start.timeIntervalSince1970.isFinite && event.end.timeIntervalSince1970.isFinite
        }
    }

    /// Advancing the generation on remove and explicit re-subscription makes
    /// those operations win over ordinary refreshes independent of clock skew.
    func supersedes(_ other: Self) -> Bool {
        if generation != other.generation {
            return generation > other.generation
        }
        if (snapshot == nil) != (other.snapshot == nil) {
            return snapshot == nil
        }
        if changedAt != other.changedAt {
            return changedAt > other.changedAt
        }
        return revision.uuidString > other.revision.uuidString
    }
}

/// The display cache is separate from editable items, backups and credentials.
/// An atomic per-calendar file includes its pending revision. A later callback
/// can acknowledge only the exact version it uploaded.
struct ExternalMirrorStore {
    private struct Entry: Codable {
        let record: ExternalMirrorRecord
        let pending: Bool
    }

    private let folder: URL
    private var entries: [String: Entry] = [:]
    private var failedWrites: Set<String> = []
    private var missingMarkers: Set<String> = []
    private var failedDeletions: Set<String> = []
    private(set) var listingFailed = false
    private(set) var downloads: [String: UUID] = [:]

    var storageIssue: Bool {
        listingFailed || !failedWrites.isEmpty || !downloads.isEmpty || !failedDeletions.isEmpty
    }

    /// A durable retry marker can take the place of redelivering an entire CloudKit batch.
    var canSaveCursor: Bool {
        !listingFailed && missingMarkers.isEmpty && failedDeletions.isEmpty
    }

    init(calendarID: String) {
        self.init(folder: calendarDir(calendarID).appendingPathComponent("display-copies", isDirectory: true))
    }

    init(folder: URL) {
        self.folder = folder
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return
        } catch {
            listingFailed = true
            return
        }
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            guard ExternalMirrorRecord.validName(name) else { continue }
            if file.pathExtension == "retry" {
                downloads[name] = UUID()
                continue
            }
            guard file.pathExtension == "json" else { continue }
            guard let data = try? Data(contentsOf: file),
                  let value = try? JSONDecoder().decode(Entry.self, from: data),
                  value.record.name == name, value.record.isValid else {
                // A broken file is itself a durable reminder to request this one record.
                downloads[name] = UUID()
                continue
            }
            entries[name] = value
        }
    }

    /// Record only the opaque source id. Never store a provider URL, credential or invalid payload.
    mutating func requireDownload(_ name: String) {
        guard ExternalMirrorRecord.validName(name) else { return }
        downloads[name] = UUID()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent(name + ".retry"), options: .atomic)
            missingMarkers.remove(name)
        } catch {
            missingMarkers.insert(name)
        }
    }

    private mutating func finishDownload(_ name: String) {
        guard downloads[name] != nil else { return }
        do {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name + ".retry"))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // The corrupt local entry has already been replaced.
        } catch {
            return
        }
        downloads.removeValue(forKey: name)
        missingMarkers.remove(name)
    }

    /// A hard deletion received from the zone is authoritative. An unavailable
    /// asset or an ambiguous network error must never take this path.
    mutating func receiveDeletion(_ name: String) -> Bool {
        guard ExternalMirrorRecord.validName(name) else { return false }
        guard !listingFailed else {
            failedDeletions.insert(name)
            return false
        }
        let entry = entries[name]
        let generation = entry?.record.generation ?? 0
        let corrupt = entry == nil && downloads[name] != nil
            && FileManager.default.fileExists(atPath: folder.appendingPathComponent(name + ".json").path)
        guard entry?.record.snapshot != nil || corrupt, entry?.pending != true, generation < UInt64.max else {
            failedDeletions.remove(name)
            finishDownload(name)
            return false
        }
        let calendarID = String(name.dropFirst(ExternalMirrorRecord.prefix.count))
        let removed = ExternalMirrorRecord(calendarID: calendarID, generation: generation + 1,
                                           revision: UUID(), changedAt: Date(), snapshot: nil)
        guard write(removed, pending: false) else {
            failedDeletions.insert(name)
            return false
        }
        failedDeletions.remove(name)
        finishDownload(name)
        return entry?.record.snapshot != nil
    }

    /// Retry local work before asking for any network traffic. An unavailable
    /// directory can become readable after the device unlocks.
    mutating func retryLocalStorage() -> Bool {
        var changed = false
        if listingFailed {
            var reopened = Self(folder: folder)
            guard !reopened.listingFailed else { return false }
            for name in downloads.keys where reopened.downloads[name] == nil {
                reopened.requireDownload(name)
            }
            reopened.failedDeletions = failedDeletions
            self = reopened
            changed = true
        }
        for name in failedDeletions {
            if receiveDeletion(name) || !failedDeletions.contains(name) {
                changed = true
            }
        }
        return changed
    }

    func wantsDownload(_ name: String, ticket: UUID) -> Bool {
        !failedDeletions.contains(name) && downloads[name] == ticket
    }

    var names: [String] {
        Array(entries.keys)
    }

    var pending: [String] {
        entries.compactMap { $0.value.pending ? $0.key : nil }
    }

    var records: [ExternalMirrorRecord] {
        entries.values.map(\.record)
    }

    func record(_ name: String) -> ExternalMirrorRecord? {
        entries[name]?.record
    }

    @discardableResult
    private mutating func write(_ value: ExternalMirrorRecord, pending: Bool) -> Bool {
        guard !listingFailed else { return false }
        let entry = Entry(record: value, pending: pending)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entry)
            try data.write(to: folder.appendingPathComponent(value.name + ".json"), options: .atomic)
            entries[value.name] = entry
            failedWrites.remove(value.name)
            return true
        } catch {
            failedWrites.insert(value.name)
            return false
        }
    }

    mutating func publish(_ snapshot: ExternalCalendarSnapshot, resume: Bool = false) -> ExternalMirrorRecord? {
        let old = entries[ExternalMirrorRecord.prefix + snapshot.id]?.record
        var generation = old?.generation ?? 0
        if let old {
            if let previous = old.snapshot {
                guard snapshot.receivedAt > old.changedAt, previous.accountID == snapshot.accountID,
                      previous.provider == snapshot.provider else { return nil }
            } else {
                guard resume, generation < UInt64.max else { return nil }
                generation += 1
            }
        }
        let proposal = ExternalMirrorRecord(calendarID: snapshot.id, generation: generation, revision: UUID(),
                                            changedAt: snapshot.receivedAt, snapshot: snapshot)
        guard proposal.isValid else { return nil }
        let combined = snapshot.preservingOtherDates(from: old?.snapshot)
        let record = ExternalMirrorRecord(calendarID: snapshot.id, generation: generation, revision: proposal.revision,
                                          changedAt: snapshot.receivedAt, snapshot: combined)
        guard write(record, pending: true) else { return nil }
        return record
    }

    mutating func remove(_ id: String, at date: Date = Date()) -> ExternalMirrorRecord? {
        guard let old = entries[ExternalMirrorRecord.prefix + id]?.record,
              old.snapshot != nil, old.generation < UInt64.max else { return nil }
        let record = ExternalMirrorRecord(calendarID: id, generation: old.generation + 1,
                                          revision: UUID(), changedAt: date, snapshot: nil)
        return write(record, pending: true) ? record : nil
    }

    /// Process a delivered record even if this device also has a pending save.
    /// Older uploads must not revive removed subscriptions or lose newer data.
    @discardableResult
    mutating func receive(_ incoming: ExternalMirrorRecord) -> Bool {
        guard incoming.isValid else {
            requireDownload(incoming.name)
            return false
        }
        failedDeletions.remove(incoming.name)
        let changed = merge(incoming)
        if failedWrites.contains(incoming.name) || listingFailed {
            requireDownload(incoming.name)
        } else {
            finishDownload(incoming.name)
        }
        return changed
    }

    private mutating func merge(_ incoming: ExternalMirrorRecord) -> Bool {
        if let local = entries[incoming.name] {
            if local.record.revision == incoming.revision {
                if local.pending || failedWrites.contains(incoming.name) {
                    write(local.record, pending: false)
                }
                return false
            }
            let preferIncoming = incoming.supersedes(local.record)
            if local.record.generation == incoming.generation,
               let remote = incoming.snapshot, let here = local.record.snapshot {
                guard remote.accountID == here.accountID, remote.provider == here.provider else {
                    failedWrites.insert(incoming.name)
                    return false
                }
                // A late, wider copy can fill a previously unfetched interval.
                // Reconcile in both directions before comparing record versions.
                let newer = preferIncoming ? remote : here
                let older = preferIncoming ? here : remote
                let combined = newer.preservingOtherDates(from: older)
                let alreadyVisible = combined.sameDisplay(as: here)
                if combined.sameDisplay(as: remote) {
                    // Independent merges may have different transport revisions.
                    let written = write(incoming, pending: false)
                    return written && !alreadyVisible
                }
                if alreadyVisible {
                    if !local.pending || failedWrites.contains(incoming.name) {
                        write(local.record, pending: true)
                    }
                    return false
                }
                let merged = ExternalMirrorRecord(calendarID: incoming.calendarID, generation: incoming.generation,
                                                  revision: UUID(), changedAt: combined.receivedAt, snapshot: combined)
                return write(merged, pending: true)
            }
            guard preferIncoming else {
                if !local.pending || failedWrites.contains(incoming.name) {
                    write(local.record, pending: true)
                }
                return false
            }
        }
        return write(incoming, pending: false)
    }

    mutating func acknowledge(_ name: String, revision: UUID) {
        if let entry = entries[name], entry.pending, entry.record.revision == revision {
            write(entry.record, pending: false)
        }
    }
}
