@testable import CalendarEngine
import XCTest

extension ProviderClientTests {
    func testOffsetFreeNamedZonesRequireExactlyOneLocalClockReading() throws {
        for provider in CalendarProvider.allCases {
            let zone = provider == .google ? "America/New_York" : "Eastern Standard Time"
            func timed(_ stamp: String) throws -> Date {
                try ProviderDates.timed(stamp, zoneID: zone, provider: provider)
            }
            XCTAssertEqual(try timed("2026-03-08T01:30:00"), try ProviderDates.instant("2026-03-08T06:30:00Z"))
            XCTAssertEqual(try timed("2026-03-08T03:30:00"), try ProviderDates.instant("2026-03-08T07:30:00Z"))
            for local in ["2026-03-08T02:30:00", "2026-11-01T01:30:00"] {
                XCTAssertThrowsError(try timed(local)) {
                    XCTAssertEqual($0 as? ProviderFailure, .ambiguousTime)
                }
            }
            let earlier = try timed("2026-11-01T01:30:00-04:00")
            let later = try timed("2026-11-01T01:30:00-05:00")
            XCTAssertEqual(later.timeIntervalSince(earlier), 3600)
            let resolved = try ProviderDates.zone(zone, provider: provider)
            if provider == .google {
                XCTAssertEqual(try ProviderDates.timestamp(later, in: resolved, provider: provider),
                               "2026-11-01T01:30:00-05:00")
            } else {
                XCTAssertThrowsError(try ProviderDates.timestamp(later, in: resolved, provider: provider))
            }
        }
        let kathmandu = try ProviderDates.zone("Asia/Kathmandu", provider: .google)
        XCTAssertEqual(try ProviderDates.timestamp(ProviderDates.instant("2026-06-01T00:00:00Z"),
                                                   in: kathmandu, provider: .google), "2026-06-01T05:45:00+05:45")
        XCTAssertThrowsError(try ProviderDates.timed("2026-01-01T10:00:00", zoneID: nil, provider: .google))
    }

    func testEndOnlyPatchPreservesOriginalZoneAndLeavesStartAndOtherFieldsAlone() async throws {
        for provider in CalendarProvider.allCases {
            let google = provider == .google
            var item = event(provider)
            let label = google ? "America/New_York" : "Eastern Standard Time"
            item[google ? "description" : "body"] = "Leave my notes alone."
            item["attachments"] = [["name": "Do not resend"]]
            if google {
                item["start"] = ["dateTime": "2026-03-07T23:00:00.123", "timeZone": label]
                item["end"] = ["dateTime": "2026-03-08T03:30:00", "timeZone": label]
            } else {
                item["originalStartTimeZone"] = label
                item["originalEndTimeZone"] = label
                item["start"] = ["dateTime": "2026-03-08T04:00:00.1230000", "timeZone": "UTC"]
                item["end"] = ["dateTime": "2026-03-08T07:30:00.0000000", "timeZone": "UTC"]
            }
            let fixture = try ProviderFixture([(200, finalPage(provider, [item])), (200, rights(provider)),
                                               (200, item), (200, ["id": "item"])])
            let client = fixture.client(provider)
            let window = try await client.fetch(calendar, in: range)
            var draft = try ProviderEventDraft(XCTUnwrap(window.events["item"]))
            XCTAssertEqual(draft.start, try ProviderDates.instant("2026-03-08T04:00:00.123Z"))
            draft.end = try ProviderDates.instant("2026-03-09T13:00:00.250Z")
            try await client.save(draft, in: calendar)
            let requests = await fixture.calls
            let data = try XCTUnwrap(requests.last?.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
            XCTAssertEqual(Set(body.keys), ["end"])
            let end = try XCTUnwrap(body["end"] as? [String: String])
            XCTAssertEqual(end["timeZone"], label)
            XCTAssertEqual(end["dateTime"], "2026-03-09T09:00:00.2500000" + (google ? "-04:00" : ""))
            XCTAssertEqual(try client.eventDate(end, allDay: false), draft.end)
        }
    }

    func testGraphAllDayBoundariesAcrossBothDSTChangesUseOriginalCivilDates() async throws {
        let zone = "Eastern Standard Time"
        for (start, end) in [("2026-03-08T05:00:00", "2026-03-10T04:00:00"),
                             ("2026-11-01T04:00:00", "2026-11-03T05:00:00"),
                             ("2026-11-01T00:00:00", "2026-11-03T00:00:00")] {
            var item = event(.microsoft)
            item["isAllDay"] = true
            item["start"] = ["dateTime": start + ".0000000", "timeZone": "UTC"]
            item["end"] = ["dateTime": end + ".0000000", "timeZone": "UTC"]
            item["originalStartTimeZone"] = zone
            item["originalEndTimeZone"] = zone
            let fixture = try ProviderFixture([(200, finalPage(.microsoft, [item])), (200, rights(.microsoft)),
                                               (200, item), (200, ["id": "item"])])
            let client = fixture.client(.microsoft)
            let window = try await client.fetch(calendar, in: range)
            var draft = try ProviderEventDraft(XCTUnwrap(window.events["item"]))
            XCTAssertTrue(draft.allDay)
            XCTAssertEqual(draft.start, try ProviderDates.day(String(start.prefix(10))))
            XCTAssertEqual(draft.end, try ProviderDates.day(String(end.prefix(10))))
            XCTAssertEqual(draft.end.timeIntervalSince(draft.start), 172_800)
            draft.end = draft.end.addingTimeInterval(86400)
            try await client.save(draft, in: calendar)
            let requests = await fixture.calls
            let data = try XCTUnwrap(requests.last?.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
            XCTAssertEqual(Set(body.keys), ["end"])
            let stamp = try XCTUnwrap(body["end"] as? [String: String])
            XCTAssertEqual(stamp["dateTime"], ProviderDates.day(draft.end) + "T00:00:00")
            XCTAssertEqual(stamp["timeZone"], zone)
        }
    }

    func testNonMidnightAllDayAndConflictingOutlookZonesAreRejected() async throws {
        var day = event(.microsoft)
        day["isAllDay"] = true
        day["end"] = ["dateTime": "2026-03-10T00:00:00", "timeZone": "UTC"]
        for (time, zone) in [("00:00:00.0010000", "UTC"), ("12:00:00", "UTC"),
                             ("00:00:00", "Eastern Standard Time")] {
            day["start"] = ["dateTime": "2026-03-08T" + time, "timeZone": zone]
            let fixture = try ProviderFixture([(200, finalPage(.microsoft, [day]))])
            do {
                _ = try await fixture.client(.microsoft).fetch(calendar, in: range)
                XCTFail("Invalid all-day endpoints accepted")
            } catch {
                XCTAssertTrue([ProviderFailure.incomplete, .invalidResponse].contains(error as? ProviderFailure))
            }
        }
    }

    func testAllDayConversionCountsAFractionalLastDayButNotAnExclusiveMidnight() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try ProviderDates.instant("2026-10-31T19:00:00-04:00")
        let midnight = try ProviderDates.instant("2026-11-02T00:00:00-05:00")
        for offset in [0.0, 0.125] {
            var draft = ProviderEventDraft(start: start, end: midnight.addingTimeInterval(offset))
            draft.setAllDay(true, zone: zone)
            XCTAssertEqual(draft.start, try ProviderDates.day("2026-10-31"))
            XCTAssertEqual(draft.end, try ProviderDates.day(offset == 0 ? "2026-11-02" : "2026-11-03"))
            draft.setAllDay(false, zone: zone)
            XCTAssertEqual(draft.start, try ProviderDates.instant("2026-10-31T09:00:00-04:00"))
            XCTAssertEqual(
                draft.end,
                try ProviderDates.instant(offset == 0 ? "2026-11-01T10:00:00-05:00" : "2026-11-02T10:00:00-05:00")
            )
        }
    }
}
