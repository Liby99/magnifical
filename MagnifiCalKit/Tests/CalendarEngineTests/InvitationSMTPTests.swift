@testable import CalendarEngine
import Foundation
import XCTest

private actor FixtureMailChannel: MailChannel {
    var responses: [Data]
    var writes: [String] = []
    init(_ lines: [String]) {
        let data = Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
        responses = stride(from: 0, to: data.count, by: 7).map { data.subdata(in: $0 ..< min($0 + 7, data.count)) }
    }

    func read() throws -> Data {
        guard !responses.isEmpty else { throw InvitationError.connection }
        return responses.removeFirst()
    }

    func write(_ data: Data) {
        writes.append(String(decoding: data, as: UTF8.self))
    }
}

final class InvitationSMTPTests: XCTestCase {
    private func submit(_ channel: FixtureMailChannel) async throws {
        var account = InvitationMailAccount()
        account.address = "me@example.invalid"
        account.host = "mail.example.invalid"
        account.username = "organizer"
        account.password = "fixture-only"
        let event = InvitationOccurrence(uid: "example@calendar.invalid", title: "Ferry",
                                         start: Date(), end: nil, allDay: false, singleOccurrence: false, zone: "UTC")
        let mail = try InvitationMessage(occurrence: event, sender: account.address,
                                         guests: "a@example.invalid, b@example.invalid",
                                         subject: "Meet", body: "When can we meet?")
        var session = InvitationSMTP(channel: channel)
        try await session.submit(mail, account: account)
    }

    private let setup = ["220 welcome", "250-mail.example.invalid", "250-SIZE 1234567", "250 AUTH PLAIN LOGIN",
                         "334 ", "235 authenticated", "250 sender ok", "250 recipient ok"]

    func testFragmentedMultilineReplyAndSingleDeliveryWithTwoRecipients() async throws {
        let channel = FixtureMailChannel(setup + ["250 recipient ok", "354 ready", "250 accepted"])
        try await submit(channel)
        let sent = await channel.writes
        XCTAssertEqual(sent.filter { $0.hasPrefix("RCPT TO:") }.count, 2)
        XCTAssertTrue(sent.contains("AUTH PLAIN\r\n"))
        XCTAssertEqual(sent.filter { $0.hasSuffix("\r\n.\r\n") }.count, 1)
        XCTAssertEqual(sent.last, "QUIT\r\n")
        XCTAssertFalse(sent.contains { $0.contains("fixture-only") })
    }

    func testRefusedGuestStopsBeforeSendingBody() async {
        let channel = FixtureMailChannel(setup + ["550 unavailable"])
        do { try await submit(channel); XCTFail("Expected refusal") }
        catch { XCTAssertEqual(error as? InvitationError, .declined) }
        let sent = await channel.writes
        XCTAssertFalse(sent.contains("DATA\r\n"))
    }

    func testLostConfirmationMustNotBeRetriedSilently() async {
        let channel = FixtureMailChannel(setup + ["250 second", "354 go ahead"])
        do { try await submit(channel); XCTFail("Expected uncertain acknowledgement") }
        catch { XCTAssertEqual(error as? InvitationError, .uncertain) }
        let sent = await channel.writes
        XCTAssertEqual(sent.filter { $0 == "DATA\r\n" }.count, 1)
    }

    func testAuthCapabilityAndRefusalAreRequired() async {
        let blocked = FixtureMailChannel(["220 hi", "250 SIZE 1000"])
        do { try await submit(blocked); XCTFail("Expected authentication failure") }
        catch { XCTAssertEqual(error as? InvitationError, .unsupportedAuth) }
        let sent = await blocked.writes
        XCTAssertEqual(sent.count, 1)
        let bad = FixtureMailChannel(["220 hi", "250 AUTH LOGIN", "334 username", "334 password", "535 denied"])
        do { try await submit(bad); XCTFail("Expected rejected login") }
        catch { XCTAssertEqual(error as? InvitationError, .login) }
        let attempted = await bad.writes
        XCTAssertFalse(attempted.contains { $0.hasPrefix("MAIL FROM") })
    }

    func testSMTPTransparencyAndOneTerminator() {
        let bytes = InvitationSMTP.dataBlock(".first\r\n.\r\n...third")
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), "..first\r\n..\r\n....third\r\n.\r\n")
    }

    private func makeMail(revision: Int, method: InvitationMessage.Method = .request) throws -> InvitationMessage {
        let event = InvitationOccurrence(uid: "example@calendar.invalid", title: "Ferry",
                                         start: Date(), end: nil, allDay: false, singleOccurrence: false, zone: "UTC")
        return try InvitationMessage(occurrence: event, sender: "me@example.invalid", guests: "a@example.invalid",
                                     subject: "Meet", body: "Private message", method: method, sequence: revision)
    }

    @MainActor
    func testReceiptReservesSequenceAndRejectsStaleComposers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = InvitationHistory(file: folder.appendingPathComponent("receipt"))
        let initial = try makeMail(revision: 0)
        let receipt = try await history.deliver(initial, previous: nil) {
            XCTAssertEqual(try history.read()?.accepted, false)
        }
        XCTAssertTrue(receipt.accepted)
        XCTAssertEqual(receipt, try history.read())
        XCTAssertFalse(try String(contentsOf: history.file, encoding: .utf8).contains("Private message"))
        let update = try makeMail(revision: 1, method: .cancel)
        do {
            _ = try await history.deliver(update, previous: nil) { XCTFail("Stale preview sent mail") }
            XCTFail("Expected stale submission")
        } catch { XCTAssertEqual(error as? InvitationError, .changed) }
        do {
            _ = try await history.deliver(initial, previous: receipt) { XCTFail("Should not send twice") }
            XCTFail("Expected duplicated sequence")
        } catch { XCTAssertEqual(error as? InvitationError, .changed) }
        let cancelled = try await history.deliver(update, previous: receipt) {}
        XCTAssertTrue(cancelled.accepted && cancelled.cancelled)
        XCTAssertEqual(cancelled.sequence, 1)
    }

    @MainActor
    func testRejectionRollsBackButMissingAcknowledgementSurvivesRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = InvitationHistory(file: folder.appendingPathComponent("receipt"))
        let first = try makeMail(revision: 0)
        do {
            _ = try await history.deliver(first, previous: nil) { throw InvitationError.declined }
            XCTFail("Expected refusal")
        } catch { XCTAssertEqual(error as? InvitationError, .declined) }
        XCTAssertNil(try history.read())
        let previous = try await history.deliver(first, previous: nil) {}
        let update = try makeMail(revision: 1)
        for expected in [InvitationError.declined, .uncertain] {
            do {
                _ = try await history.deliver(update, previous: previous) { throw expected }
                XCTFail("Expected failed delivery")
            } catch { XCTAssertEqual(error as? InvitationError, expected) }
            let stored = try XCTUnwrap(InvitationHistory(file: history.file).read())
            if expected == .declined {
                XCTAssertEqual(stored, previous)
            } else {
                XCTAssertEqual(stored.sequence, 1)
                XCTAssertFalse(stored.accepted)
            }
        }
    }
}
