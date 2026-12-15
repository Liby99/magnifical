import Foundation

public enum WatchCalendarScale: Int, CaseIterable, Sendable {
    case year, month, week, day

    public var period: Calendar.Component {
        switch self {
        case .year: return .year
        case .month: return .month
        case .week: return .weekOfYear
        case .day: return .day
        }
    }
}

/// These are independent dimensions. Reversing the Crown changes only zoom,
/// never the date, current hour or browsing mode.
public struct WatchCalendarFocus: Equatable, Sendable {
    public private(set) var instant: Date
    public private(set) var followsNow: Bool

    public init(now: Date) {
        self.instant = now
        self.followsNow = true
    }

    public mutating func update(now: Date) {
        if followsNow { instant = now }
    }

    public mutating func move(_ steps: Int, by unit: Calendar.Component, in calendar: Calendar) {
        guard let next = calendar.date(byAdding: unit, value: steps, to: instant) else { return }
        instant = next
        followsNow = false
    }

    /// Use elapsed time for the timeline. On a fall-back date this lets the user
    /// traverse both occurrences of a wall-clock hour without jumping to tomorrow.
    public mutating func pan(seconds: TimeInterval, in calendar: Calendar) {
        guard seconds.isFinite, let day = calendar.dateInterval(of: .day, for: instant) else { return }
        instant = min(day.end.addingTimeInterval(-1), max(day.start, instant.addingTimeInterval(seconds)))
        followsNow = false
    }

    public static func bounded(_ zoom: Double) -> Double {
        zoom.isFinite ? min(3, max(0, zoom)) : 3
    }

    public static func scale(at zoom: Double) -> WatchCalendarScale {
        WatchCalendarScale(rawValue: Int(bounded(zoom).rounded())) ?? .day
    }

    public static func visibleHours(on day: DateInterval, focus: Date, count: Double,
                                    elapsedFraction: Double = 0.3) -> DateInterval {
        let length = min(day.duration, max(1, count * 3600))
        let earlier = length * min(1, max(0, elapsedFraction))
        let start = min(day.end.addingTimeInterval(-length), max(day.start, focus.addingTimeInterval(-earlier)))
        return DateInterval(start: start, duration: length)
    }
}
