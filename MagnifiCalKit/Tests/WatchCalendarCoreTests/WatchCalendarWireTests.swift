import Foundation
import XCTest
import WatchCalendarCore

final class WatchCalendarWireTests: XCTestCase {
    func testPropertyListRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_797_347_880)
        let event = WatchCalendarEvent(id: "one", title: "Studio review", start: now,
                                       end: now.addingTimeInterval(1800), color: 1)
        let day = WatchCalendarDay(date: 20261215, activity: 1, hasDetails: true, checkedAt: now)
        let value = WatchCalendarSnapshot(senderID: "phone", scopeID: "calendar", revision: 12,
            generatedAt: now, timeZoneID: "America/New_York", days: [day], events: [event])
        let context = try WatchCalendarWire.context(for: value)
        let bytes = try PropertyListSerialization.data(fromPropertyList: context, format: .binary, options: 0)
        let copy = try XCTUnwrap(try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any])
        XCTAssertEqual(try WatchCalendarWire.read(copy), .snapshot(value))
    }
}
