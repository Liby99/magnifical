import Foundation

/// A complete read of one calendar. Keep this bound to the session that showed
/// the preview so a delayed confirmation cannot use another device account.
public struct ProviderYearRefresh: Equatable, Sendable {
    public let years: ClosedRange<Int>
    let selectedYear: Int
    let source: ProviderCalendar
    let context: UUID

    /// A single bounded view lets providers reconcile an event that moves across
    /// years, including recurring exceptions whose original and current slots differ.
    /// Cover the years bracketing both today and the user's focus so midnight and
    /// all-day events near New Year's Day remain visible across time zones.
    static func years(today: Int, displayed: Int, selected: Int? = nil,
                      previous: ExternalCalendarSnapshot?, include: Range<Date>? = nil) throws -> ClosedRange<Int> {
        let centers = [today, displayed, selected ?? displayed]
        guard centers.allSatisfy({ (2 ... 9997).contains($0) }) else { throw ProviderFailure.invalidYear }
        var first = min(today, displayed, selected ?? displayed) - 1
        var last = max(today, displayed, selected ?? displayed) + 1
        /// A previous write can have extended coverage to the middle of a year.
        /// Round outwards, preserving the exclusive end at January 1 exactly.
        func extend(_ start: Date, _ end: Date) throws {
            let utc = ProviderDates.utc
            guard start < end, let startYear = utc.dateInterval(of: .year, for: start),
                  let endYear = utc.dateInterval(of: .year, for: end) else { throw ProviderFailure.invalidYear }
            first = min(first, utc.component(.year, from: startYear.start))
            last = max(last, utc.component(.year, from: end) - (end == endYear.start ? 1 : 0))
        }
        if let previous {
            try extend(previous.from, previous.to)
        }
        if let include {
            try extend(include.lowerBound, include.upperBound)
        }
        guard first >= 1, last <= 9998 else { throw ProviderFailure.invalidYear }
        return first ... last
    }

    static func dates(_ years: ClosedRange<Int>) throws -> Range<Date> {
        let utc = ProviderDates.utc
        guard (1 ... 9998).contains(years.lowerBound), (1 ... 9998).contains(years.upperBound),
              let start = utc.date(from: DateComponents(year: years.lowerBound, month: 1, day: 1)),
              let end = utc.date(from: DateComponents(year: years.upperBound + 1, month: 1, day: 1)),
              start < end else { throw ProviderFailure.invalidYear }
        return start ..< end
    }
}
