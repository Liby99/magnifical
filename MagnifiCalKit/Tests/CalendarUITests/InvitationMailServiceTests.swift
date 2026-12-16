import AppKit
@testable import CalendarEngine
@testable import CalendarUI
import XCTest

/// The real Mail script is compiled, never executed. No user account, Mail
/// window, Automation permission or network connection is needed.
final class InvitationMailServiceTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func sample(name: String = "Studio", organizer: String = "") throws -> InvitationMailDraft {
        let start = Date(timeIntervalSince1970: 1_797_354_000)
        let event = InvitationOccurrence(uid: "testing@example.invalid", title: name, start: start,
                                         end: start.addingTimeInterval(5400), allDay: false, singleOccurrence: false,
                                         zone: "America/New_York")
        return try InvitationMailDraft(event: event, guests: "Alex Chen <alex@example.invalid>, b@example.invalid",
                                       organizer: organizer)
    }

    func testBundledScriptCompilesWithInstalledMailDictionary() throws {
        let url = try XCTUnwrap(InvitationMailService.scriptURL)
        let source = try String(contentsOf: url, encoding: .utf8)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/osacompile")
        compiler.arguments = ["-o", root.appendingPathComponent("test.scpt").path, url.path]
        try compiler.run()
        compiler.waitUntilExit()
        XCTAssertEqual(compiler.terminationStatus, 0)
        let creation = try XCTUnwrap(source.range(of: "make new attachment"))
        let verified = try XCTUnwrap(source.range(of: "(count of attachments of content of newDraft) > initialCount"))
        let visible = try XCTUnwrap(source.range(of: "set visible of newDraft to true"))
        XCTAssertLessThan(creation.lowerBound, verified.lowerBound)
        XCTAssertLessThan(verified.lowerBound, visible.lowerBound)
        XCTAssertFalse(source.contains("send "))
    }

    func testReadsActualPayloadWithAppleScriptWithoutContactingMail() throws {
        let draft = try sample(name: "Test / ../ Café \" & 🕊️")
        let owner = "owner@example.invalid"
        let expected = try draft.usingMailOrganizer(address: owner, name: "Jordan Lee")
        let probe = root.appendingPathComponent("offline.applescript")
        // Exercise the actual plist bridge and POSIX file coercion, replacing
        // the entire Mail block with a read-only local check.
        let url = try XCTUnwrap(InvitationMailService.scriptURL)
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "on composeInvitation(payloadPath)"))
        let end = try XCTUnwrap(source.range(of: "tell application", range: start.upperBound ..< source.endIndex))
        let read = String(source[start.lowerBound ..< end.lowerBound])
        let check = try XCTUnwrap(source.range(of: "on isCalendarFile("))
        let finish = try XCTUnwrap(source.range(of: "end isCalendarFile"))
        let filenameCheck = String(source[check.lowerBound ..< finish.upperBound])
        try """
        use framework "Foundation"
        use scripting additions
        \(filenameCheck)
        \(read)
            if not my isCalendarFile(calendarFile) then return "failed"
            if my isCalendarFile("/tmp/notinvite.ics") then return "failed"
            if (item 1 of guestEmails) is not "alex@example.invalid" then return "failed"
            if (count of guestEmails) is not 2 then return "failed"
            if draftText does not contain "Jordan Lee" then return "failed"
            if draftSubject does not contain "Café" then return "failed"
            if (item 1 of headingNumbers) is not 1 then return "failed"
            if organizerEmail is not "owner@example.invalid" then return "failed"
            set fileBody to read calendarFile as «class utf8»
            if fileBody does not contain "BEGIN:VEVENT" then return "failed"
            return "attached"
        end composeInvitation
        on run argv
            return my composeInvitation(item 1 of argv)
        end run
        """.write(to: probe, atomically: true, encoding: .utf8)
        var file: URL?
        try InvitationMailService.open(draft, in: root) { url in
            guard let url else { return owner + "\nJordan Lee" }
            let payload = try PropertyListDecoder().decode(
                InvitationMailService.Payload.self,
                from: Data(contentsOf: url)
            )
            XCTAssertEqual(payload.subject, expected.subject)
            XCTAssertEqual(payload.body, expected.body)
            XCTAssertEqual(payload.recipients, expected.recipients)
            XCTAssertEqual(payload.sender, owner)
            let attachment = URL(fileURLWithPath: payload.attachment)
            XCTAssertEqual(attachment.lastPathComponent, "invite.ics")
            XCTAssertEqual(try Data(contentsOf: attachment), expected.attachment)
            file = attachment
            return try InvitationMailService.execute(script: probe, payload: url)
        }
        let attachment = try XCTUnwrap(file)
        let folder = attachment.deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["invite.ics"])
        // Keep the file well beyond the callback, then expire it on a future handoff.
        XCTAssertEqual(try Data(contentsOf: attachment), expected.attachment)
        InvitationMailService.removeExpiredFiles(
            in: folder.deletingLastPathComponent(),
            now: Date().addingTimeInterval(90000)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testNoSuccessForAnUnverifiedAttachmentOrDeniedAutomation() throws {
        let draft = try sample(organizer: "owner@example.invalid")
        let responses: [(String, InvitationMailService.Failure)] = [
            ("failed", .attachment), ("denied", .denied), ("timeout", .timedOut),
            ("unconfirmed", .attachment), ("", .attachment),
        ]
        for (reply, reason) in responses {
            var manifest: URL?
            XCTAssertThrowsError(try InvitationMailService.open(draft, in: root) { url in
                manifest = try XCTUnwrap(url) // no account query for a known organizer
                return reply
            }) { XCTAssertEqual($0 as? InvitationMailService.Failure, reason) }
            let path = try XCTUnwrap(manifest)
            XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
            let attachment = path.deletingLastPathComponent().appendingPathComponent("invite.ics")
            XCTAssertEqual(
                FileManager.default.fileExists(atPath: attachment.path),
                reply == "timeout" || reply == "unconfirmed"
            )
        }
        XCTAssertThrowsError(try InvitationMailService.open(sample(), in: root) { url in
            XCTAssertNil(url)
            return "denied"
        }) { XCTAssertEqual($0 as? InvitationMailService.Failure, .denied) }
    }
}
