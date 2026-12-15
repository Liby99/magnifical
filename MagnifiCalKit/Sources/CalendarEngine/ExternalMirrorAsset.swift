import CloudKit
import CryptoKit
import Foundation

/// Private CloudKit schema. A single record replaces the entire source at once,
/// including deletions. CKAsset keeps large calendars out of scalar record fields.
enum ExternalMirrorAsset {
    static let type = "ExternalCalendar"
    static let schema = 1

    static func encode(_ value: ExternalMirrorRecord, into record: CKRecord, folder: URL) throws {
        guard record.recordType == type, record.recordID.recordName == value.name, value.isValid else {
            throw CocoaError(.fileWriteUnknown)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // File is immutable while CKSyncEngine holds this revision. A fresher
        // fetch uses a different name and cannot mutate an in-flight upload.
        let file = folder.appendingPathComponent(value.revision.uuidString + ".json")
        let bytes = try JSONEncoder().encode(value)
        try bytes.write(to: file, options: .atomic)
        record["schema"] = schema as NSNumber
        record["revision"] = value.revision.uuidString as NSString
        record["digest"] = Data(SHA256.hash(data: bytes)) as NSData
        record["payload"] = CKAsset(fileURL: file)
    }

    static func decode(_ record: CKRecord) -> ExternalMirrorRecord? {
        guard record.recordType == type, (record["schema"] as? NSNumber)?.intValue == schema,
              let file = (record["payload"] as? CKAsset)?.fileURL,
              let digest = record["digest"] as? Data,
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe),
              Data(SHA256.hash(data: bytes)) == digest,
              let value = try? JSONDecoder().decode(ExternalMirrorRecord.self, from: bytes),
              value.revision.uuidString == record["revision"] as? String,
              value.name == record.recordID.recordName, value.isValid else { return nil }
        return value
    }
}

extension ExternalMirrorStore {
    /// A successful CKSyncEngine page can still contain an unusable asset.
    /// Keep the last verified rows and retry this record independently of the page cursor.
    @discardableResult
    mutating func receiveAsset(_ record: CKRecord) -> Bool {
        guard let value = ExternalMirrorAsset.decode(record) else {
            requireDownload(record.recordID.recordName)
            return false
        }
        return receive(value)
    }
}

/// Fetch only the missing sources. A full refresh, removal or account switch
/// during the await invalidates the corresponding ticket.
@MainActor
enum ExternalMirrorRecovery {
    static func fetch(_ tickets: [String: UUID], in zone: CKRecordZone.ID,
                      current: (String, UUID) -> Bool,
                      load: (CKRecord.ID) async throws -> CKRecord,
                      receive: (CKRecord) -> Void) async {
        for (name, ticket) in tickets.sorted(by: { $0.key < $1.key }) {
            guard !Task.isCancelled else { return }
            guard ExternalMirrorRecord.validName(name), current(name, ticket) else { continue }
            let id = CKRecord.ID(recordName: name, zoneID: zone)
            guard let record = try? await load(id), !Task.isCancelled, record.recordID == id,
                  current(name, ticket) else { continue }
            receive(record)
        }
    }
}
