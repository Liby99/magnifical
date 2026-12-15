import AppKit
@testable import CalendarEngine
@testable import CalendarUI
import XCTest

/// Overrides both service entry points. No Mail window or message is created.
private final class TestMailService: NSSharingService {
    var isAvailable = true
    var checkedItems = [Any]()
    var onPerform: (([Any]) -> Void)?

    override func canPerform(withItems items: [Any]?) -> Bool {
        checkedItems = items ?? []
        return isAvailable
    }

    override func perform(withItems items: [Any]) {
        onPerform?(items)
    }
}

@MainActor
final class InvitationMailServiceTests: XCTestCase {
    private func sample(name: String = "Studio") throws -> InvitationMailDraft {
        let start = Date(timeIntervalSince1970: 1_797_354_000)
        let event = InvitationOccurrence(uid: "testing@example.invalid", title: name, start: start,
                                         end: start.addingTimeInterval(5400), allDay: false, singleOccurrence: false,
                                         zone: "America/New_York")
        return try InvitationMailDraft(copyOf: event, guests: "Alex Chen <alex@example.invalid>, b@example.invalid",
                                       subject: "Meet at \(name)", body: "Bring a notebook.")
    }

    func testBodyThenReadableAttachmentThroughAsynchronousHandoff() async throws {
        let draft = try sample(name: "Test / ../ Café")
        let service = TestMailService(title: "Test", image: NSImage(), alternateImage: nil) {}
        var attachment: URL?
        service.onPerform = { [weak service] items in
            guard let service else { return XCTFail("Service released before handoff") }
            XCTAssertEqual(service.subject, draft.subject)
            XCTAssertEqual(service.recipients, ["alex@example.invalid", "b@example.invalid"])
            XCTAssertEqual(items.count, 2)
            XCTAssertEqual(items.first as? String, draft.body)
            XCTAssertEqual(items.last as? URL, service.checkedItems.last as? URL)
            attachment = items.last as? URL
            DispatchQueue.main.async {
                if let url = items.last as? URL {
                    XCTAssertTrue(url.isFileURL)
                    XCTAssertEqual(url.lastPathComponent, "invite.ics")
                    XCTAssertEqual(try? Data(contentsOf: url), draft.attachment)
                }
                service.delegate?.sharingService?(service, didShareItems: items)
            }
        }
        try await InvitationMailService().open(draft, using: service)
        let file = try XCTUnwrap(attachment)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        XCTAssertNil(service.delegate)
    }

    func testRefusalNeverOpensBodyOnlyAndFailureCleansUp() async throws {
        for available in [false, true] {
            let service = TestMailService(title: "Test", image: NSImage(), alternateImage: nil) {}
            service.isAvailable = available
            var performed = false
            service.onPerform = { [weak service] items in
                guard let service else { return XCTFail("Missing service") }
                performed = true
                service.delegate?.sharingService?(
                    service,
                    didFailToShareItems: items,
                    error: CocoaError(.userCancelled)
                )
            }
            do {
                try await InvitationMailService().open(sample(), using: service)
                XCTFail("Expected a rejected handoff")
            } catch {
                if available {
                    XCTAssertEqual((error as? CocoaError)?.code, .userCancelled)
                } else {
                    XCTAssertTrue(error is InvitationMailService.Failure)
                }
            }
            XCTAssertEqual(performed, available)
            let url = try XCTUnwrap(service.checkedItems.last as? URL)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertNil(service.delegate)
        }
    }
}
