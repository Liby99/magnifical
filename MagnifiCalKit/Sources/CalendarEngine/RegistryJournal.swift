import Foundation

/// The list of calendars has its own CloudKit zone. Changes made while signed
/// out or before startup completes need to survive independently of that engine.
struct RegistryJournal {
    let file: URL
    private(set) var outstanding: [String: UploadIntent]
    private(set) var writeFailed = false
    private var sending: [String: UploadIntent] = [:]

    init(file: URL) {
        self.file = file
        outstanding = (try? JSONDecoder().decode([String: UploadIntent].self,
                                                 from: Data(contentsOf: file))) ?? [:]
    }

    mutating func record(_ id: String, delete: Bool) {
        outstanding[id] = UploadIntent(delete: delete)
        persist()
    }

    mutating func begin(_ id: String) {
        sending[id] = outstanding[id]
    }

    mutating func acknowledge(_ id: String, deleted: Bool) {
        guard let sent = sending[id], sent.delete == deleted else { return }
        sending[id] = nil
        guard outstanding[id] == sent else { return }
        outstanding[id] = nil
        persist()
    }

    private mutating func persist() {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(outstanding).write(to: file, options: .atomic)
            writeFailed = false
        } catch {
            writeFailed = true
        }
    }
}
