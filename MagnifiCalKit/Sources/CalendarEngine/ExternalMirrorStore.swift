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
    private(set) var storageIssue = false

    init(folder: URL) {
        self.folder = folder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let value = try? JSONDecoder().decode(Entry.self, from: data),
                  value.record.name == file.deletingPathExtension().lastPathComponent, value.record.isValid else {
                storageIssue = true
                continue
            }
            entries[value.record.name] = value
        }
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
        let entry = Entry(record: value, pending: pending)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entry)
            try data.write(to: folder.appendingPathComponent(value.name + ".json"), options: .atomic)
            entries[value.name] = entry
            return true
        } catch {
            storageIssue = true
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
        guard incoming.isValid else { return false }
        if let local = entries[incoming.name] {
            if local.record.revision == incoming.revision {
                if local.pending {
                    write(local.record, pending: false)
                }
                return false
            }
            let preferIncoming = incoming.supersedes(local.record)
            if local.record.generation == incoming.generation,
               let remote = incoming.snapshot, let here = local.record.snapshot {
                guard remote.accountID == here.accountID, remote.provider == here.provider else {
                    storageIssue = true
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
                    if !local.pending {
                        write(local.record, pending: true)
                    }
                    return false
                }
                let merged = ExternalMirrorRecord(calendarID: incoming.calendarID, generation: incoming.generation,
                                                  revision: UUID(), changedAt: combined.receivedAt, snapshot: combined)
                return write(merged, pending: true)
            }
            guard preferIncoming else {
                if !local.pending {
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
