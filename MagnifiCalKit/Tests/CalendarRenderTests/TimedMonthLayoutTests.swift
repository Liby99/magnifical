import CalendarEngine
import CalendarGeometry
@testable import CalendarRender
import XCTest

final class TimedMonthLayoutTests: XCTestCase {
    private let january = TimedLayoutKey(year: 2026, focus: 0, editGen: 1, dragging: nil, eventCount: 2)
    private let overnight = TimedEvent(id: "night", year: 2025, month: 11, day: 31, startHour: 23,
                                       endHour: 26, title: "Overnight", color: "red", anchorTz: "Asia/Tokyo")

    func testYearBoundaryExpansionDoesNotReuseSingleYearPacking() {
        let current = TimedEvent(id: "jan", year: 2026, month: 0, day: 1, startHour: 1,
                                 endHour: 2, title: "New year", color: "blue")
        let rest = TimedLayoutKey(year: 2026, focus: 0, editGen: 1, dragging: nil, eventCount: 1)
        var cache = [rest: TimedMonthLayout(events: [current], key: rest)]
        // The same edit generation now includes the previous year's overnight event.
        XCTAssertNil(cache[january])
        cache[january] = TimedMonthLayout(events: [current, overnight], key: january)
        XCTAssertEqual(cache[january]?.days.first { $0.rd == 1 }?.segs.count, 2)
        XCTAssertEqual(cache[rest]?.days.first { $0.rd == 1 }?.segs.count, 1)
    }

    func testCrossYearSpilloverResolvesUnsplitSourceAndLivePreviews() throws {
        let other = TimedEvent(id: "other", year: 2026, month: 0, day: 1, startHour: 1,
                               endHour: 3, title: "Other", color: "blue")
        let layout = TimedMonthLayout(events: [overnight, other], key: january)
        let last = try XCTUnwrap(layout.days.first { $0.rd == 0 }?.segs.first)
        let first = try XCTUnwrap(layout.days.first { $0.rd == 1 }?.segs.first)
        XCTAssertTrue(last.clipBottom && first.clipTop)
        XCTAssertEqual(first.event.startHour, 0)
        XCTAssertEqual(first.fullStart, 23)
        XCTAssertEqual(first.fullEnd, 26)
        var preview = overnight
        preview.color = "green"
        preview.title = "New title"
        // Style can change without an edit-generation bump. Reordering or
        // dropping a boundary year's events must not borrow a neighbor's style.
        XCTAssertEqual(layout.source(first.event.id, in: [preview, other]), preview)
        XCTAssertEqual(layout.source(first.event.id, in: [other, preview]), preview)
        XCTAssertEqual(layout.source(other.id, in: [other]), other)
        XCTAssertNil(layout.source(first.event.id, in: [other]))
        XCTAssertNil(layout.source(first.event.id, in: []))
    }

    func testAllDenseMonthsPreservePerDaySegmentsAndPackingDuringDrag() throws {
        let events = try BenchStaging.synthetic("dense", year: 2026).events + [overnight]
        for month in 0 ..< 12 {
            let drag = try XCTUnwrap(events.first { $0.month == month }?.id)
            let key = TimedLayoutKey(year: 2026, focus: month, editGen: 2, dragging: drag, eventCount: events.count)
            let layout = TimedMonthLayout(events: events, key: key)
            var reference: [Int: [TimedSegment]] = [:]
            for event in events {
                for segment in timedSegments(event) {
                    let e = segment.event
                    if let day = relDomOf(2026, month, e.year, e.month, e.day) {
                        reference[day, default: []].append(segment)
                    }
                }
            }
            XCTAssertEqual(Set(layout.days.map(\.rd)), Set(reference.keys))
            for day in layout.days {
                let segments = try XCTUnwrap(reference[day.rd])
                XCTAssertEqual(day.segs, segments)
                let referenceLayout = layoutDay(segments.map(\.event).filter { $0.id != drag })
                XCTAssertEqual(Set(day.layout.keys), Set(referenceLayout.keys))
                for (id, slot) in referenceLayout {
                    let actual = try XCTUnwrap(day.layout[id])
                    XCTAssertEqual([actual.col, actual.nCols, actual.level, actual.maxLevel],
                                   [slot.col, slot.nCols, slot.level, slot.maxLevel])
                }
            }
        }
    }

    func testTimeZoneLabelsTrackMovedDatesAndOffsetChanges() throws {
        var cache = TimedLabelCache()
        var event = TimedEvent(id: "same", year: 2026, month: 0, day: 5, startHour: 10, endHour: 12,
                               title: "Meeting", color: "red", anchorTz: "America/New_York")
        let winter = try XCTUnwrap(cache.label(event, mainTz: "UTC"))
        XCTAssertEqual(winter, anchorRangeLabel(event, mainTz: "UTC"))
        XCTAssertNil(cache.label(event, mainTz: "America/New_York"))
        XCTAssertNil(cache.label(event, mainTz: "America/Panama"))
        event.month = 6
        let summer = try XCTUnwrap(cache.label(event, mainTz: "UTC"))
        XCTAssertEqual(summer, anchorRangeLabel(event, mainTz: "UTC"))
        XCTAssertNotEqual(winter, summer)
        XCTAssertNotNil(cache.label(event, mainTz: "America/Panama"))
        event.anchorTz = nil
        XCTAssertNil(cache.label(event, mainTz: "UTC"))
    }
}
