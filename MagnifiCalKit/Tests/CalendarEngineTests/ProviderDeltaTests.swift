@testable import CalendarEngine
import Foundation
import XCTest

extension ProviderClientTests {
    private func continuedPage(_ provider: CalendarProvider, _ items: [Object]) -> Object {
        var result = page(provider, items)
        if provider == .google {
            result["nextPageToken"] = "part2"
        } else {
            result["@odata.nextLink"] = graphRoot + "$skiptoken=part2"
        }
        return result
    }

    private func cancellation(_ provider: CalendarProvider, id: String) -> Object {
        provider == .google ? ["id": id, "status": "cancelled"] : ["id": id, "@removed": ["reason": "deleted"]]
    }

    func testExpiredGraphTokenOnLaterPageRestartsTheEntireBoundedRead() async throws {
        let p = CalendarProvider.microsoft
        let fixture = try ProviderFixture([
            (200, finalPage(p, [event(p)])),
            (200, continuedPage(p, [cancellation(p, id: "item")])),
            (400, ["error": ["code": "SyncStateNotFound"]]),
            (200, finalPage(p, [event(p), event(p, id: "new")])),
            (400, ["error": ["code": "BadRequest"]]),
        ])
        let client = fixture.client(p)
        let previous = try await client.fetch(calendar, in: range)
        let next = try await client.fetch(calendar, in: range, previous: previous)
        XCTAssertEqual(Set(next.events.keys), ["item", "new"])
        do {
            _ = try await client.fetch(calendar, in: range, previous: next)
            XCTFail("An unrelated client error was silently retried")
        } catch { XCTAssertEqual(error as? ProviderFailure, .invalidResponse) }
        let calls = await fixture.calls
        XCTAssertEqual(calls.count, 5)
        XCTAssertTrue(try XCTUnwrap(calls[3].url?.query).contains("startDateTime="))
    }

    func testConflictingReplaysAcrossDeltaPagesUseFreshBoundedStateInEitherOrder() async throws {
        for p in CalendarProvider.allCases {
            let original = event(p)
            var update = event(p, version: "\"next\"")
            update[p == .google ? "summary" : "subject"] = "Retitled"
            for conflict in [original, cancellation(p, id: "item")] {
                for (first, second) in [(update, conflict), (conflict, update)] {
                    let fixture = try ProviderFixture([
                        (200, finalPage(p, [original])),
                        (200, continuedPage(p, [first])),
                        (200, finalPage(p, [second])),
                        (200, finalPage(p, [update])),
                    ])
                    let client = fixture.client(p)
                    let previous = try await client.fetch(calendar, in: range)
                    let next = try await client.fetch(calendar, in: range, previous: previous)
                    XCTAssertEqual(next.events["item"]?.row.title, "Retitled")
                    let calls = await fixture.calls
                    XCTAssertEqual(calls.count, 4)
                    XCTAssertTrue(try XCTUnwrap(calls.last?.url?.query)
                        .contains(p == .google ? "timeMin=" : "startDateTime="))
                }
            }
        }
    }

    func testRecurringCancellationWithReplacedIDCannotLeaveGhostOrEraseNewOccurrence() async throws {
        for p in CalendarProvider.allCases {
            let identity: Object = p == .google
                ? ["recurringEventId": "series", "originalStartTime": ["dateTime": "2026-03-08T01:30:00-05:00"]]
                : ["seriesMasterId": "series", "originalStart": "2026-03-08T06:30:00Z"]
            let active = event(p, id: "replacement").merging(identity) { _, slot in slot }
            var deleted = identity
            deleted["id"] = "another-id"
            if p == .google {
                deleted["status"] = "cancelled"
            } else {
                deleted["isCancelled"] = true
            }
            for refreshed in [[], [active]] {
                let fixture = try ProviderFixture([
                    (200, finalPage(p, [active])),
                    (200, finalPage(p, [deleted])),
                    (200, finalPage(p, refreshed)),
                ])
                let client = fixture.client(p)
                let previous = try await client.fetch(calendar, in: range)
                let next = try await client.fetch(calendar, in: range, previous: previous)
                XCTAssertEqual(next.events.count, refreshed.count)
                let calls = await fixture.calls
                XCTAssertEqual(calls.count, 3)
            }
        }
    }

    func testIncompleteOrContradictoryFullPagesDoNotCommit() async throws {
        for p in CalendarProvider.allCases {
            let first = event(p)
            var conflicting = event(p, version: "\"other\"")
            conflicting[p == .google ? "summary" : "subject"] = "Conflicting data"
            let missing: Object = p == .google ? ["nextSyncToken": "empty?"] :
                finalPage(p, [["id": "item", "@removed": ["reason": "unknown"]]])
            for pages in [[missing], [continuedPage(p, [first]), finalPage(p, [conflicting])]] {
                let fixture = try ProviderFixture(pages.map { (200, $0) })
                do {
                    _ = try await fixture.client(p).fetch(calendar, in: range)
                    XCTFail("An incomplete or ambiguous full response was accepted")
                } catch { XCTAssertEqual(error as? ProviderFailure, .incomplete) }
            }
        }
    }

    func testOlderEventRevisionCannotRollBackOrMoveAnExistingRowOutOfRange() async throws {
        for p in CalendarProvider.allCases {
            let stamp = p == .google ? "updated" : "lastModifiedDateTime"
            var current = event(p, version: "\"newer\"")
            current[stamp] = "2026-03-08T12:00:00Z"
            var older = event(p, version: "\"older\"")
            older[stamp] = "2026-03-08T11:30:00Z"
            older["start"] = ["dateTime": "2025-04-08T12:30:00Z"]
            older["end"] = ["dateTime": "2025-04-08T13:30:00Z"]
            let fixture = try ProviderFixture([
                (200, finalPage(p, [current])),
                (200, finalPage(p, [older])),
                (200, finalPage(p, [current])),
            ])
            let client = fixture.client(p)
            let previous = try await client.fetch(calendar, in: range)
            let next = try await client.fetch(calendar, in: range, previous: previous)
            XCTAssertEqual(next.events["item"]?.row, previous.events["item"]?.row)
            let calls = await fixture.calls
            XCTAssertEqual(calls.count, 3)
        }
    }
}

extension ProviderClientTests {
    func testSparseDeltaCannotAdvanceTheCursorWithoutACompleteRead() async throws {
        for p in CalendarProvider.allCases {
            let original = event(p)
            var complete = event(p, version: "\"updated\"")
            complete[p == .google ? "summary" : "subject"] = "Updated"
            var partial = complete
            partial["end"] = nil
            var unversioned = complete
            unversioned[p == .google ? "etag" : "@odata.etag"] = nil
            unversioned["location"] = nil
            for change in [partial, unversioned] {
                let fixture = try ProviderFixture([
                    (200, finalPage(p, [original])),
                    (200, finalPage(p, [change])),
                    (200, finalPage(p, [complete])),
                ])
                let client = fixture.client(p)
                let previous = try await client.fetch(calendar, in: range)
                let next = try await client.fetch(calendar, in: range, previous: previous)
                XCTAssertEqual(next.events["item"]?.row.location, "Library")
                XCTAssertEqual(next.events["item"]?.row.title, "Updated")
                XCTAssertEqual(next.events["item"]?.version, "\"updated\"")
                let calls = await fixture.calls
                XCTAssertEqual(calls.count, 3)
            }
        }
    }

    func testReplacementAndOldCancellationAcrossPagesAreOrderIndependent() async throws {
        for p in CalendarProvider.allCases {
            let identity: Object = p == .google
                ? ["recurringEventId": "series", "originalStartTime": ["date": "2026-03-08"]]
                : ["seriesMasterId": "series", "originalStart": "2026-03-08T06:30:00Z"]
            var first = event(p, id: "original").merging(identity) { _, slot in slot }
            if p == .google {
                first["start"] = ["date": "2026-03-08"]
                first["end"] = ["date": "2026-03-09"]
            }
            var replacement = first
            replacement["id"] = "moved"
            replacement["start"] = p == .google ? ["date": "2026-04-01"] : ["dateTime": "2026-04-01T08:00:00Z"]
            replacement["end"] = p == .google ? ["date": "2026-04-02"] : ["dateTime": "2026-04-01T10:00:00Z"]
            let old = cancellation(p, id: "original").merging(identity) { _, slot in slot }
            for (one, two) in [(old, replacement), (replacement, old)] {
                let fixture = try ProviderFixture([
                    (200, finalPage(p, [first])),
                    (200, continuedPage(p, [one])),
                    (200, finalPage(p, [two])),
                ])
                let client = fixture.client(p)
                let previous = try await client.fetch(calendar, in: range)
                let next = try await client.fetch(calendar, in: range, previous: previous)
                XCTAssertEqual(next.events.count, 1)
                XCTAssertEqual(next.events["moved"]?.row.boxID, previous.events["original"]?.row.boxID)
                XCTAssertNotEqual(next.events["moved"]?.row.start, previous.events["original"]?.row.start)
                let calls = await fixture.calls
                XCTAssertEqual(calls.count, 3)
            }
        }
    }

    func testAmbiguousDeltaRecoveryStopsAfterOneFullReadAndKeepsThePreviousWindow() async throws {
        for p in CalendarProvider.allCases {
            let initial = event(p)
            let deleted = cancellation(p, id: "item")
            let fixture = try ProviderFixture([
                (200, finalPage(p, [initial])),
                (200, continuedPage(p, [deleted])),
                (200, finalPage(p, [initial])),
                (200, continuedPage(p, [initial])),
                (200, finalPage(p, [deleted])),
            ])
            let client = fixture.client(p)
            let previous = try await client.fetch(calendar, in: range)
            do {
                _ = try await client.fetch(calendar, in: range, previous: previous)
                XCTFail("Ambiguous replacement committed")
            } catch { XCTAssertEqual(error as? ProviderFailure, .incomplete) }
            let calls = await fixture.calls
            XCTAssertEqual(calls.count, 5)
            XCTAssertEqual(previous.events["item"]?.row.title, "Studio")
        }
    }
}

extension ProviderClientTests {
    func testMovedExceptionWinsAgainstItsOriginalAcrossCompletePagesInEitherOrder() async throws {
        for p in CalendarProvider.allCases {
            let identity: Object = p == .google
                ? ["recurringEventId": "series", "originalStartTime": ["dateTime": "2026-03-08T06:30:00Z"]]
                : ["seriesMasterId": "series", "originalStart": "2026-03-08T06:30:00Z"]
            let original = event(p, id: "original").merging(identity) { _, slot in slot }
            var moved = original
            moved["id"] = "moved"
            moved["start"] = ["dateTime": "2026-03-19T09:30:00Z"]
            moved["end"] = ["dateTime": "2026-03-19T10:30:00Z"]
            for (one, two) in [(original, moved), (moved, original)] {
                let fixture = try ProviderFixture([
                    (200, continuedPage(p, [one])),
                    (200, finalPage(p, [two])),
                ])
                let window = try await fixture.client(p).fetch(calendar, in: range)
                XCTAssertEqual(Array(window.events.keys), ["moved"])
            }
        }
    }

    func testOldOriginalSlotReplayCannotRollBackANewerMovedException() async throws {
        for p in CalendarProvider.allCases {
            let identity: Object = p == .google
                ? ["recurringEventId": "series", "originalStartTime": ["dateTime": "2026-03-08T06:30:00Z"]]
                : ["seriesMasterId": "series", "originalStart": "2026-03-08T06:30:00Z"]
            let stamp = p == .google ? "updated" : "lastModifiedDateTime"
            var original = event(p, id: "original").merging(identity) { _, slot in slot }
            original[stamp] = "2026-03-01T06:30:00Z"
            var moved = original
            moved["id"] = "moved"
            moved[stamp] = "2026-03-02T06:30:00Z"
            moved["start"] = ["dateTime": "2026-03-19T09:30:00Z"]
            moved["end"] = ["dateTime": "2026-03-19T10:30:00Z"]
            let fixture = try ProviderFixture([
                (200, finalPage(p, [moved])),
                (200, finalPage(p, [original])),
                (200, finalPage(p, [moved])),
            ])
            let client = fixture.client(p)
            let previous = try await client.fetch(calendar, in: range)
            let next = try await client.fetch(calendar, in: range, previous: previous)
            XCTAssertEqual(Array(next.events.keys), ["moved"])
        }
    }
}

extension ProviderClientTests {
    func testAnOlderCancellationCannotRemoveARestoredEvent() async throws {
        for p in CalendarProvider.allCases {
            let stamp = p == .google ? "updated" : "lastModifiedDateTime"
            var active = event(p)
            active[stamp] = "2026-03-08T12:00:00Z"
            var cancelled = cancellation(p, id: "item")
            cancelled[stamp] = "2026-03-08T11:30:00Z"
            let fixture = try ProviderFixture([
                (200, finalPage(p, [active])),
                (200, finalPage(p, [cancelled])),
                (200, finalPage(p, [active])),
            ])
            let client = fixture.client(p)
            let previous = try await client.fetch(calendar, in: range)
            let next = try await client.fetch(calendar, in: range, previous: previous)
            XCTAssertEqual(next.events["item"]?.row, previous.events["item"]?.row)
            let calls = await fixture.calls
            XCTAssertEqual(calls.count, 3)
        }
    }

    func testExpiredCursorCannotInstallOlderReplacementWithDifferentWriteID() async throws {
        for p in CalendarProvider.allCases {
            let identity: Object = p == .google
                ? ["recurringEventId": "series", "originalStartTime": ["dateTime": "2026-03-08T06:30:00Z"]]
                : ["seriesMasterId": "series", "originalStart": "2026-03-08T06:30:00Z"]
            let stamp = p == .google ? "updated" : "lastModifiedDateTime"
            var latest = event(p, id: "latest").merging(identity) { _, slot in slot }
            latest[stamp] = "2026-03-08T12:00:00Z"
            var older = latest
            older["id"] = "older"
            older[stamp] = "2026-03-08T11:30:00Z"
            older[p == .google ? "summary" : "subject"] = "Old title"
            let fixture = try ProviderFixture([
                (200, finalPage(p, [latest])),
                (410, [:]),
                (200, finalPage(p, [older])),
            ])
            let client = fixture.client(p)
            let previous = try await client.fetch(calendar, in: range)
            do {
                _ = try await client.fetch(calendar, in: range, previous: previous)
                XCTFail("A full refresh installed an older exception under a different ID")
            } catch { XCTAssertEqual(error as? ProviderFailure, .incomplete) }
            XCTAssertEqual(previous.events["latest"]?.row.title, "Studio")
        }
    }
}
