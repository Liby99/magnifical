@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class SubscriptionCopyTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    func testEventKitAllDayAcrossDaylightSavingPreservesDatesAndOmitsPrivateMetadata() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 7)))
        let end = try XCTUnwrap(cal.date(byAdding: .day, value: 3, to: start))
        let event = FetchedAppleEvent(uid: "private-source", eventId: "private-local", title: "Trip",
                                      start: start, end: end, allDay: true, calendarId: "private-calendar",
                                      colorHex: "#3355aa", notes: "private-body", location: "Lake",
                                      url: "https://example.invalid/private-link", organizer: "private-person",
                                      attendees: [], sourceTitle: "private-account", calendarTitle: "Travel")
        let engine = CalendarEngine()
        engine.mergeAppleEvents([event])
        XCTAssertEqual(engine.imported.bands.count, 1)
        let source = AppleCalendarInfo(id: event.calendarId, title: "Travel", source: "private-account",
                                       colorHex: "#3355aa")
        let copy = SubscriptionCopy.apple([event], source: source, range: start ..< end)
        let first = try XCTUnwrap(copy.events.first)
        XCTAssertEqual(first.start, DeadlineTZ.instant(2026, 2, 7, 0))
        XCTAssertEqual(first.end, DeadlineTZ.instant(2026, 2, 10, 0))
        XCTAssertFalse(try String(decoding: JSONEncoder().encode(copy), as: UTF8.self).contains("private-"))
        engine.onExternalCalendarSnapshot?(copy)
        XCTAssertEqual(engine.imported.bands.count, 1, "A source device must not see a duplicate")
        let phone = CalendarEngine(cloudReadOnly: true)
        phone.mainTz = "America/Los_Angeles"
        XCTAssertEqual(phone.imported.bands.count, 1)
        XCTAssertEqual(phone.imported.bands.first?.endDay, 9)
        XCTAssertFalse(phone.isProviderEvent(first.boxID))
        XCTAssertEqual(phone.importedProvenance(first.boxID)?.label, "Travel")
    }

    func testFeedProjectionKeepsTimesAndNeverCarriesPrivateAddressOrUID() throws {
        let key = ICSFeedKey.feedKey("https://example.invalid/private-feed")
        let event = TimedEvent(id: "gcal-" + key + "-private-uid", year: 2026, month: 4, day: 6,
                               startHour: 9, endHour: 10, title: "Coffee", color: "blue",
                               anchorTz: "America/New_York")
        let copy = SubscriptionCopy.feed(key: key, title: "https://example.invalid/private-feed",
                                         events: [event], bands: [], years: 2025 ... 2027, color: "red")
        let row = try XCTUnwrap(copy.events.first)
        XCTAssertEqual(row.start, DeadlineTZ.instant(2026, 4, 6, 13))
        XCTAssertEqual(row.end, DeadlineTZ.instant(2026, 4, 6, 14))
        XCTAssertEqual(row.color, "red")
        XCTAssertFalse(try String(decoding: JSONEncoder().encode(copy), as: UTF8.self).contains("private-"))
        let engine = CalendarEngine()
        engine.onExternalCalendarSnapshot?(copy)
        XCTAssertEqual(engine.imported.events.first?.id, row.boxID)
        engine.mergeFeed(key: key, events: [event], bands: [], rich: [:], uids: [:])
        XCTAssertEqual(engine.imported.events.map(\.id), [event.id])
        engine.importICSFeeds(urls: [])
        XCTAssertEqual(engine.imported.events.map(\.id), [row.boxID])
    }

    func testInvalidAndIncompleteFeedsDoNotReplaceTheLastGoodCopy() {
        let first = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"
        let last = "END:VCALENDAR\r\n"
        XCTAssertTrue(ICSImport.completeFeed(first + last))
        XCTAssertFalse(ICSImport.completeFeed("<html>Login required</html>"))
        XCTAssertFalse(ICSImport.completeFeed(first + "BEGIN:VEVENT\r\n" + last))
        XCTAssertFalse(ICSImport.completeFeed(first + "BEGIN:VEVENT\r\nDTSTART:oops\r\nEND:VEVENT\r\n" + last))
        XCTAssertTrue(ICSImport
            .completeFeed(first + "BEGIN:VEVENT\r\nDTSTART:20260603T080000Z\r\nEND:VEVENT\r\n" + last))
    }
}
