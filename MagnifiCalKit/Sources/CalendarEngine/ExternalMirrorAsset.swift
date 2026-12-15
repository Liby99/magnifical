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
