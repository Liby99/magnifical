import CalendarGeometry
import Foundation

/// Packed days are independent of scroll, zoom and page-turn progress. An edit or
/// drag invalidates the geometry. Live title and color previews can change without
/// invalidating the packing, so keep source positions separate from segment copies.
struct TimedLayoutKey: Hashable {
    let year: Int
    let focus: Int
    let editGen: UInt64
    let dragging: String?
    /// viewEvents appends an adjacent year for January/December spillover
    /// past month zoom. That changes the input without bumping editGen.
    let eventCount: Int
}

struct TimedMonthLayout {
    struct Day {
        let rd: Int
        let segs: [TimedSegment]
        let layout: [String: EventLayout]
    }

    let days: [Day]
    private let indices: [String: Int]

    init(events: [TimedEvent], key: TimedLayoutKey) {
        var indices: [String: Int] = [:]
        var byDay: [Int: [TimedSegment]] = [:]
        for (index, event) in events.enumerated() {
            // Include adjacent-month spillover across years. Check each segment,
            // since a long event can start outside the three months and run into one.
            for segment in timedSegments(event) {
                let e = segment.event
                guard let day = relDomOf(key.year, key.focus, e.year, e.month, e.day) else { continue }
                byDay[day, default: []].append(segment)
                if indices[e.id] == nil {
                    indices[e.id] = index
                }
            }
        }
        self.indices = indices
        days = byDay.map { rd, segments in
            // The dragged event floats at full width while neighbors keep their slots.
            let events = segments.map(\.event)
            let packed = key.dragging == nil ? events : events.filter { $0.id != key.dragging }
            return Day(rd: rd, segs: segments, layout: layoutDay(packed))
        }
    }

    /// Read the original (unsplit) event from THIS frame. A boundary-year
    /// transition can change array ordering even with an unchanged edit count.
    func source(_ id: String, in events: [TimedEvent]) -> TimedEvent? {
        if let i = indices[id], events.indices.contains(i), events[i].id == id {
            return events[i]
        }
        return events.first { $0.id == id }
    }
}

/// Cache both positive and absent labels. A move across a daylight-saving
/// boundary changes the conversion even if ID and local hours stay the same.
struct TimedLabelCache {
    private struct Key: Hashable {
        let year: Int
        let month: Int
        let day: Int
        let start: CGFloat
        let end: CGFloat
        let anchorTz: String
        let mainTz: String
    }

    private var labels: [Key: String?] = [:]

    mutating func label(_ event: TimedEvent, mainTz: String) -> String? {
        guard let anchor = event.anchorTz, anchor != mainTz else { return nil }
        let key = Key(year: event.year, month: event.month, day: event.day, start: event.startHour,
                      end: event.endHour, anchorTz: anchor, mainTz: mainTz)
        if let hit = labels[key] {
            return hit
        }
        if labels.count >= 2048 {
            labels.removeAll(keepingCapacity: true)
        }
        let value = anchorRangeLabel(event, mainTz: mainTz)
        labels[key] = .some(value)
        return value
    }
}
