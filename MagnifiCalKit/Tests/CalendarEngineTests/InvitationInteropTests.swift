@testable import CalendarEngine
import XCTest

final class InvitationInteropTests: XCTestCase {
    let organizer = "organizer@example.invalid"
    let guests = "guest+calendar@example.invalid, guest.two@example.invalid"
    let subject = String(repeating: "👩🏽‍💻 設計 · Cafe\u{301} ", count: 12)
    let body = "Line 1, room 2; notes\\path\r\nLine 2\rFinal line\n.\n" + String(repeating: "🍏", count: 45)
    let location = "Terminal 5, café; platform \\4"
    let start = Date(timeIntervalSince1970: 1_794_720_600)
    let stamp = Date(timeIntervalSince1970: 1_780_000_000)

    func event(uid: String = "fixture@example.invalid", offset: TimeInterval = 0) -> InvitationOccurrence {
        InvitationOccurrence(uid: uid, title: "Trip, party; 東京", start: start.addingTimeInterval(offset),
                             end: start.addingTimeInterval(offset + 7200), allDay: false, singleOccurrence: false,
                             zone: "America/New_York")
    }

    func testSubjectPermitsJoinedEmojiButRejectsLineAndControlInjection() throws {
        let mail = try InvitationMessage(occurrence: event(), sender: organizer, guests: guests,
                                         subject: subject, body: body, location: location)
        XCTAssertEqual(mail.subject, subject.trimmingCharacters(in: .whitespaces))
        for bad in ["a\u{7f}b", "a\u{85}b", "a\u{2028}b", "a\u{2029}b"] {
            XCTAssertThrowsError(try InvitationMessage(occurrence: event(), sender: organizer, guests: guests,
                                                       subject: bad, body: body))
        }
    }

    func testInvalidUidCannotAddCalendarPropertiesAndCancellationMustAdvanceRevision() {
        for id in ["", "id\r\nATTENDEE:mailto:other@example.invalid", "bad\u{0}"] {
            XCTAssertThrowsError(try InvitationMessage(occurrence: event(uid: id), sender: organizer, guests: guests,
                                                       subject: "Subject", body: body))
        }
        XCTAssertThrowsError(try InvitationMessage(occurrence: event(), sender: organizer, guests: guests,
                                                   subject: "Cancelled", body: body, method: .cancel))
    }

    func testRejectInvalidOrAmbiguousCalendarBoundaries() {
        let midnight = Date(timeIntervalSince1970: 1_793_491_200)
        let next = midnight.addingTimeInterval(86400)
        func check(_ start: Date, _ end: Date?, allDay: Bool = true, zone: String = "UTC") {
            let occurrence = InvitationOccurrence(uid: "uid@example.invalid", title: "Date",
                                                  start: start, end: end, allDay: allDay,
                                                  singleOccurrence: false, zone: zone)
            XCTAssertThrowsError(try InvitationMessage(occurrence: occurrence, sender: organizer, guests: guests,
                                                       subject: "Time", body: "")) {
                XCTAssertEqual($0 as? InvitationError, .invalidDate)
            }
        }
        check(midnight, nil)
        check(midnight.addingTimeInterval(1), next)
        check(midnight, next.addingTimeInterval(1))
        check(midnight, midnight)
        check(next, midnight, allDay: false)
        check(midnight, next, allDay: false, zone: "Invalid/Zone")
    }

    func testInternationalTextKeepsOneLogicalDescriptionProperty() throws {
        let mail = try InvitationMessage(occurrence: event(), sender: organizer, guests: guests, subject: "Review",
                                         body: "one\u{85}two\u{2028}three\u{2029}four")
        let unfolded = mail.calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(unfolded.contains("DESCRIPTION:one\\ntwo\\nthree\\nfour\r\n"))
        XCTAssertTrue(mail.text.contains("one\r\ntwo\r\nthree\r\nfour"))
    }

    func testReservedAddressCharactersAreEncodedOnlyInCalendarUris() throws {
        let from = "meetings&travel@example.invalid"
        let to = "support+events?check#date@example.invalid"
        let mail = try InvitationMessage(occurrence: event(), sender: from, guests: to,
                                         subject: "Review", body: "Message")
        XCTAssertEqual(mail.sender, from)
        XCTAssertEqual(mail.recipients, [to])
        XCTAssertTrue(mail.email.contains("From: <\(from)>\r\nTo: <\(to)>\r\n"))
        let unfolded = mail.calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(unfolded.contains("ORGANIZER:mailto:meetings%26travel@example.invalid"))
        XCTAssertTrue(unfolded.contains("RSVP=TRUE:mailto:support+events%3Fcheck%23date@example.invalid"))
    }

    func testGuestRemovalAndMeetingCancellationUseDifferentStatusAndRecipients() throws {
        let recipient = "guest.two@example.invalid"
        for removing in [true, false] {
            let mail = try InvitationMessage(occurrence: event(), sender: organizer,
                                             guests: removing ? recipient : guests, subject: "Change",
                                             body: "A message", method: .cancel, sequence: 1,
                                             scope: removing ? .selectedGuests : .entireMeeting)
            XCTAssertEqual(mail.removesGuests, removing)
            XCTAssertTrue(mail.calendar.contains("METHOD:CANCEL\r\n"))
            XCTAssertTrue(mail.email.contains("method=CANCEL;"))
            XCTAssertFalse(mail.calendar.contains("RSVP=TRUE"))
            XCTAssertEqual(mail.calendar.contains("STATUS:CANCELLED"), !removing)
            if removing {
                XCTAssertEqual(mail.recipients, [recipient])
                XCTAssertFalse(mail.calendar.contains("STATUS:"))
                XCTAssertFalse(mail.calendar.contains("guest+calendar"))
                XCTAssertFalse(mail.email.contains("guest+calendar"))
                XCTAssertTrue(mail.text.contains("withdrawn"))
            }
        }
        XCTAssertThrowsError(try InvitationMessage(occurrence: event(), sender: organizer, guests: recipient,
                                                   subject: "Change", body: "", sequence: 1, scope: .selectedGuests))
    }

    @MainActor
    func testAConfirmedRemovalKeepsRemainingGuestsForTheNextUpdateAndCancellation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = InvitationHistory(file: folder.appendingPathComponent("receipt"))
        let initial = try InvitationMessage(occurrence: event(), sender: organizer, guests: guests,
                                            subject: "Invitation", body: "Body")
        let first = try await history.deliver(initial, previous: nil) {}
        let target = "GUEST+calendar@example.invalid"
        let last = "guest.two@example.invalid"
        let wrongSender = try InvitationMessage(occurrence: event(), sender: "other@example.invalid", guests: guests,
                                                subject: "Update", body: "", sequence: 1)
        XCTAssertThrowsError(try wrongSender.validate(previous: first))
        for (addresses, method, scope, expected) in [
            (target, InvitationMessage.Method.cancel, InvitationMessage.CancellationScope.entireMeeting,
             InvitationError.cancelGuests),
            (guests, .cancel, .selectedGuests, .removeGuests),
            ("stranger@example.invalid", .cancel, .selectedGuests, .removeGuests),
            (last, .request, .entireMeeting, .updateGuests),
        ] {
            let mail = try InvitationMessage(occurrence: event(), sender: organizer, guests: addresses,
                                             subject: "Change", body: "", method: method, sequence: 1, scope: scope)
            XCTAssertThrowsError(try mail.validate(previous: first)) {
                XCTAssertEqual($0 as? InvitationError, expected)
            }
            do {
                _ = try await history.deliver(mail, previous: first) { XCTFail("Unexpected submission") }
                XCTFail("Invalid recipients accepted")
            } catch { XCTAssertEqual(error as? InvitationError, expected) }
            XCTAssertEqual(try history.read(), first)
        }
        let removal = try InvitationMessage(occurrence: event(), sender: organizer, guests: target,
                                            subject: "Withdrawn", body: "", method: .cancel, sequence: 1,
                                            scope: .selectedGuests)
        let partial = try await history.deliver(removal, previous: first) {
            XCTAssertEqual(try history.read()?.guests, initial.recipients)
        }
        XCTAssertEqual(partial.guests, [last])
        XCTAssertTrue(partial.accepted)
        XCTAssertFalse(partial.cancelled)
        let updated = try InvitationMessage(occurrence: event(offset: 86400), sender: organizer, guests: last,
                                            subject: "Update", body: "", sequence: 2)
        let delivered = try await history.deliver(updated, previous: partial) {}
        let cancellation = try InvitationMessage(occurrence: event(offset: 86400), sender: organizer, guests: last,
                                                 subject: "Cancel", body: "", method: .cancel, sequence: 3)
        let final = try await history.deliver(cancellation, previous: delivered) {}
        XCTAssertTrue(final.cancelled)
        XCTAssertEqual(final.guests, [last])
        let staleRemoval = try InvitationMessage(occurrence: event(), sender: organizer, guests: target,
                                                 subject: "Withdrawn", body: "", method: .cancel, sequence: 4,
                                                 scope: .selectedGuests)
        XCTAssertThrowsError(try staleRemoval.validate(previous: final))
    }

    @MainActor
    func testManualRemovalDoesNotInventAnActiveGuestList() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = InvitationHistory(file: folder.appendingPathComponent("receipt"))
        let removal = try InvitationMessage(occurrence: event(), sender: organizer, guests: "guest.two@example.invalid",
                                            subject: "Withdrawn", body: "", method: .cancel, sequence: 3,
                                            scope: .selectedGuests)
        let saved = try await history.deliver(removal, previous: nil) {}
        XCTAssertTrue(saved.guests.isEmpty)
        XCTAssertTrue(saved.accepted)
        XCTAssertFalse(saved.cancelled)
        let next = try InvitationMessage(occurrence: event(), sender: organizer,
                                         guests: "guest+calendar@example.invalid", subject: "Update", body: "",
                                         sequence: 4)
        let update = try await history.deliver(next, previous: saved) {}
        XCTAssertEqual(update.guests, next.recipients)
    }

    @MainActor
    func testUnconfirmedRemovalKeepsGuestListAndReservesRevisionAfterRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("receipt")
        let history = InvitationHistory(file: file)
        let initial = try InvitationMessage(occurrence: event(), sender: organizer, guests: guests,
                                            subject: "Invite", body: "")
        let first = try await history.deliver(initial, previous: nil) {}
        let removal = try InvitationMessage(occurrence: event(), sender: organizer, guests: "guest.two@example.invalid",
                                            subject: "Withdrawn", body: "", method: .cancel, sequence: 1,
                                            scope: .selectedGuests)
        do {
            _ = try await history.deliver(removal, previous: first) { throw InvitationError.uncertain }
            XCTFail("Expected missing acknowledgement")
        } catch { XCTAssertEqual(error as? InvitationError, .uncertain) }
        let saved = try XCTUnwrap(InvitationHistory(file: file).read())
        XCTAssertEqual(saved.guests, initial.recipients)
        XCTAssertFalse(saved.accepted || saved.cancelled)
        XCTAssertEqual(saved.sequence, 1)
        XCTAssertThrowsError(try removal.validate(previous: saved))
    }

    /// Optional fixture files contain only these synthetic dates and addresses.
    /// The Python checker runs independently of the Swift importer.
    func testExportInteropMatrix() throws {
        let path = ProcessInfo.processInfo.environment["MGC_INVITATION_FIXTURE_DIR"]
        for allDay in [false, true] {
            let kind = allDay ? "day" : "timed"
            let scenarios = ["request", "update", "removal", "cancel"]
            for (revision, scenario) in scenarios.enumerated() {
                let start = Date(timeIntervalSince1970: (allDay ? 1_793_491_200 : 1_793_511_000) +
                    (revision == 0 ? 0 : 86400))
                let occurrence = InvitationOccurrence(uid: "synthetic-\(kind)@example.invalid",
                                                      title: "Review, part 2; 東京", start: start,
                                                      end: start.addingTimeInterval(allDay ? 172_800 : 7200),
                                                      allDay: allDay, singleOccurrence: false, zone: "America/New_York")
                let to = revision < 2 ? guests : revision == 2 ? "guest+calendar@example.invalid" : "guest.two@example.invalid"
                let mail = try InvitationMessage(occurrence: occurrence, sender: organizer, guests: to,
                                                 subject: subject, body: body, location: location,
                                                 method: revision < 2 ? .request : .cancel, sequence: revision,
                                                 scope: revision == 2 ? .selectedGuests : .entireMeeting,
                                                 now: stamp.addingTimeInterval(Double(revision)))
                XCTAssertEqual(InvitationMailDraft(invitation: mail).attachment, Data(mail.calendar.utf8))
                XCTAssertTrue(mail.calendar.contains("SEQUENCE:\(revision)\r\n"))
                XCTAssertTrue(mail.calendar.contains("UID:\(occurrence.uid)\r\n"))
                if !allDay, revision == 0 {
                    XCTAssertTrue(mail.text.contains("UTC-04:00"))
                    XCTAssertTrue(mail.text.contains("UTC-05:00"))
                }
                for line in mail.calendar.components(separatedBy: "\r\n") {
                    XCTAssertLessThanOrEqual(line.utf8.count, 75)
                }
                for line in mail.email.components(separatedBy: "\r\n") {
                    XCTAssertLessThanOrEqual(line.utf8.count, 78)
                    XCTAssertTrue(line.utf8.allSatisfy { $0 < 128 })
                }
                if let path, !path.isEmpty {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    if revision == 0 {
                        let copy = try InvitationMailDraft(copyOf: occurrence, guests: to, subject: subject,
                                                           body: body, location: location, now: stamp)
                        try copy.attachment.write(to: directory.appendingPathComponent("\(kind)-mail-copy.ics"))
                    }
                    for (suffix, value) in [("eml", mail.email), ("ics", mail.calendar)] {
                        let file = directory.appendingPathComponent("\(kind)-\(scenario).\(suffix)")
                        try Data(value.utf8).write(to: file, options: .atomic)
                    }
                }
            }
        }
    }
}
