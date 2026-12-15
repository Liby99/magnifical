@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class CalendarInvitationTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private func fixture(_ kind: CalendarEntryDraft.Kind = .timed) throws -> (CalendarEngine, InvitationOccurrence) {
        let engine = CalendarEngine()
        let original = engine.newEntry(on: YMD(2026, 11, 31), hour: 23.5)
        var draft = original
        draft.kind = kind
        draft.title = "Ferry, pier 3; west"
        draft.notes = "Private medical notes and attachment"
        draft.zone = "America/New_York"
        draft.end = original.start.addingTimeInterval(kind == .band ? 86400 : 7200)
        let id = try engine.saveEntry(draft, original: original)
        return try (engine, XCTUnwrap(engine.invitationOccurrence(for: id)))
    }

    func testMailAndCalendarCarryTheSameRequestWithLongUnicodeAndEscapes() throws {
        let (_, occurrence) = try fixture()
        let subject = String(repeating: "Planning 🐦 会议 ", count: 15)
        let body = "First, item; here\\now\r\nSecond\rThird\n" + String(repeating: "🌱", count: 68)
        let mail = try InvitationMessage(occurrence: occurrence, sender: "organizer@example.invalid",
                                         guests: "A+work@example.invalid; a+work@example.invalid, b@example.invalid",
                                         subject: subject, body: body, location: "Gate 4")
        XCTAssertEqual(mail.recipients, ["A+work@example.invalid", "b@example.invalid"])
        XCTAssertFalse(mail.text.contains("Private medical"))
        XCTAssertFalse(mail.calendar.contains("Private medical"))
        XCTAssertTrue(mail.email.contains("Content-Type: multipart/alternative;"))
        XCTAssertTrue(mail.email.contains("text/calendar; charset=UTF-8; method=REQUEST"))
        XCTAssertTrue(mail.email.contains("filename=\"invite.ics\""))
        let calendar = mail.calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(calendar.contains("SUMMARY:Ferry\\, pier 3\\; west"))
        XCTAssertTrue(calendar.contains("DESCRIPTION:First\\, item\\; here\\\\now\\nSecond\\nThird\\n"))
        XCTAssertTrue(calendar.contains("DTSTART:20270101T043000Z\r\nDTEND:20270101T063000Z"))
        XCTAssertTrue(calendar.contains("ORGANIZER:mailto:organizer@example.invalid"))
        XCTAssertTrue(calendar.contains("RSVP=TRUE:mailto:A+work@example.invalid"))
        for line in mail.calendar.components(separatedBy: "\r\n") {
            XCTAssertLessThanOrEqual(line.utf8.count, 75)
        }
        let parts = mail.email.components(separatedBy: "Content-Transfer-Encoding: base64\r\n\r\n")
        XCTAssertEqual(parts.count, 3)
        for (encoded, source) in zip(parts.dropFirst(), [mail.text, mail.calendar]) {
            let block = encoded.components(separatedBy: "\r\n--")[0].replacingOccurrences(of: "\r\n", with: "")
            XCTAssertEqual(Data(base64Encoded: block), Data(source.utf8))
        }
        for content in [mail.calendar, mail.email] {
            let rest = content.replacingOccurrences(of: "\r\n", with: "")
            XCTAssertFalse(rest.contains("\n") || rest.contains("\r"))
        }
        let parsed = ICSImport.items(from: mail.calendar, provenance: "Test")
        XCTAssertEqual(parsed.events.first?.title, occurrence.title)
        XCTAssertEqual(parsed.events.count, 1)
    }

    func testMailDraftWithoutFromIsPrivateAndImportsOneTimedEvent() throws {
        let (engine, occurrence) = try fixture()
        let draft = try InvitationMailDraft(copyOf: occurrence,
                                            guests: "Alex Chen <a@example.invalid>, A@example.invalid",
                                            subject: "  Meet me there  ", body: "Bring a map.\r\nSee you there.",
                                            location: "Pier 1")
        XCTAssertEqual(draft.recipients, ["a@example.invalid"])
        XCTAssertEqual(draft.subject, "Meet me there")
        XCTAssertTrue(draft.body.hasPrefix("Hi Alex Chen,\n\n"))
        XCTAssertTrue(draft.body.contains(occurrence.when))
        XCTAssertTrue(draft.body.contains("\n\nBring a map.\nSee you there.\n\nInvitation · "))
        XCTAssertTrue(draft.body.hasSuffix("\nPier 1\n"))
        let ics = try XCTUnwrap(String(data: draft.attachment, encoding: .utf8))
        for privateString in ["ATTENDEE", "ORGANIZER", "METHOD:", "example.invalid", "Private medical", "RRULE"] {
            XCTAssertFalse(ics.contains(privateString))
        }
        XCTAssertFalse(draft.body.contains("Private medical"))
        XCTAssertTrue(ics.contains("DTSTART:20270101T043000Z\r\nDTEND:20270101T063000Z"))
        XCTAssertTrue(ics.contains("DESCRIPTION:Bring a map.\\nSee you there."))
        let imported = ICSImport.items(from: ics, provenance: "Test")
        XCTAssertEqual(imported.events.map(\.title), [occurrence.title])
        XCTAssertNil(try engine.lastInvitation(for: occurrence))
    }

    func testAppleMailDraftKeepsCalendarBytesAndNamesOutOfAddressHeaders() throws {
        let (engine, event) = try fixture(.band)
        let mail = try InvitationMessage(occurrence: event, sender: "owner@example.invalid",
                                         guests: "Alex \"A\" ^ Lee <a@example.invalid>, 林 <b@example.invalid>",
                                         subject: "Review", body: "See you there")
        let draft = InvitationMailDraft(invitation: mail)
        XCTAssertEqual(draft.attachment, Data(mail.calendar.utf8))
        XCTAssertEqual(draft.subject, "Review")
        XCTAssertEqual(draft.recipients, ["a@example.invalid", "b@example.invalid"])
        XCTAssertTrue(draft.body.contains("林"))
        let ics = mail.calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(ics.contains("RSVP=TRUE;CN=\"Alex ^'A^' ^^ Lee\":mailto:a@example.invalid"))
        XCTAssertTrue(ics.contains("RSVP=TRUE;CN=\"林\":mailto:b@example.invalid"))
        XCTAssertTrue(ics.contains("DTSTART;VALUE=DATE:20261231\r\nDTEND;VALUE=DATE:20270102"))
        XCTAssertFalse(mail.email.contains("Alex"))
        XCTAssertNil(try engine.lastInvitation(for: event))
    }

    func testMailDraftRejectsMalformedDisplayAddressesAndHeaders() throws {
        let (_, event) = try fixture()
        for value in ["A <a@example.invalid> extra", "A <a@example.invalid", "A <a@example.invalid>>",
                      "Hi\r\nBcc: <a@example.invalid>", "other@example.invalid <a@example.invalid>",
                      "A\u{202e} <a@example.invalid>", "not an address", "", "A < >"] {
            XCTAssertThrowsError(try InvitationMailDraft(copyOf: event, guests: value, subject: "Hello", body: ""))
        }
        XCTAssertThrowsError(try InvitationMailDraft(copyOf: event, guests: "a@example.invalid",
                                                     subject: "Hello\nBcc: b@example.invalid", body: ""))
        XCTAssertThrowsError(try InvitationMessage(occurrence: event, sender: "a@example.invalid",
                                                   guests: "Alex <A@example.invalid>", subject: "Hello", body: ""))
    }

    func testCancellationRetainsUIDAndAllDayEndIsExclusive() throws {
        let (_, day) = try fixture(.band)
        let message = try InvitationMessage(occurrence: day, sender: "a@example.invalid", guests: "b@example.invalid",
                                            subject: "Cancelled", body: "Sorry", method: .cancel, sequence: 2)
        let calendar = message.calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(calendar.contains("UID:" + day.uid))
        XCTAssertTrue(calendar.contains("DTSTART;VALUE=DATE:20261231\r\nDTEND;VALUE=DATE:20270102"))
        XCTAssertTrue(calendar.contains("STATUS:CANCELLED"))
        XCTAssertTrue(calendar.contains("SEQUENCE:2"))
        XCTAssertTrue(calendar.contains("METHOD:CANCEL"))
        XCTAssertTrue(message.email.contains("method=CANCEL"))
        XCTAssertFalse(calendar.contains("RSVP=TRUE"))
    }

    func testReschedulingTheSavedEventAcrossDSTPreservesMeetingIdentity() throws {
        let engine = CalendarEngine()
        let base = engine.newEntry(on: YMD(2026, 2, 7), hour: 12)
        var draft = base
        draft.title = "Saturday meeting"
        draft.zone = "America/New_York"
        let id = try engine.saveEntry(draft, original: base)
        let initial = try XCTUnwrap(engine.invitationOccurrence(for: id))
        let original = try XCTUnwrap(engine.entryDraft(for: id))
        var moved = original
        moved.title = "Sunday meeting"
        moved.start = original.start.addingTimeInterval(86400)
        moved.end = original.end.addingTimeInterval(86400)
        let updatedID = try engine.saveEntry(moved, original: original)
        let update = try XCTUnwrap(engine.invitationOccurrence(for: updatedID))
        XCTAssertEqual(update.uid, initial.uid)
        XCTAssertEqual(update.start.timeIntervalSince(initial.start), 23 * 3600)
        XCTAssertEqual(update.title, moved.title)
        let mail = try InvitationMessage(
            occurrence: update,
            sender: "host@example.invalid",
            guests: "guest@example.invalid",
            subject: "Change",
            body: "",
            sequence: 1
        )
        let ics = mail.calendar.replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(ics.contains("UID:" + initial.uid))
        XCTAssertTrue(ics.contains("DTSTART:20260308T160000Z"))
    }

    func testRejectsHeaderInjectionAndControlCharacters() throws {
        let (_, occurrence) = try fixture()
        func build(_ guest: String = "guest@example.invalid", from: String = "a@example.invalid",
                   subject: String = "Meet", text: String = "") throws {
            _ = try InvitationMessage(occurrence: occurrence, sender: from, guests: guest, subject: subject, body: text)
        }
        XCTAssertThrowsError(try build("guest@example.invalid\r\nBcc:other@example.invalid"))
        XCTAssertThrowsError(try build(from: "name@example.invalid\nMAIL FROM:"))
        XCTAssertThrowsError(try build(subject: "Hello\r\nX-Test: injected"))
        XCTAssertThrowsError(try build(text: "null\0"))
        XCTAssertThrowsError(try build("a@example.invalid"))
        XCTAssertThrowsError(try build("name..here@example.invalid"))
        XCTAssertThrowsError(try build(""))
    }

    func testSelectedOccurrenceOnlyAndNoAccidentalGuestData() throws {
        let engine = CalendarEngine()
        let base = engine.newEntry(on: YMD(2026, 2, 1), hour: 9)
        var draft = base
        draft.title = "Sunday lesson"
        draft.zone = "America/New_York"
        draft.recurrence = Repeat(kind: "weekly")
        let id = try engine.saveEntry(draft, original: base)
        let first = try XCTUnwrap(engine.invitationOccurrence(for: id))
        let selected = try XCTUnwrap(engine.invitationOccurrence(for: occKey(id, YMD(2026, 2, 8))))
        XCTAssertTrue(selected.singleOccurrence)
        XCTAssertNotEqual(first.uid, selected.uid)
        XCTAssertEqual(InvitationFormat.timestamp(first.start), "20260301T140000Z")
        XCTAssertEqual(InvitationFormat.timestamp(selected.start), "20260308T130000Z")
        let mail = try InvitationMailDraft(copyOf: selected, guests: "a@example.invalid", subject: "Lesson", body: "")
        let ics = String(decoding: mail.attachment, as: UTF8.self)
        XCTAssertTrue(ics.contains("DTSTART:20260308T130000Z"))
        XCTAssertFalse(ics.contains("RRULE"))
        XCTAssertNil(engine.invitationOccurrence(for: "external-unknown"))
    }
}
