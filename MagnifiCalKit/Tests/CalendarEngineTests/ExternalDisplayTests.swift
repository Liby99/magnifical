@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class ExternalDisplayTests: XCTestCase {
    private typealias Snapshot = ExternalCalendarSnapshot
    private typealias Event = Snapshot.Event

    func testNewYorkBoundariesAreHalfOpenAndUseActualClockOffsets() {
        let zone = "America/New_York"
        let spring = DeadlineTZ.instant(2026, 2, 8, 0)
        let fall = DeadlineTZ.instant(2026, 10, 1, 0)
        var rows = ExternalDisplayRows()
        func add(_ id: String, _ day: Date, _ a: Double, _ b: Double) {
            rows.append(Event(id: id, title: id, start: day.addingTimeInterval(a * 3600),
                              end: day.addingTimeInterval(b * 3600)), zone: zone)
        }
        add("spring", spring, 6.5, 7.5) // 01:30 EST to 03:30 EDT
        add("exact", spring, 27, 28) // midnight at +28h UTC on the short day
        add("long", fall, 4, 30) // midnight at +29h UTC on the long day
        add("repeated", fall, 5.75, 6.25)
        add("first", fall, 5.25, 5.5)
        add("second", fall, 6.25, 6.5)
        add("zero", fall, 2, 2)
        add("backwards", fall, 2, 1)
        XCTAssertEqual(rows.timed.map(\.id), [
            "external-spring", "external-exact", "external-long", "external-long-2026-11-2",
            "external-repeated", "external-first", "external-second",
        ])
        XCTAssertEqual(rows.timed.map(\.day), [8, 8, 1, 2, 1, 1, 1])
        XCTAssertEqual(rows.timed.map(\.startHour), [1.5, 23, 0, 0, 1.75, 1.25, 1.25])
        XCTAssertEqual(rows.timed.map(\.endHour), [3.5, 24, 24, 1, 2.25, 1.5, 1.5])
        XCTAssertTrue(rows.timed.allSatisfy { $0.anchorTz == zone })
    }

    func testProjectionMatchesFoundationAcrossZoneChangesAndPartialSeconds() throws {
        // Date-line jump, absent midnight, half-hour DST, fall-back, and pre-2001
        // dates. Reuse the same projection so a stale day cache would be visible.
        let cases: [(String, Date)] = [
            ("Pacific/Kwajalein", DeadlineTZ.instant(1969, 8, 30, 13)),
            ("Pacific/Apia", DeadlineTZ.instant(2011, 11, 30, 10)),
            ("America/New_York", DeadlineTZ.instant(2026, 2, 8, 7)),
            ("America/Sao_Paulo", DeadlineTZ.instant(2018, 10, 4, 3)),
            ("Australia/Lord_Howe", DeadlineTZ.instant(2026, 3, 4, 15)),
            ("America/New_York", DeadlineTZ.instant(2026, 10, 1, 6)),
            ("Asia/Kathmandu", DeadlineTZ.instant(1999, 11, 31, 18.25)),
            ("UTC", Date(timeIntervalSinceReferenceDate: 0)),
            ("AOE", Date(timeIntervalSinceReferenceDate: 0)),
            ("auto", Date(timeIntervalSinceReferenceDate: 0)),
            ("invalid", Date(timeIntervalSinceReferenceDate: 0)),
        ]
        var rows = ExternalDisplayRows()
        for (zone, pivot) in cases {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: DeadlineTZ.iana(zone)) ?? .gmt
            func hour(_ instant: Date) -> Double {
                let c = calendar.dateComponents([.hour, .minute, .second], from: instant)
                return Double(c.hour!) + Double(c.minute!) / 60 + Double(c.second!) / 3600
            }
            let offsets = [0, 1, -1, 0.25, -0.5, -0.001, 125.99, -1321, -3600, 4825, -86400, 86417]
            // Exercise the first lookup for a date and reuse it both before
            // and after crossing a boundary, including exact midnight.
            let durations: [Double] = [600, 100_123, 2143.75, 86400, 1, 3600]
            for (i, duration) in durations.enumerated() {
                for (j, offset) in offsets.enumerated() {
                    let start = pivot.addingTimeInterval(offset)
                    let end = start.addingTimeInterval(duration)
                    let event = Event(id: "\(zone)-\(i)-\(j)", title: "Timing", start: start, end: end, color: "blue")
                    var index = rows.timed.count
                    rows.append(event, zone: zone)
                    var date = start
                    while date < end {
                        let fields = calendar.dateComponents([.year, .month, .day], from: date)
                        let midnight = try XCTUnwrap(calendar.dateInterval(of: .day, for: date)?.end)
                        guard midnight > date else { return XCTFail("No next boundary for \(date) in \(zone)") }
                        let next = min(midnight, end)
                        let y = try XCTUnwrap(fields.year), m = try XCTUnwrap(fields.month),
                            d = try XCTUnwrap(fields.day)
                        let from = hour(date), to = next == midnight ? 24 : hour(next)
                        let until = to > from ? to : min(24, from + next.timeIntervalSince(date) / 3600)
                        let id = event.boxID + (date == start ? "" : "-\(y)-\(m)-\(d)")
                        let expected = TimedEvent(
                            id: id,
                            year: y,
                            month: m - 1,
                            day: d,
                            startHour: from,
                            endHour: until,
                            title: event.title,
                            color: event.color,
                            anchorTz: DeadlineTZ.concrete(zone)
                        )
                        guard index < rows.timed.count else { return XCTFail("Missing \(id)") }
                        XCTAssertEqual(rows.timed[index], expected, id)
                        index += 1
                        date = next
                    }
                    XCTAssertEqual(rows.timed.count, index, event.id)
                }
            }
        }
    }

    func testPostMidnightRollbackKeepsMeetingsInTheRepeatedPartOfYesterday() {
        // Newfoundland changed clocks at 00:01 on November 7, 2010.
        // The next 59 minutes were back on November 6, starting at 23:01.
        let zone = "America/St_Johns"
        let firstMidnight = DeadlineTZ.instant(2010, 10, 7, 2.5)
        typealias Segment = (day: Int, from: Double, to: Double)
        let meetings: [(id: String, start: Int, end: Int, pieces: [Segment])] = [
            ("before", -900, -300, [(6, 23.75, 23 + 55.0 / 60)]),
            ("midnight", 0, 30, [(7, 0, 30.0 / 3600)]),
            ("repeated", 120, 900, [(6, 23 + 2.0 / 60, 23.25)]),
            ("exact", 1800, 3600, [(6, 23.5, 24)]),
            ("overnight", 2700, 4500, [(6, 23.75, 24), (7, 0, 0.25)]),
            ("after", 3900, 4500, [(7, 5.0 / 60, 0.25)]),
        ]
        for order in [meetings, Array(meetings.reversed())] {
            var rows = ExternalDisplayRows()
            var expected: [TimedEvent] = []
            for item in order {
                let row = Event(id: item.id, title: "Test", start: firstMidnight.addingTimeInterval(Double(item.start)),
                                end: firstMidnight.addingTimeInterval(Double(item.end)))
                rows.append(row, zone: zone)
                for (i, piece) in item.pieces.enumerated() {
                    let id = row.boxID + (i == 0 ? "" : "-2010-11-7")
                    expected.append(TimedEvent(id: id, year: 2010, month: 10, day: piece.day,
                                               startHour: piece.from, endHour: piece.to, title: row.title,
                                               color: row.color, anchorTz: zone))
                }
            }
            XCTAssertEqual(rows.timed, expected)
        }
    }

    func testFloatingDatesNeverReuseTimedBoundariesAndSplitAtYearOnly() {
        let start = DeadlineTZ.instant(2024, 11, 30, 0)
        let end = DeadlineTZ.instant(2026, 0, 3, 0)
        var rows = ExternalDisplayRows()
        for (index, zone) in ["Pacific/Kiritimati", "AOE", "auto", "Asia/Kathmandu"].enumerated() {
            let key = String(index)
            rows.append(Event(id: key, title: "Overnight", start: start, end: start.addingTimeInterval(3600)),
                        zone: zone)
            rows.append(Event(id: key + "b", title: "Floating", start: start, end: end, allDay: true), zone: zone)
            XCTAssertEqual(rows.bands.suffix(3).map(\.id), [
                "external-" + key + "b", "external-" + key + "b-2025-1-1", "external-" + key + "b-2026-1-1",
            ])
            XCTAssertEqual(rows.bands.suffix(3).map(\.year), [2024, 2025, 2026])
            XCTAssertEqual(rows.bands.suffix(3).map(\.startDay), [30, 1, 1])
            XCTAssertEqual(rows.bands.suffix(3).map(\.endDay), [31, 365, 2])
            XCTAssertEqual(rows.timed.last?.anchorTz, DeadlineTZ.concrete(zone))
        }
        XCTAssertEqual(rows.timed.first?.startHour, 14)
        XCTAssertEqual(rows.timed[1].startHour, 12)
        XCTAssertEqual(rows.timed[1].day, 29)
        XCTAssertEqual(rows.timed.last?.startHour, 5.75)
        let leap = DeadlineTZ.instant(2024, 1, 28, 0)
        rows.append(Event(id: "leap", title: "Leap", start: leap, end: DeadlineTZ.instant(2024, 2, 2, 0),
                          allDay: true), zone: "Pacific/Apia")
        XCTAssertEqual(rows.bands.last?.endDay, 30)
        rows.append(Event(id: "legacy", title: "Partial", start: leap.addingTimeInterval(60),
                          end: DeadlineTZ.instant(2024, 2, 2, 0), allDay: true), zone: "UTC")
        XCTAssertEqual(rows.bands.last?.endDay, 29)
    }

    func testRefreshPreservesSourceOrderNativePrecedenceAndSynchronousInvalidation() {
        let previous = ProcessInfo.processInfo.environment["CC_DEMO_DATADIR"]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        setenv("CC_DEMO_DATADIR", dir.path, 1)
        defer {
            if let previous {
                setenv("CC_DEMO_DATADIR", previous, 1)
            } else {
                unsetenv("CC_DEMO_DATADIR")
            }
            try? FileManager.default.removeItem(at: dir)
        }
        let engine = CalendarEngine(cloudReadOnly: true)
        engine.mainTz = "UTC"
        let local = TimedEvent(id: "apple-sample", year: 2026, month: 0, day: 1, startHour: 9,
                               endHour: 10, title: "Native", color: "green")
        let band = BandEvent(id: "gcal-test", year: 2026, month: 0, track: 1, startDay: 3,
                             endDay: 4, title: "Feed", color: "red")
        engine.imported.events = [local]
        engine.imported.bands = [band]
        let start = DeadlineTZ.instant(2026, 0, 1, 14)
        let end = start.addingTimeInterval(3600)
        func source(_ name: String, _ keys: [String]) -> Snapshot {
            let rows = keys.map { Event(id: $0, title: name, start: start, end: end) }
            return Snapshot(provider: .google, accountID: "sample", calendarID: name, title: name,
                            receivedAt: start, from: start, to: end, events: rows)
        }
        let first = source("First", [Snapshot.opaqueID("import", local.id), "A", "B"])
        let second = source("Second", ["B", "C", Snapshot.opaqueID("import", band.id)])
        engine.syncMonitor.externalSnapshots = [first, second]
        var changes = 0
        engine.onExternalDataChange = { changes += 1 }
        let previousGeneration = engine.displayGen
        let previousRevision = engine.chrome.contentRevision
        engine.refreshExternalDisplay()
        XCTAssertEqual(engine.displayGen, previousGeneration + 1)
        XCTAssertEqual(engine.chrome.contentRevision, previousRevision + 1)
        XCTAssertEqual(engine.imported.events.map(\.id), [local.id, "external-A", "external-B", "external-C"])
        XCTAssertEqual(engine.imported.events.map(\.title), [local.title, "First", "First", "Second"])
        XCTAssertEqual(engine.imported.bands, [band])
        engine.select("external-B")
        engine.mainTz = "America/New_York"
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(engine.selectedId, "external-B")
        XCTAssertEqual(engine.imported.events.map(\.startHour), [9, 9, 9, 9])
        engine.syncMonitor.externalSnapshots = [second]
        engine.refreshExternalDisplay()
        XCTAssertEqual(engine.imported.events.map(\.id), [local.id, "external-B", "external-C"])
        XCTAssertEqual(engine.imported.events.last?.title, "Second")
        XCTAssertEqual(engine.imported.events[1].title, "Second")
        engine.syncMonitor.externalSnapshots = [source("Empty", [])]
        engine.refreshExternalDisplay()
        XCTAssertEqual(engine.imported.events, [local])
        XCTAssertEqual(engine.imported.bands, [band])
        XCTAssertNil(engine.selectedId)
        XCTAssertEqual(changes, 4)
    }
}
