import CalendarGeometry
import Foundation

/// The subject, letter and attachment all use the same event time zone. Dates
/// stored as YYYY-MM-DD are calendar days, never midnight on the recipient's Mac.
extension InvitationOccurrence {
    var invitationZone: TimeZone {
        allDay ? .gmt : TimeZone(identifier: DeadlineTZ.iana(zone)) ?? .gmt
    }

    func formatted(_ date: Date, _ pattern: String, in zone: TimeZone? = nil) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone ?? invitationZone
        f.dateFormat = pattern
        return f.string(from: date)
    }

    /// Parse only a real Gregorian day. Never splice a stored string into RRULE.
    func day(_ value: String) -> Date? {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1 ... 9999).contains(parts[0]),
              (1 ... 12).contains(parts[1]), (1 ... 31).contains(parts[2]) else { return nil }
        let wall = DeadlineTZ.instant(parts[0], parts[1] - 1, parts[2], 0)
        guard formatted(wall, "yyyy-MM-dd", in: .gmt) == value else { return nil }
        return wall
    }

    func wallDay(_ date: Date) -> Date {
        CalendarEntryDraft.calendar
            .startOfDay(for: date.addingTimeInterval(TimeInterval(invitationZone.secondsFromGMT(for: date))))
    }

    var dateThrough: Date? {
        series?.until.flatMap(day)
    }

    /// Short English copy, matching a conventional calendar invitation. Show
    /// distinct zone abbreviations for a meeting spanning a clock transition.
    public var schedule: String {
        schedule(wrapped: false)
    }

    public var scheduleSummary: String {
        schedule(wrapped: true)
    }

    private func schedule(wrapped: Bool) -> String {
        func time(_ date: Date) -> String {
            formatted(date, formatted(date, "mm") == "00" ? "ha" : "h:mma").lowercased()
        }
        let first = wallDay(start)
        let last = end.map { wallDay(allDay ? $0.addingTimeInterval(-86400) : $0) } ?? first
        let startLabel = formatted(start, "zzz")
        let changesOffset = !allDay && end
            .map { invitationZone.secondsFromGMT(for: $0) != invitationZone.secondsFromGMT(for: start) } == true
        let nextChange = invitationZone.nextDaylightSavingTimeTransition(after: start)
        let spansSeasons = series != nil && nextChange.map { wallDay($0) <= (dateThrough ?? .distantFuture) } == true
        let zoneLabel = spansSeasons ? formatted(start, "v") : startLabel
        let zoneSuffix = allDay || changesOffset ? "" : " (\(zoneLabel))"
        let startTime = time(start) + (changesOffset ? " (\(startLabel))" : "")
        let endTime = end.map { time($0) + (changesOffset ? " (" + formatted($0, "zzz") + ")" : "") }
        func date(_ day: Date, year: Bool = true) -> String {
            formatted(day, year ? "EEE MMM d, yyyy" : "EEE MMM d", in: .gmt)
        }
        guard let rule = series else {
            if allDay {
                return date(first) + (last > first ? " to " + date(last) : "") + " (all day)"
            }
            var text = date(first) + (end == nil ? " at " : " from ") + startTime
            if let endTime {
                text += " to " + (last == first ? "" : date(last) + " at ") + endTime
            }
            return text + zoneSuffix
        }

        let interval = max(1, rule.n ?? 1)
        var on = ""
        var text: String
        switch rule.kind {
        case "daily":
            text = "Daily"
        case "yearly":
            text = interval == 1 ? "Yearly" : "Every \(interval) years"
            on = " on " + formatted(start, "MMMM d")
        default:
            text = interval == 1 ? "Weekly" : "Every \(interval) weeks"
            if rule.kind == "weekdays", let days = rule.days, !days.isEmpty {
                let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
                let values = Set(days).sorted().compactMap { names.indices.contains($0) ? names[$0] : nil }
                on = " on " + values.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
            } else {
                on = " on " + formatted(start, "EEEE")
            }
        }
        if allDay {
            let days = Int(last.timeIntervalSince(first) / 86400) + 1
            text += days > 1 ? " for \(days) days" : " all day"
        } else if let endTime {
            text += " from \(startTime) to \(endTime)" + (first == last ? "" : " the next day")
        } else {
            text += " at \(startTime)"
        }
        text += on
        if let through = dateThrough {
            let sameYear = CalendarEntryDraft.calendar.isDate(first, equalTo: through, toGranularity: .year)
            text += (wrapped ? "\n" : " from ") + date(first, year: !sameYear)
            text += (wrapped ? " – " : " to ") + date(through)
        } else {
            text += (wrapped ? "\nStarting " : " starting ") + date(first)
        }
        return text + zoneSuffix
    }

    public var exceptions: String? {
        guard let excluded = series?.exdates, !excluded.isEmpty else { return nil }
        let days = Set(excluded).compactMap(day).sorted()
        guard !days.isEmpty else { return nil }
        return days.map { formatted($0, "EEE MMM d, yyyy", in: .gmt) }.joined(separator: ", ")
    }
}
