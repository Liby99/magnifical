import AppKit
import CalendarEngine

/// AppKit's compose service accepts a string followed by a local file URL.
/// Mail owns the editable draft and the user's decision to send it.
@MainActor
final class InvitationMailService: NSObject, NSSharingServiceDelegate {
    enum Failure: LocalizedError {
        case unavailable, timedOut

        var errorDescription: String? {
            switch self {
            case .unavailable:
                "Apple Mail can’t open this draft with its attachment. Check Mail or use Review to export invite.ics."
            case .timedOut:
                "Mail hasn’t confirmed opening the draft. Check Mail before trying again."
            }
        }
    }

    private var completion: CheckedContinuation<Void, Error>?

    static func compose(_ draft: InvitationMailDraft) async throws {
        guard let service = NSSharingService(named: .composeEmail) else { throw Failure.unavailable }
        try await InvitationMailService().open(draft, using: service)
    }

    /// A service can read the URL asynchronously. Keep each file and the weak
    /// delegate alive through the callback, even for two meetings with the same title.
    func open(_ draft: InvitationMailDraft, using service: NSSharingService) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let attachment = folder.appendingPathComponent(InvitationMailDraft.filename)
        try draft.attachment.write(to: attachment, options: .atomic)
        let items: [Any] = [draft.body, attachment]
        service.subject = draft.subject
        service.recipients = draft.recipients
        guard service.canPerform(withItems: items) else { throw Failure.unavailable }

        service.delegate = self
        let timeout = Task {
            try await Task.sleep(for: .seconds(90))
            finish(.failure(Failure.timedOut))
        }
        defer {
            timeout.cancel()
            service.delegate = nil
        }
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            service.perform(withItems: items)
        }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        finish(.success(()))
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<Void, Error>) {
        let pending = completion
        completion = nil
        pending?.resume(with: result)
    }
}
