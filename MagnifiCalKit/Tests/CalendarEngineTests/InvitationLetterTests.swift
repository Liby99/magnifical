@testable import CalendarEngine
import CalendarGeometry
import XCTest

final class InvitationLetterTests: XCTestCase {
    let host = "host@example.invalid"
    let guests = "Alex Lee <alex@example.invalid>, Sam <sam@example.invalid>"
    let sampleLink = "https://zoom.us/j/98760000000?x=2&y=3"

    func workshop() -> InvitationOccurrence {
        let start = DeadlineTZ.instant(2026, 5, 8, 19)
        let details = InvitationDetails(notes: """
        Location: Studio 2, west
        Zoom link: \(sampleLink)
        Other confidential notes, permanent address and private contacts
        """)
        return InvitationOccurrence(uid: "demo@example.invalid", title: "Studio review", start: start,
                                    end: start.addingTimeInterval(3600), allDay: false, singleOccurrence: false,
                                    zone: "America/New_York", details: details,
                                    series: Repeat(kind: "weekly", until: "2026-12-07", exdates: ["2026-09-07"]))
    }

    func testRichUpdateAndAttachmentDescribeTheSameWeeklyMeeting() throws {
        let event = workshop()
        let draft = try InvitationMailDraft(
            event: event,
            guests: guests,
            organizer: host,
            name: "Jamie Bell",
            sequence: 2
        )
        XCTAssertEqual(
            draft.subject,
            "Updated invitation: Studio review @ Weekly from 3pm to 4pm on Monday from Mon Jun 8 to Mon Dec 7, 2026 (ET) (host@example.invalid)"
        )
        let mail = try XCTUnwrap(draft.message)
        let html = try XCTUnwrap(draft.html)
        XCTAssertEqual(mail.subject, draft.subject)
        XCTAssertEqual(InvitationFormat.normalized(mail.text), draft.body)
        XCTAssertEqual(Data(mail.calendar.utf8), draft.attachment)
        let text = draft.body
        XCTAssertTrue(text.contains("Zoom link:\n" + sampleLink))
        XCTAssertTrue(text.contains("Location:\nStudio 2, west"))
        XCTAssertTrue(text.contains("When:\n" + event.schedule))
        XCTAssertTrue(text.contains("Except:\nMon Sep 7, 2026"))
        XCTAssertTrue(text.contains("Guests:\nJamie Bell – organizer · " + host))
        XCTAssertTrue(text.contains("Alex Lee · alex@example.invalid"))
        XCTAssertTrue(html.contains("href=\"https://zoom.us/j/98760000000?x=2&amp;y=3\""))
        XCTAssertTrue(html.contains("mailto:alex@example.invalid"))
        let paragraphs = text.components(separatedBy: "\n")
        XCTAssertEqual(draft.headingParagraphs.map { paragraphs[$0 - 1] },
                       ["Studio review", "Zoom link:", "Location:", "When:", "Except:", "Guests:"])
        let ics = mail.calendar.replacingOccurrences(of: "\r\n ", with: "")
        for field in ["METHOD:REQUEST", "SEQUENCE:2", "DTSTART;TZID=America/New_York:20260608T150000",
                      "DTEND;TZID=America/New_York:20260608T160000", "RRULE:FREQ=WEEKLY;UNTIL=20261207T200000Z",
                      "EXDATE;TZID=America/New_York:20260907T150000", "ORGANIZER;CN=\"Jamie Bell\":mailto:" + host,
                      "LOCATION:Studio 2\\, west", "URL:" + sampleLink, "DESCRIPTION:Zoom link: " + sampleLink,
                      "BEGIN:VTIMEZONE", "TZOFFSETFROM:-0400", "TZOFFSETTO:-0500", "BYMONTH=3;BYDAY=2SU",
                      "BYMONTH=11;BYDAY=1SU"] {
            XCTAssertTrue(ics.contains(field + "\r\n"), field)
        }
        for value in [mail.calendar, html, draft.body, draft.subject] {
            XCTAssertFalse(value.contains("confidential"))
        }
        for line in mail.calendar.components(separatedBy: "\r\n") {
            XCTAssertLessThanOrEqual(line.utf8.count, 75)
        }
        if let path = ProcessInfo.processInfo.environment["MGC_INVITATION_FIXTURE_DIR"], !path.isEmpty {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try draft.attachment.write(to: directory.appendingPathComponent("weekly.ics"))
            try Data(mail.email.utf8).write(to: directory.appendingPathComponent("weekly.eml"))
            try Data(html.utf8).write(to: directory.appendingPathComponent("weekly.html"))
        }
    }

    func testOnlyExplicitSafeMeetingDetailsAreShared() {
        let notes = """
        https://not-for-guests.invalid/docs
        Organizer: person@example.invalid
        <!--
        Location: Ignore this comment
        Meeting link: https://private.invalid/private
        -->
            Location: Ignore this code
        ~~~
        Location: Ignore this example
        ~~~
        Zoom: https://zoom.us/j/9876/bad trailing text
        Zoom: https://zoom.us/j/98760000000/private.ics
        Zoom: https://different.invalid/zoom
        Zoom link: https://user:password@private.invalid
        Meeting link: javascript:bad
        Location: https://calendar.invalid/private.ics
        """
        XCTAssertNil(InvitationDetails(notes: notes).link)
        XCTAssertNil(InvitationDetails(notes: notes).location)
        let details = InvitationDetails(notes: notes + "\nLocation: Room 1\nZoom: \(sampleLink)",
                                        occurrenceNotes: "Location: Room 2\nGoogle Meet: [Join](https://meet.google.com/abc-test)")
        XCTAssertEqual(details.location, "Room 2")
        XCTAssertEqual(details.linkLabel, "Google Meet")
        XCTAssertEqual(details.link?.absoluteString, "https://meet.google.com/abc-test")
        let managed = ManagedNote.render(provenance: "sample", meetingUrl: sampleLink, location: "Secret",
                                         organizer: host, attendees: [], description: "Not shared")
        XCTAssertEqual(InvitationDetails(notes: managed), InvitationDetails())
    }

    func testEscapingAndMailIdentityFallback() throws {
        let event = InvitationOccurrence(uid: "test@example.invalid", title: "<script> & Café", start: workshop().start,
                                         end: nil, allDay: false, singleOccurrence: false, zone: "America/New_York",
                                         details: InvitationDetails(notes: "Location: Room <b>"))
        let pending = try InvitationMailDraft(event: event, guests: guests)
        XCTAssertTrue(pending.needsMailIdentity)
        XCTAssertNil(pending.message)
        XCTAssertEqual(pending.subject, "Invitation: <script> & Café @ Mon Jun 8, 2026 at 3pm (EDT)")
        XCTAssertFalse(pending.body.contains("Zoom"))
        let html = try XCTUnwrap(pending.html)
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt; &amp; Café"))
        XCTAssertTrue(html.contains("Room &lt;b&gt;"))
        XCTAssertNil(try pending.usingMailOrganizer(address: "", name: "").message)
        XCTAssertNil(try pending.usingMailOrganizer(address: "Alex@example.invalid", name: "").message)
        let full = try pending.usingMailOrganizer(address: host, name: "Jordan \"J\" ^ Bell")
        XCTAssertEqual(full.message?.sender, host)
        XCTAssertFalse(full.needsMailIdentity)
        XCTAssertTrue(full.body.contains("Jordan \"J\" ^ Bell – organizer"))
        let ics = String(decoding: full.attachment, as: UTF8.self).replacingOccurrences(of: "\r\n ", with: "")
        XCTAssertTrue(ics.contains("ORGANIZER;CN=\"Jordan ^'J^' ^^ Bell\":mailto:host@example.invalid"))
        XCTAssertThrowsError(try InvitationMailDraft(event: event, guests: guests, organizer: host, name: "A\nB"))
        let update = try InvitationMailDraft(event: event, guests: guests, sequence: 1)
        XCTAssertTrue(update.requiresOrganizer)
        XCTAssertThrowsError(try update.usingMailOrganizer(address: "", name: ""))
        let cancellation = try InvitationMailDraft(
            event: event,
            guests: guests,
            organizer: host,
            method: .cancel,
            sequence: 1
        )
        XCTAssertTrue(cancellation.subject.hasPrefix("Cancelled invitation:"))
        XCTAssertTrue(String(decoding: cancellation.attachment, as: UTF8.self).contains("METHOD:CANCEL"))
    }

    func testAllDayAndClockBoundaryCases() throws {
        let allDay = InvitationOccurrence(uid: "summer@example.invalid", title: "Trip",
                                          start: DeadlineTZ.instant(2026, 6, 1, 0), end: DeadlineTZ.instant(
                                              2026,
                                              6,
                                              3,
                                              0
                                          ),
                                          allDay: true, singleOccurrence: false, zone: "Pacific/Honolulu",
                                          series: Repeat(
                                              kind: "yearly",
                                              n: 2,
                                              until: "2030-07-01",
                                              exdates: ["2028-07-01"]
                                          ))
        XCTAssertEqual(allDay.schedule, "Every 2 years for 2 days on July 1 from Wed Jul 1, 2026 to Mon Jul 1, 2030")
        let draft = try InvitationMailDraft(event: allDay, guests: guests)
        let file = String(decoding: draft.attachment, as: UTF8.self)
        XCTAssertTrue(file.contains("RRULE:FREQ=YEARLY;INTERVAL=2;UNTIL=20300701"))
        XCTAssertTrue(file.contains("EXDATE;VALUE=DATE:20280701"))
        XCTAssertTrue(file.contains("DTEND;VALUE=DATE:20260703"))
        XCTAssertFalse(file.contains("VTIMEZONE"))
        let fold = InvitationOccurrence(uid: "fold@example.invalid", title: "Flight",
                                        start: DeadlineTZ.instant(2026, 10, 1, 5.5), end: DeadlineTZ.instant(
                                            2026,
                                            10,
                                            1,
                                            6.5
                                        ),
                                        allDay: false, singleOccurrence: false, zone: "America/New_York")
        XCTAssertTrue(fold.schedule.contains("from 1:30am (EDT) to 1:30am (EST)"))
        let overnight = InvitationOccurrence(uid: "night@example.invalid", title: "Late ferry",
                                             start: DeadlineTZ.instant(2026, 11, 31, 23.5), end: DeadlineTZ.instant(
                                                 2027,
                                                 0,
                                                 1,
                                                 1
                                             ),
                                             allDay: false, singleOccurrence: false, zone: "UTC")
        XCTAssertTrue(overnight.schedule.contains("11:30pm to Fri Jan 1, 2027 at 1am"))
    }

    func testBadRecurrenceCannotInjectCalendarFields() throws {
        var event = workshop()
        for invalid in [Repeat(kind: "unknown"), Repeat(kind: "weekdays", days: [1, 30]),
                        Repeat(kind: "weekly", until: "2026-13-05"), Repeat(kind: "daily", until: "2026-02-28"),
                        Repeat(kind: "weekly", exdates: ["2026-01-01\nATTENDEE:bad"])] {
            event.series = invalid
            XCTAssertThrowsError(try InvitationMailDraft(event: event, guests: guests))
        }
        event.series = Repeat(kind: "weekdays", n: 2, days: [1, 3, 3, 5])
        XCTAssertTrue(event.schedule.contains("Every 2 weeks from 3pm to 4pm on Monday, Wednesday, and Friday"))
        let draft = try InvitationMailDraft(event: event, guests: guests)
        XCTAssertTrue(String(decoding: draft.attachment, as: UTF8.self)
            .contains("FREQ=WEEKLY;BYDAY=MO,WE,FR;INTERVAL=2;WKST=SU"))
    }

    @MainActor
    func testSeriesAndSelectedDateHaveSeparateStableIdentitiesAndDetails() throws {
        redirectStoreToTemp()
        defer {
            try? FileManager.default.removeItem(at: calendarKitBaseDir())
            unsetenv("CC_DEMO_DATADIR")
        }
        let engine = CalendarEngine()
        let original = engine.newEntry(on: YMD(2026, 5, 8), hour: 15)
        var draft = original
        draft.title = "Class"
        draft.zone = "America/New_York"
        draft.notes = "Location: First room\nKeep private"
        draft.recurrence = .init(kind: "weekly", until: "2026-12-07")
        let id = try engine.saveEntry(draft, original: original)
        let key = occKey(id, YMD(2026, 11, 7))
        engine.setOccNote(id, key, "Location: Other room")
        let occurrence = try XCTUnwrap(engine.invitationOccurrence(for: key))
        let series = try XCTUnwrap(engine.invitationOccurrence(for: key, series: true))
        XCTAssertEqual(series, engine.invitationOccurrence(for: id, series: true))
        XCTAssertNotEqual(occurrence.uid, series.uid)
        XCTAssertTrue(occurrence.singleOccurrence)
        XCTAssertNil(occurrence.series)
        XCTAssertEqual(occurrence.details.location, "Other room")
        XCTAssertEqual(series.details.location, "First room")
        XCTAssertEqual(series.start, workshop().start)
        XCTAssertEqual(InvitationFormat.timestamp(occurrence.start), "20261207T200000Z")
        XCTAssertNil(try engine.lastInvitation(for: series))
    }
}
