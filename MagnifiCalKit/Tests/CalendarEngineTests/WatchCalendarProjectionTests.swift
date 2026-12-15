@testable import CalendarEngine
import CalendarGeometry
import WatchCalendarCore
import XCTest

@MainActor
final class WatchCalendarProjectionTests: XCTestCase {
    private let now = DeadlineTZ.instant(2026, 11, 15, 12)

    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    private func snapshot(_ engine: CalendarEngine, key: Int? = nil) throws -> WatchCalendarSnapshot {
        let data = try XCTUnwrap(engine.watchProjection(focusing: key, now: now))
        let result = try data.snapshot(senderID: "phone", revision: 1)
        let context = try WatchCalendarWire.context(for: result)
        XCTAssertEqual(try WatchCalendarWire.read(context), .snapshot(result))
        return result
    }

    func testPhoneProjectionContainsJustVisibleCalendarIntervals() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        let timed = TimedEvent(id: "private-id", year: 2026, month: 11, day: 15, startHour: 23,
                               endHour: 26, title: "Harbor https://example.invalid/secret owner@example.invalid",
                               color: "blue")
        let span = BandEvent(id: "trip", year: 2026, month: 11, track: 1, startDay: 14,
                             endDay: 16, title: "Field trip", color: "green")
        _ = engine.createDeadline(year: 2026, month: 11, day: 15, hour: 10, title: "Do not publish",
                                  color: "red", promoteTrack: 2)
        engine.applyRemote(events: [timed], bands: [span], rich: [
            "private-id": RichFields(notes: "secret note", tags: ["secret tag"], promoteTrack: 1),
        ], dailyNotes: ["2026-12-15": "- [ ] secret task"])
        let result = try snapshot(engine)
        XCTAssertEqual(result.days.count, 365)
        XCTAssertEqual(result.events.map(\.title), ["Field trip", "Harbor"])
        let index = WatchCalendarIndex(result)
        XCTAssertEqual(index.slices(on: 20_261_214).count, 1)
        XCTAssertEqual(index.slices(on: 20_261_215).count, 2)
        XCTAssertEqual(index.slices(on: 20_261_216).count, 2)
        XCTAssertTrue(index.slices(on: 20_261_217).isEmpty)
        XCTAssertEqual(result.events.last?.end, DeadlineTZ.instant(2026, 11, 16, 2))
        XCTAssertTrue(result.events.first?.allDay == true)
        let wire = try String(decoding: WatchCalendarWire.encode(result), as: UTF8.self)
        for token in ["secret", "private-id", "example.invalid", "Do not publish"] {
            XCTAssertFalse(wire.contains(token), token)
        }
        engine.applyRemote(deletedIDs: ["private-id"])
        XCTAssertEqual(try snapshot(engine).events.map(\.title), ["Field trip"])
    }

    func testRepeatedHourAndExternalMidnightRowsPreserveExactInstants() throws {
        let engine = CalendarEngine()
        engine.mainTz = "America/New_York"
        let start = DeadlineTZ.instant(2026, 10, 1, 5.5)
        let second = start.addingTimeInterval(3600)
        let next = DeadlineTZ.instant(2026, 10, 2, 6)
        typealias Source = ExternalCalendarSnapshot
        let source = Source(provider: .microsoft, accountID: "private-account", calendarID: "private-calendar",
                            title: "private-source", receivedAt: now, from: start.addingTimeInterval(-86400), to: next,
                            events: [
                                .init(id: Source.opaqueID("first"), title: "Review", start: start, end: second),
                                .init(id: Source.opaqueID("second"), title: "Review", start: second, end: next,
                                      location: "confidential"),
                            ])
        engine.syncMonitor.externalSnapshots = [source]
        engine.refreshExternalDisplay()
        let result = try snapshot(engine, key: 20_261_101)
        XCTAssertEqual(result.events.map(\.start), [start, second])
        XCTAssertEqual(result.events.map(\.end), [second, next])
        XCTAssertEqual(Set(result.events.map(\.id)).count, 2)
        let wire = try String(decoding: WatchCalendarWire.encode(result), as: UTF8.self)
        XCTAssertFalse(wire.contains("private-"))
        XCTAssertFalse(wire.contains("confidential"))
        XCTAssertFalse(wire.contains(Source.opaqueID("second")))
        engine.syncMonitor.externalSnapshots = []
        engine.refreshExternalDisplay()
        XCTAssertTrue(try snapshot(engine, key: 20_261_101).events.isEmpty)
    }

    func testLocalMeetingAnchoredToSecondOneThirtyDoesNotMoveBackAnHour() throws {
        let engine = CalendarEngine()
        engine.mainTz = "America/New_York"
        let base = TimedEvent(id: "london", year: 2026, month: 10, day: 1, startHour: 6.5,
                              endHour: 7, title: "Team call", color: "blue", anchorTz: "Europe/London")
        engine.applyRemote(events: [base])
        let result = try snapshot(engine, key: 20_261_101)
        XCTAssertEqual(result.events.first?.start, DeadlineTZ.instant(2026, 10, 1, 6.5))
        XCTAssertEqual(result.events.first?.end, DeadlineTZ.instant(2026, 10, 1, 7))
    }

    func testOneAllDayOccurrenceAcrossNewYearKeepsOneIdentity() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        let span = BandEvent(id: "trip", year: 2026, month: 11, track: 2, startDay: 31,
                             endDay: 33, title: "Field trip", color: "green")
        engine.applyRemote(bands: [span])
        let result = try snapshot(engine, key: 20_270_101)
        XCTAssertEqual(result.events.count, 1)
        XCTAssertEqual(result.events.first?.start, DeadlineTZ.instant(2026, 11, 31, 0))
        XCTAssertEqual(result.events.first?.end, DeadlineTZ.instant(2027, 0, 3, 0))
    }

    func testLeapYearRecurringSpanAndYearTransition() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        let seed = BandEvent(id: "weekend", year: 2026, month: 11, track: 1, startDay: 31, endDay: 33,
                             title: "Trip", color: "green")
        let night = TimedEvent(id: "walk", year: 2027, month: 11, day: 31, startHour: 23, endHour: 25,
                               title: "Night ferry", color: "red")
        engine.applyRemote(events: [night], bands: [seed],
                           rich: ["weekend": RichFields(repeatJSON: #"{"kind":"yearly","n":1}"#)])
        let result = try snapshot(engine, key: 20_280_101)
        XCTAssertEqual(result.events.count, 2)
        let index = WatchCalendarIndex(result)
        XCTAssertEqual(index.slices(on: 20_271_231).count, 2)
        XCTAssertEqual(index.slices(on: 20_280_101).count, 2)
        XCTAssertEqual(index.slices(on: 20_280_102).count, 1)
        XCTAssertEqual(index.slices(on: 20_280_103).count, 0)
        XCTAssertTrue(result.days.contains { $0.date == 20_280_229 })
        XCTAssertEqual(result.events.first?.end, DeadlineTZ.instant(2028, 0, 3, 0))
    }

    func testUnverifiedAccountsAndTransientPreviewCannotPublish() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        let before = engine.watchCalendarChange
        engine.setColorPreview("sample", "blue")
        XCTAssertNil(engine.watchProjection(now: now))
        engine.clearColorPreview()
        XCTAssertNotNil(engine.watchProjection(now: now))
        for account in [CalendarAccount.signedOut, .differentAccount] {
            engine.syncMonitor.account = account
            XCTAssertEqual(engine.watchCalendarChange.access, .clear)
            XCTAssertNil(engine.watchProjection(now: now))
        }
        for account in [CalendarAccount.resolving, .unavailable] {
            engine.syncMonitor.account = account
            XCTAssertEqual(engine.watchCalendarChange.access, .wait)
            XCTAssertNil(engine.watchProjection(now: now))
        }
        engine.syncMonitor.account = .connected("second")
        XCTAssertNotEqual(engine.watchCalendarChange, before)
        let result = try snapshot(engine)
        XCTAssertTrue(result.days.allSatisfy { $0.checkedAt == nil })
        XCTAssertFalse(WatchCalendarIndex(result).showsCurrentTime(on: 20_261_215, now: now, reachable: true))
    }

    func testCoverageUsesTheOldestCompleteSourceWindowPerDay() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        let from = DeadlineTZ.instant(2026, 11, 14, 0)
        let end = DeadlineTZ.instant(2026, 11, 18, 0)
        let old = now.addingTimeInterval(-7100)
        var source = ExternalCalendarSnapshot(provider: .google, accountID: "a", calendarID: "b", title: "Bridge",
                                              receivedAt: now, from: from, to: end, events: [])
        source.refreshWindows = [.init(from: from, to: now, refreshed: old),
                                 .init(from: now, to: now.addingTimeInterval(64000), refreshed: now),
                                 .init(from: now.addingTimeInterval(79000), to: end, refreshed: now)]
        let seed = try XCTUnwrap(engine.watchProjection(now: now))
        let copy = WatchCalendarProjection(change: seed.change, clock: seed.clock, center: seed.center,
                                           horizon: seed.horizon, now: now, checkedAt: now, timed: [], bands: [],
                                           sources: [source], localEvents: [])
        let result = try copy.snapshot(senderID: "phone", revision: 2)
        func check(_ key: Int) -> Date? {
            result.days.first { $0.date == key }?.checkedAt
        }
        XCTAssertNil(check(20_261_213))
        XCTAssertEqual(check(20_261_215), old)
        XCTAssertNil(check(20_261_216))
        XCTAssertEqual(check(20_261_217), now)
        XCTAssertNil(check(20_261_218))
    }

    func testContextDropsWholeDetailWindowsBeforeAnySingleEvent() throws {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        engine.items.events = (0 ..< 510).map {
            TimedEvent(id: "busy-\($0)", year: 2026, month: 11, day: 15, startHour: 11, endHour: 12,
                       title: "Design review \($0)", color: "yellow")
        }
        let result = try snapshot(engine)
        let focus = try XCTUnwrap(result.days.first { $0.date == 20_261_215 })
        XCTAssertFalse(focus.hasDetails)
        XCTAssertGreaterThan(focus.activity, 0)
        XCTAssertTrue(result.events.isEmpty)
        XCTAssertLessThanOrEqual(try WatchCalendarWire.encode(result).count, WatchCalendarWire.maxPayloadBytes)
    }
}
