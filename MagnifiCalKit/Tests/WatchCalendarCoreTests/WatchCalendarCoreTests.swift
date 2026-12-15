import Foundation
import XCTest
import WatchCalendarCore

final class WatchCalendarCoreTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }
    private var now: Date { cal.watchDate(20261215)!.addingTimeInterval(10 * 3600 + 18 * 60) }
    private var current: WatchCalendarEvent {
        WatchCalendarEvent(id: "a", title: "Studio review", start: now.addingTimeInterval(-1080),
                           end: now.addingTimeInterval(720), color: 1)
    }
    private func day(_ key: Int = 20261215, _ activity: Int = 1, details: Bool = true,
                     checked: Bool = true) -> WatchCalendarDay {
        WatchCalendarDay(date: key, activity: activity, hasDetails: details, checkedAt: checked ? now : nil)
    }
    private func snapshot(_ events: [WatchCalendarEvent]? = nil, days: [WatchCalendarDay]? = nil,
                          revision: UInt64 = 1, sender: String = "dev-phone") -> WatchCalendarSnapshot {
        WatchCalendarSnapshot(senderID: sender, scopeID: "cal", revision: revision, generatedAt: now,
                              timeZoneID: cal.timeZone.identifier, days: days ?? [day()], events: events ?? [current])
    }

    func testMarkerRequiresKnownCurrentOccurrenceAndHalfOpenTime() {
        let index = WatchCalendarIndex(snapshot())
        XCTAssertTrue(index.isActive(current, on: 20261215, now: now, reachable: true))
        XCTAssertFalse(index.isActive(current, on: 20261215, now: current.end, reachable: true))
        XCTAssertFalse(index.isActive(current, on: 20261215, now: now, reachable: false))
        XCTAssertFalse(index.isActive(current, on: 20261214, now: now, reachable: true))
        let cancelled = WatchCalendarIndex(snapshot([], days: [day(20261215, 0)], revision: 2))
        XCTAssertFalse(cancelled.isActive(current, on: 20261215, now: now, reachable: true))
        XCTAssertTrue(cancelled.showsCurrentTime(on: 20261215, now: now, reachable: true))
    }

    func testSummaryDoesNotImplyTimedCoverageOrAuthoritativeFreeTime() {
        let index = WatchCalendarIndex(snapshot([], days: [
            day(20261215, 0, details: false), day(20261216, 0, checked: false), day(20261217, 0), day(20261218, 1)
        ]))
        func status(_ keys: [Int], _ details: Bool, _ delay: Double = 0) -> WatchCalendarCoverage {
            index.coverage(on: keys, details: details, now: now.addingTimeInterval(delay), reachable: true)
        }
        XCTAssertEqual(status([20261215], false), .recent)
        XCTAssertEqual(status([20261215], true), .timesUnavailable)
        XCTAssertEqual(status([20261216], false), .partial)
        XCTAssertEqual(status([20261217], true), .recent)
        XCTAssertEqual(status([20261218], true), .partial)
        XCTAssertEqual(status([20261217], true, 3600), .saved(now))
        XCTAssertEqual(status([20261216, 20261217], true, 3600), .partial)
        XCTAssertEqual(status([20261217, 20261219], false), .partial)
        XCTAssertEqual(status([20261217], false, WatchCalendarIndex.retainFor), .unavailable)
    }

    func testReceiptAndRegenerationNeverRefreshStaleSource() {
        let old = now.addingTimeInterval(-3700)
        let record = WatchCalendarDay(date: 20261215, activity: 1, hasDetails: true, checkedAt: old)
        let index = WatchCalendarIndex(snapshot(days: [record]))
        XCTAssertEqual(index.coverage(on: [20261215], details: true, now: now, reachable: true), .saved(old))
        XCTAssertFalse(index.showsCurrentTime(on: 20261215, now: now, reachable: true))
    }

    func testMidnightAndSimultaneousLanes() {
        let start = cal.watchDate(20261215)!
        func event(_ id: String, _ a: Double, _ b: Double, allDay: Bool = false) -> WatchCalendarEvent {
            WatchCalendarEvent(id: id, title: "Same name", start: start.addingTimeInterval(a),
                               end: start.addingTimeInterval(b), color: 3, allDay: allDay)
        }
        let index = WatchCalendarIndex(snapshot([
            event("span", -86400, 86400, allDay: true), event("old", -120, 0),
            event("overnight", -3600, 120), event("overlap", 60, 180), event("new", 180, 240)
        ], days: [day(20261214), day(), day(20261216, 0)]))
        let items = index.slices(on: 20261215)
        XCTAssertEqual(items.map(\.event.id), ["span", "overnight", "overlap", "new"])
        XCTAssertEqual(items.map(\.laneCount), [1, 2, 2, 1])
        XCTAssertEqual(items.map(\.lane), [0, 0, 1, 0])
        XCTAssertEqual(items[1].start, start)
        XCTAssertTrue(index.slices(on: 20261216).isEmpty)
        XCTAssertFalse(index.isActive(items[0].event, on: 20261215, now: now, reachable: true))
    }

    func testResetAndReplacementRejectLateContextsAfterRelaunch() throws {
        var cache = WatchCalendarCache(channel: .development)
        let first = try WatchCalendarWire.context(for: snapshot())
        XCTAssertTrue(try cache.receive(first, now: now))
        XCTAssertFalse(try cache.receive(first, now: now))
        XCTAssertTrue(try cache.receive(WatchCalendarWire.reset(senderID: "dev-phone", revision: 2), now: now))
        XCTAssertNil(cache.index)
        cache = try WatchCalendarCache(restoring: cache.encoded(), now: now, channel: .development)
        XCTAssertFalse(try cache.receive(first, now: now))
        XCTAssertTrue(try cache.receive(WatchCalendarWire.context(for: snapshot(sender: "dev-other")), now: now))
        XCTAssertFalse(try cache.receive(WatchCalendarWire.reset(senderID: "dev-phone", revision: 10), now: now))
        XCTAssertNotNil(cache.index)
        XCTAssertTrue(cache.expire(at: now.addingTimeInterval(WatchCalendarIndex.retainFor)))
        XCTAssertNil(cache.index)
    }

    func testDevelopmentAndDistributionContextsNeverCross() throws {
        let development = WatchCalendarChannel.development
        let distribution = WatchCalendarChannel.distribution
        XCTAssertNotEqual(development.cacheDirectory, distribution.cacheDirectory)
        var testCache = WatchCalendarCache(channel: development)
        var liveCache = WatchCalendarCache(channel: distribution)
        let dev = try WatchCalendarWire.context(for: snapshot())
        let prod = try WatchCalendarWire.context(for: snapshot(sender: "prod-phone"))
        XCTAssertTrue(try testCache.receive(dev, now: now))
        XCTAssertTrue(try liveCache.receive(prod, now: now))
        XCTAssertThrowsError(try testCache.receive(prod, now: now))
        XCTAssertThrowsError(try liveCache.receive(dev, now: now))
        XCTAssertThrowsError(try liveCache.receive(WatchCalendarWire.reset(senderID: "dev-phone", revision: 4), now: now))
        XCTAssertThrowsError(try WatchCalendarCache(restoring: testCache.encoded(), now: now, channel: distribution))
        XCTAssertThrowsError(try WatchCalendarCache(restoring: liveCache.encoded(), now: now, channel: development))
        XCTAssertEqual(testCache.index?.snapshot.senderID, "dev-phone")
        XCTAssertEqual(liveCache.index?.snapshot.senderID, "prod-phone")
    }

    func testInvalidEnvelopeCannotDisplaceGoodCopy() throws {
        var cache = WatchCalendarCache(channel: .development)
        let good = try WatchCalendarWire.context(for: snapshot())
        try cache.receive(good, now: now)
        var invalid = good
        invalid[WatchCalendarWire.revisionKey] = UInt64(2)
        XCTAssertThrowsError(try cache.receive(invalid, now: now))
        XCTAssertEqual(cache.index?.snapshot, snapshot())
        XCTAssertThrowsError(try WatchCalendarWire.context(for: snapshot(days: [day(20260230)])))
        XCTAssertThrowsError(try WatchCalendarWire.context(for: snapshot(days: [day(), day()])))
        XCTAssertThrowsError(try WatchCalendarWire.context(for: snapshot([current, current])))
        XCTAssertThrowsError(try WatchCalendarWire.decode(Data(count: WatchCalendarWire.maxPayloadBytes + 1)))
    }

    func testLeapDayAndCalendarZoneRollover() {
        let start = cal.watchDate(20240229)!
        var focus = WatchCalendarFocus(now: start)
        focus.move(1, by: .year, in: cal)
        XCTAssertEqual(cal.watchDateKey(focus.instant), 20250228)
        let midnight = cal.watchDate(20270101)!
        var today = WatchCalendarFocus(now: midnight.addingTimeInterval(-1))
        today.update(now: midnight)
        XCTAssertEqual(cal.watchDateKey(today.instant), 20270101)
        focus.update(now: midnight)
        XCTAssertEqual(cal.watchDateKey(focus.instant), 20250228)
        XCTAssertNil(cal.watchDate(20260229))
    }

    func testDSTAndZoomBounds() throws {
        for (key, hours) in [(20260308, 23), (20261101, 25)] {
            let start = try XCTUnwrap(cal.watchDate(key))
            let day = try XCTUnwrap(cal.dateInterval(of: .day, for: start))
            XCTAssertEqual(day.duration, Double(hours * 3600))
            var focus = WatchCalendarFocus(now: start)
            focus.pan(seconds: 26 * 3600, in: cal)
            XCTAssertEqual(cal.watchDateKey(focus.instant), key)
            XCTAssertEqual(WatchCalendarFocus.visibleHours(on: day, focus: focus.instant, count: 4).end, day.end)
        }
        let repeatDay = try XCTUnwrap(cal.watchDate(20261101))
        var focus = WatchCalendarFocus(now: repeatDay.addingTimeInterval(5400))
        let first = focus.instant
        focus.pan(seconds: 3600, in: cal)
        XCTAssertEqual(cal.component(.hour, from: first), cal.component(.hour, from: focus.instant))
        XCTAssertNotEqual(cal.timeZone.secondsFromGMT(for: first), cal.timeZone.secondsFromGMT(for: focus.instant))
        XCTAssertEqual(WatchCalendarFocus.scale(at: -1), .year)
        XCTAssertEqual(WatchCalendarFocus.scale(at: 1.4), .month)
        XCTAssertEqual(WatchCalendarFocus.scale(at: 1.6), .week)
        XCTAssertEqual(WatchCalendarFocus.scale(at: 8), .day)
        XCTAssertEqual(WatchCalendarFocus.scale(at: .nan), .day)
    }

    func testCompactTimelineFavorsUpcomingEventsAndPansContinuously() {
        let day = DateInterval(start: now, duration: 86400)
        let at = now.addingTimeInterval(10 * 3600 + 18 * 60)
        func range(_ date: Date) -> DateInterval {
            WatchCalendarFocus.visibleHours(on: day, focus: date, count: 4, elapsedFraction: 0.075)
        }
        XCTAssertEqual(range(at).start, now.addingTimeInterval(10 * 3600))
        XCTAssertEqual(range(at).end, now.addingTimeInterval(14 * 3600))
        XCTAssertEqual(range(at.addingTimeInterval(34)).start.timeIntervalSince(range(at).start), 34)
        XCTAssertEqual(range(day.start).start, day.start)
        XCTAssertEqual(range(day.end).end, day.end)
    }
}
