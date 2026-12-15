@testable import CalendarEngine
import Foundation
import XCTest

actor ProviderFixture: ProviderTransport {
    typealias Reply = (Int, [String: Any])
    private var replies: [(Int, Data)]
    private(set) var calls: [URLRequest] = []

    private let beforeReply: @Sendable (Int) async -> Void

    init(_ replies: [Reply], beforeReply: @escaping @Sendable (Int) async -> Void = { _ in }) throws {
        self.beforeReply = beforeReply
        self.replies = try replies.map { try ($0.0, JSONSerialization.data(withJSONObject: $0.1)) }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        calls.append(request)
        guard !replies.isEmpty else {
            XCTFail("Unexpected request")
            throw ProviderFailure.offline
        }
        let (status, data) = replies.removeFirst()
        await beforeReply(calls.count)
        return (data, status)
    }

    nonisolated func client(_ provider: CalendarProvider) -> ProviderClient {
        ProviderClient(provider: provider, token: "synthetic", transport: self)
    }
}

final class ProviderClientTests: XCTestCase {
    typealias Object = [String: Any]
    let calendar = ProviderCalendar(accountID: "opaque-account", sourceID: "cal+one@example.invalid",
                                    title: "Fixture", canEdit: true, isDefault: true)
    let graphRoot = "https://graph.microsoft.com/v1.0/me/calendarView/delta?"
    var range: Range<Date> {
        get throws { try ProviderDates.day("2026-01-01") ..< ProviderDates.day("2027-01-01") }
    }

    func rights(_ provider: CalendarProvider, writable: Bool = true) -> Object {
        switch provider {
        case .google:
            [
                "id": calendar.sourceID,
                "summary": "Fixture",
                "accessRole": writable ? "writer" : "reader",
                "primary": true,
            ]
        case .microsoft:
            ["id": calendar.sourceID, "name": "Fixture", "canEdit": writable, "isDefaultCalendar": true]
        }
    }

    func event(_ provider: CalendarProvider, id: String = "item", version: String = "\"v1\"") -> Object {
        switch provider {
        case .google:
            ["id": id, "etag": version, "summary": "Studio", "organizer": ["self": true],
             "recurringEventId": "master", "start": ["dateTime": "2026-03-08T01:30:00-05:00"],
             "end": ["dateTime": "2026-03-08T03:30:00.250-04:00"], "location": "Library"]
        case .microsoft:
            ["id": id, "@odata.etag": version, "subject": "Studio", "isOrganizer": true,
             "type": "exception", "location": ["displayName": "Library"],
             "start": ["dateTime": "2026-03-08T06:30:00.0000000", "timeZone": "UTC"],
             "end": ["dateTime": "2026-03-08T07:30:00.2500000", "timeZone": "UTC"]]
        }
    }

    func page(_ provider: CalendarProvider, _ events: [Object]) -> Object {
        [provider == .google ? "items" : "value": events]
    }

    func testProvidersPageCalendarListPreservePermissionsAndEscapeOpaqueIDs() async throws {
        for provider in CalendarProvider.allCases {
            var second = rights(provider, writable: false)
            second["id"] = "two/with?query#fragment"
            second["isDefaultCalendar"] = false
            second["primary"] = false
            var first = page(provider, [rights(provider)])
            if provider == .google {
                first["nextPageToken"] = "opaque+/="
            } else {
                first["@odata.nextLink"] = "https://graph.microsoft.com/v1.0/me/calendars?$skiptoken=2"
            }
            let fixture = try ProviderFixture([
                (200, first),
                (200, page(provider, [second])),
                (200, page(provider, [])),
            ])
            let client = fixture.client(provider)
            let calendars = try await client.calendars(accountID: calendar.accountID)
            XCTAssertEqual(calendars.map(\.canEdit), [true, false])
            XCTAssertEqual(calendars.first?.id, calendar.id)
            _ = try await client.fetch(calendars[1], in: range)
            let calls = await fixture.calls
            XCTAssertTrue(calls.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic" })
            XCTAssertTrue(try XCTUnwrap(calls[2].url).absoluteString.contains("two%2Fwith%3Fquery%23fragment"))
            if provider == .google {
                XCTAssertTrue(try XCTUnwrap(calls[1].url).absoluteString.contains("%2B"))
            } else {
                XCTAssertTrue(try XCTUnwrap(calls[1].value(forHTTPHeaderField: "Prefer")).contains("ImmutableId"))
            }
        }
    }

    func testDeltaKeepsExceptionsAndDeletesOnlyCancelledOccurrencesAcrossPages() async throws {
        for provider in CalendarProvider.allCases {
            let google = provider == .google
            var first = page(provider, [event(provider), event(provider, id: "another")])
            let nextKey = google ? "nextPageToken" : "@odata.nextLink"
            let cursorKey = google ? "nextSyncToken" : "@odata.deltaLink"
            first[nextKey] = google ? "p2" : graphRoot + "p=2"
            var allDay = event(provider, id: "allDay")
            if google {
                allDay["start"] = ["date": "2026-03-08"]
                allDay["end"] = ["date": "2026-03-10"]
            } else {
                allDay["isAllDay"] = true
                allDay["start"] = ["dateTime": "2026-03-08T00:00:00.0000000", "timeZone": "UTC"]
                allDay["end"] = ["dateTime": "2026-03-10T00:00:00.0000000", "timeZone": "UTC"]
            }
            let cursor = google ? "v1" : graphRoot + "cursor=1"
            var second = page(provider, [allDay, event(provider)])
            second[cursorKey] = cursor
            let cancelled: Object = google ? ["id": "item", "status": "cancelled"] : ["id": "item", "isCancelled": true]
            let removed: Object = google ? ["id": "allDay", "status": "cancelled"] : ["id": "allDay", "@removed": [:]]
            var third = page(provider, [cancelled, removed])
            third[cursorKey] = google ? "v2" : graphRoot + "cursor=2"
            let fixture = try ProviderFixture([(200, first), (200, second), (200, third)])
            let client = fixture.client(provider)
            let initial = try await client.fetch(calendar, in: range)
            let snapshot = initial.snapshot(provider: provider, receivedAt: Date())
            XCTAssertEqual(initial.cursor, cursor)
            XCTAssertEqual(snapshot.events.count, 3)
            let timed = try XCTUnwrap(initial.events["item"])
            XCTAssertTrue(timed.recurring)
            XCTAssertEqual(timed.row.end.timeIntervalSince(timed.row.start), 3600.25, accuracy: 0.001)
            XCTAssertEqual(timed.row.location, "Library")
            XCTAssertEqual(initial.events["allDay"]?.row.end, try ProviderDates.day("2026-03-10"))
            let data = try JSONEncoder().encode(snapshot)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("cal+one"))
            XCTAssertEqual(try JSONDecoder().decode(ExternalCalendarSnapshot.self, from: data), snapshot)
            let delta = try await client.fetch(calendar, in: range, previous: initial)
            XCTAssertEqual(delta.events.count, 1)
            XCTAssertEqual(delta.events["another"]?.row.boxID, initial.events["another"]?.row.boxID)
            let calls = await fixture.calls
            let last = try XCTUnwrap(calls.last?.url?.absoluteString)
            if google {
                XCTAssertTrue(last.contains("syncToken=v1"))
                XCTAssertFalse(last.contains("timeMin"))
            } else {
                XCTAssertEqual(last, cursor)
            }
        }
    }

    func testInvalidatedCursorReloadsAndFailedPageDoesNotCommit() async throws {
        let first: Object = ["items": [event(.google)], "nextSyncToken": "old"]
        let second: Object = ["items": [], "nextPageToken": "another"]
        let fixture = try ProviderFixture([(200, first), (410, [:]), (200, second), (503, [:])])
        let client = fixture.client(.google)
        let previous = try await client.fetch(calendar, in: range)
        do {
            _ = try await client.fetch(calendar, in: range, previous: previous)
            XCTFail("Incomplete fetch committed")
        } catch { XCTAssertEqual(error as? ProviderFailure, .busy) }
        XCTAssertEqual(previous.cursor, "old")
        XCTAssertEqual(previous.events.count, 1)
        let calls = await fixture.calls
        XCTAssertTrue(try XCTUnwrap(calls[2].url?.query).contains("timeMin="))
    }

    func testRejectsRedirectsWrongCollectionsCyclesAndUnreadableEvents() async throws {
        for url in ["https://elsewhere.invalid/v1.0/me/calendarView/delta?p=1",
                    "https://graph.microsoft.com/v1.0/me/mail?p=1",
                    "http://graph.microsoft.com/v1.0/me/calendarView/delta?p=1",
                    "https://graph.microsoft.com:443/v1.0/me/calendarView/delta?p=1"] {
            let fixture = try ProviderFixture([(200, ["value": [], "@odata.nextLink": url])])
            do {
                _ = try await fixture.client(.microsoft).fetch(calendar, in: range)
                XCTFail("Unsafe continuation accepted")
            } catch { XCTAssertEqual(error as? ProviderFailure, .incomplete) }
            let calls = await fixture.calls
            XCTAssertEqual(calls.count, 1)
        }
        let loop: Object = ["items": [], "nextPageToken": "loop"]
        for pages in [[loop, loop], [["items": [["id": "no dates"]]]], [["missing": []]]] as [[Object]] {
            let fixture = try ProviderFixture(pages.map { (200, $0) })
            do {
                _ = try await fixture.client(.google).fetch(calendar, in: range)
                XCTFail("Incomplete provider response accepted")
            } catch { XCTAssertEqual(error as? ProviderFailure, .incomplete) }
        }
    }

    func testCreatesReuseIdempotencyKeyAndPreserveExclusiveAllDayEnds() async throws {
        for provider in CalendarProvider.allCases {
            let fixture = try ProviderFixture([(200, rights(provider)), (201, ["id": "new"]),
                                               (200, rights(provider)), (201, ["id": "new"])])
            var draft = try ProviderEventDraft(
                start: ProviderDates.day("2026-06-03"),
                end: ProviderDates.day("2026-06-05")
            )
            draft.title = "Réunion"
            draft.allDay = true
            for _ in 1 ... 2 {
                try await fixture.client(provider).save(draft, in: calendar)
            }
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.httpMethod), ["GET", "POST", "GET", "POST"])
            let first = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(calls[1].httpBody)) as? Object)
            let second = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(calls[3].httpBody)) as? Object)
            let key = provider == .google ? "id" : "transactionId"
            XCTAssertEqual(try XCTUnwrap(first[key] as? String), second[key] as? String)
            let end = try XCTUnwrap(first["end"] as? [String: String])
            XCTAssertEqual(end[provider == .google ? "date" : "dateTime"],
                           provider == .google ? "2026-06-05" : "2026-06-05T00:00:00")
            XCTAssertNil(first["attendees"])
        }
    }

    func testConditionalWritesAreScopedToTheOccurrenceAndPatchOnlyChangedFields() async throws {
        for provider in CalendarProvider.allCases {
            let item = event(provider)
            let fixture = try ProviderFixture([(200, page(provider, [item])), (200, rights(provider)), (200, item),
                                               (200, item), (200, rights(provider)), (200, item), (204, [:])])
            let client = fixture.client(provider)
            let window = try await client.fetch(calendar, in: range)
            var draft = try ProviderEventDraft(XCTUnwrap(window.events["item"]))
            draft.title = "Changed"
            try await client.save(draft, in: calendar)
            try await client.save(draft, in: calendar, deleting: true)
            let calls = await fixture.calls
            for i in [3, 6] {
                XCTAssertEqual(calls[i].value(forHTTPHeaderField: "If-Match"), "\"v1\"")
                XCTAssertEqual(calls[i].url?.lastPathComponent, "item")
            }
            XCTAssertEqual(calls[3].httpMethod, "PATCH")
            XCTAssertEqual(calls[6].httpMethod, "DELETE")
            XCTAssertNil(calls[6].httpBody)
            let body = try XCTUnwrap(JSONSerialization
                .jsonObject(with: XCTUnwrap(calls[3].httpBody)) as? [String: String])
            XCTAssertEqual(body, [provider == .google ? "summary" : "subject": "Changed"])
        }
    }

    func testReadOnlyStaleAndAttendeeEditsNeverSendWrites() async throws {
        for provider in CalendarProvider.allCases {
            for reason in [ProviderFailure.readOnly, .conflict, .meeting, .missingVersion] {
                var initial = event(provider)
                var current = event(provider)
                if reason == .meeting {
                    current["attendees"] = [["displayName": "Guest"]]
                }
                if reason == .missingVersion {
                    initial[provider == .google ? "etag" : "@odata.etag"] = nil
                }
                if reason == .conflict {
                    current = event(provider, version: "\"v2\"")
                }
                let fixture = try ProviderFixture([(200, page(provider, [initial])),
                                                   (200, rights(provider, writable: reason != .readOnly)), (
                                                       200,
                                                       current
                                                   )])
                let client = fixture.client(provider)
                let window = try await client.fetch(calendar, in: range)
                let draft = try ProviderEventDraft(XCTUnwrap(window.events["item"]))
                do {
                    try await client.save(draft, in: calendar, deleting: true)
                    XCTFail("Unsafe write")
                } catch { XCTAssertEqual(error as? ProviderFailure, reason) }
                let calls = await fixture.calls
                XCTAssertTrue(calls.allSatisfy { $0.httpMethod == "GET" })
            }
        }
    }

    func testAllDayConversionsKeepLocalDatesAtDSTAndAcrossMidnight() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var draft = try ProviderEventDraft(start: ProviderDates.instant("2026-03-08T01:30:00-05:00"),
                                           end: ProviderDates.instant("2026-03-09T00:00:00-04:00"))
        draft.setAllDay(true, zone: zone)
        XCTAssertEqual(draft.start, try ProviderDates.day("2026-03-08"))
        XCTAssertEqual(draft.end, try ProviderDates.day("2026-03-09"))
        draft.setAllDay(false, zone: zone)
        XCTAssertEqual(draft.start, try ProviderDates.instant("2026-03-08T09:00:00-04:00"))
        XCTAssertEqual(draft.end, try ProviderDates.instant("2026-03-08T10:00:00-04:00"))
        draft.start = try ProviderDates.instant("2026-11-01T23:30:00-05:00")
        draft.end = try ProviderDates.instant("2026-11-02T01:00:00-05:00")
        draft.setAllDay(true, zone: zone)
        XCTAssertEqual(draft.start, try ProviderDates.day("2026-11-01"))
        XCTAssertEqual(draft.end, try ProviderDates.day("2026-11-03"))
    }
}
