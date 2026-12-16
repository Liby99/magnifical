import CalendarEngine
import Foundation

/// A successful handoff means Mail found an additional attachment in the new
/// draft. A share-service callback cannot establish that, or confirm delivery.
enum InvitationMailService {
    enum Failure: LocalizedError, Equatable {
        case denied, unavailable, attachment, timedOut

        var errorDescription: String? {
            switch self {
            case .denied:
                "Allow MagnifiCal to control Mail in System Settings → Privacy & Security → Automation. You can also choose Review to export invite.ics."
            case .unavailable:
                "Apple Mail couldn’t create the invitation. Check your Mail account or choose Review to export invite.ics."
            case .attachment:
                "Apple Mail couldn’t confirm the invite.ics attachment. Check Mail before retrying or use Review to export the file."
            case .timedOut:
                "Mail hasn’t confirmed opening the draft. Check Mail before trying again."
            }
        }
    }

    static var scriptURL: URL? {
        Bundle.module.url(forResource: "ComposeInvitation", withExtension: "applescript")
    }

    static func compose(_ draft: InvitationMailDraft) async throws {
        guard let scriptURL else { throw Failure.unavailable }
        try await Task.detached(priority: .userInitiated) {
            try open(draft, in: FileManager.default.temporaryDirectory) { payload in
                try execute(script: scriptURL, payload: payload)
            }
        }.value
    }

    /// Only the fixed, bundled script and the random manifest path appear in
    /// process arguments. Execute off the main thread, including the TCC prompt.
    static func execute(script: URL, payload: URL?) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = [script.path] + (payload.map { [$0.path] } ?? [])
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let output = Pipe()
        task.standardOutput = output
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Failure.unavailable }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct Payload: Codable {
        let subject: String
        let sender: String
        let recipients: [String]
        let body: String
        let headings: [Int]
        let attachment: String
    }

    static func open(_ invitation: InvitationMailDraft, in directory: URL, run: (URL?) throws -> String) throws {
        func result(_ payload: URL?) throws -> String {
            switch try run(payload) {
            case "denied": throw Failure.denied
            case "timeout": throw Failure.timedOut
            case "failed": throw payload == nil ? Failure.unavailable : Failure.attachment
            case let value: return value
            }
        }

        var draft = invitation
        if invitation.needsMailIdentity {
            let identity = try result(nil).components(separatedBy: "\n")
            draft = try invitation.usingMailOrganizer(
                address: identity[0],
                name: identity.count == 2 ? identity[1] : ""
            )
        }

        let manager = FileManager.default
        let root = directory.appendingPathComponent("MagnifiCal-Invitations", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        removeExpiredFiles(in: root)
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(
            at: folder,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let payload = folder.appendingPathComponent("draft.plist")
        let attachment = folder.appendingPathComponent(InvitationMailDraft.filename)
        var retainFile = false
        defer {
            try? manager.removeItem(at: payload)
            // Mail can read the attachment after the window appears. Never
            // remove the source file on the successful callback.
            if !retainFile {
                try? manager.removeItem(at: folder)
            }
        }
        try draft.attachment.write(to: attachment, options: .atomic)
        let details = Payload(subject: draft.subject, sender: draft.message?.sender ?? "", recipients: draft.recipients,
                              body: draft.body, headings: draft.headingParagraphs, attachment: attachment.path)
        try PropertyListEncoder().encode(details).write(to: payload, options: .atomic)
        // A timeout can occur after Mail has consumed the request. Treat it
        // as uncertain and keep the file available to any open editor.
        do {
            let response = try result(payload)
            retainFile = response == "attached" || response == "unconfirmed"
            guard response == "attached" else { throw Failure.attachment }
        } catch Failure.timedOut {
            retainFile = true
            throw Failure.timedOut
        }
    }

    /// Limit cleanup to this app's UUID directories. Mail may still need a
    /// recent file even if the owner has quit and reopened MagnifiCal.
    static func removeExpiredFiles(in root: URL, now: Date = Date()) {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
        guard let files = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else {
            return
        }
        for url in files where UUID(uuidString: url.lastPathComponent) != nil {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink == false, let created = values.creationDate,
                  now.timeIntervalSince(created) > 86400 else { continue }
            try? manager.removeItem(at: url)
        }
    }
}
