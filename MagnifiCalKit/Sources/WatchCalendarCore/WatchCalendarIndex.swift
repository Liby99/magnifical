import Foundation

public enum WatchCalendarCoverage: Equatable, Sendable {
    case recent
    case saved(Date)
    case partial
    case timesUnavailable
    case unavailable
}

/// One occurrence can appear on several local dates. Keep its original bounds
/// while clipping each painted interval to the local midnight boundaries.
public struct WatchCalendarSlice: Equatable, Sendable {
    public let event: WatchCalendarEvent
    public let start: Date
    public let end: Date
    public private(set) var lane: Int = 0
    public private(set) var laneCount: Int = 1

    /// Assign simultaneous events separate lanes. Adjacent half-open intervals can
    /// reuse a lane. A chain of overlaps shares one width until the last one ends.
    fileprivate static func layout(_ input: [Self]) -> [Self] {
        var output = input.sorted {
            if $0.event.allDay != $1.event.allDay { return $0.event.allDay }
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end < $1.end }
            return $0.event.id < $1.event.id
        }
        var ends: [Date] = []
        var first = 0
        for index in output.indices {
            let slice = output[index]
            if slice.event.allDay { first = index + 1; continue }
            if ends.allSatisfy({ $0 <= slice.start }) {
                for i in first..<index { output[i].laneCount = ends.count }
                first = index
                ends.removeAll(keepingCapacity: true)
            }
            let lane = ends.firstIndex { $0 <= slice.start } ?? ends.count
            if lane == ends.count { ends.append(slice.end) } else { ends[lane] = slice.end }
            output[index].lane = lane
        }
        for i in first..<output.count { output[i].laneCount = ends.count }
        return output
    }
}

/// Built once per accepted context, outside the Crown rendering path.
public struct WatchCalendarIndex: Sendable {
    public static let freshFor: TimeInterval = 60 * 60
    public static let retainFor: TimeInterval = 7 * 24 * 60 * 60
    public let snapshot: WatchCalendarSnapshot
    public let calendar: Calendar
    public let days: [Int: WatchCalendarDay]
    private let entries: [Int: [WatchCalendarSlice]]

    public init(_ snapshot: WatchCalendarSnapshot) {
        self.snapshot = snapshot
        var cal = Calendar(identifier: .gregorian)
        cal.locale = .autoupdatingCurrent
        cal.timeZone = TimeZone(identifier: snapshot.timeZoneID) ?? .gmt
        self.calendar = cal
        self.days = Dictionary(snapshot.days.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
        var result: [Int: [WatchCalendarSlice]] = [:]
        for day in snapshot.days where day.hasDetails {
            guard let date = cal.watchDate(day.date),
                  let bounds = cal.dateInterval(of: .day, for: date) else { continue }
            let slices: [WatchCalendarSlice] = snapshot.events.compactMap { event in
                let start = max(bounds.start, event.start), end = min(bounds.end, event.end)
                guard start < end else { return nil }
                return WatchCalendarSlice(event: event, start: start, end: end)
            }
            result[day.date] = WatchCalendarSlice.layout(slices)
        }
        self.entries = result
    }

    public func slices(on key: Int) -> [WatchCalendarSlice] { entries[key] ?? [] }

    public func isExpired(at date: Date) -> Bool {
        let age = date.timeIntervalSince(snapshot.generatedAt)
        return age >= Self.retainFor || age < -300
    }

    /// Missing evidence outranks staleness. A summary must never stand in for
    /// timed coverage, even if there happen to be no events in the payload.
    public func coverage(on keys: [Int], details: Bool, now: Date,
                         reachable: Bool) -> WatchCalendarCoverage {
        guard !keys.isEmpty, !isExpired(at: now) else { return .unavailable }
        var oldest = snapshot.generatedAt
        var hasAny = false, gap = false
        for key in keys {
            guard let day = days[key] else { gap = true; continue }
            if details && !day.hasDetails { gap = true; continue }
            hasAny = true
            guard let checked = day.checkedAt, checked <= now.addingTimeInterval(300),
                  checked <= snapshot.generatedAt.addingTimeInterval(300) else {
                gap = true
                continue
            }
            if details && ((day.activity == 0) != slices(on: key).isEmpty) { gap = true }
            oldest = min(oldest, checked)
        }
        if !hasAny { return details ? .timesUnavailable : .unavailable }
        if gap { return .partial }
        return !reachable || now.timeIntervalSince(oldest) >= Self.freshFor ? .saved(oldest) : .recent
    }

    public func showsCurrentTime(on key: Int, now: Date, reachable: Bool) -> Bool {
        key == calendar.watchDateKey(now) &&
        coverage(on: [key], details: true, now: now, reachable: reachable) == .recent
    }

    public func isActive(_ event: WatchCalendarEvent, on key: Int, now: Date, reachable: Bool) -> Bool {
        !event.allDay && event.start <= now && now < event.end &&
        showsCurrentTime(on: key, now: now, reachable: reachable) &&
        slices(on: key).contains { $0.event == event }
    }
}
