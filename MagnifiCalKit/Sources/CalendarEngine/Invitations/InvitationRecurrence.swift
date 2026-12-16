import CalendarGeometry
import Foundation

extension InvitationOccurrence {
    /// Single meetings are absolute instants. Repeating meetings stay at the
    /// organizer's wall clock across changes of UTC offset (RFC 5545 §3.3.10).
    func calendarTimes() throws -> (zone: [String], event: [String]) {
        let local = series != nil && !allDay && invitationZone != .gmt
        let tzid = invitationZone.identifier
        func time(_ date: Date) -> String {
            if allDay {
                return ";VALUE=DATE:" + InvitationFormat.date(date)
            }
            if local {
                return ";TZID=" + tzid + ":" + formatted(date, "yyyyMMdd'T'HHmmss")
            }
            return ":" + InvitationFormat.timestamp(date)
        }
        var lines = ["DTSTART" + time(start)]
        if let end {
            lines.append("DTEND" + time(end))
        }
        guard var rule = series else { return ([], lines) }
        guard (1 ... Int(Int32.max)).contains(rule.n ?? 1) else { throw InvitationError.invalidDate }
        // The calendar engine always expands daily rules one day at a time.
        if rule.kind == "daily" {
            rule.n = 1
        }
        if rule.kind == "weekdays" {
            guard let days = rule.days, !days.isEmpty, days.allSatisfy({ (0 ... 6).contains($0) }) else {
                throw InvitationError.invalidDate
            }
            rule.days = Set(days).sorted()
        }
        rule.until = nil
        guard var recurrence = CalendarEngine.icsRRule(rule) else { throw InvitationError.invalidDate }
        if rule.kind == "weekdays" {
            recurrence += ";WKST=SU"
        }

        let clock = start.timeIntervalSince(wallDay(start)) + Double(invitationZone.secondsFromGMT(for: start))
        if series?.until != nil {
            guard let through = dateThrough, through >= wallDay(start) else { throw InvitationError.invalidDate }
            if allDay {
                recurrence += ";UNTIL=" + InvitationFormat.date(through)
            } else {
                guard let until = DeadlineTZ.resolvedInstant(through.addingTimeInterval(clock), in: zone, strict: false)
                else { throw InvitationError.invalidDate }
                recurrence += ";UNTIL=" + InvitationFormat.timestamp(until)
            }
        }
        lines.append(recurrence)
        for excluded in Set(rule.exdates ?? []).sorted() {
            guard let date = day(excluded) else { throw InvitationError.invalidDate }
            if allDay {
                lines.append("EXDATE" + time(date))
            } else {
                let wall = date.addingTimeInterval(clock)
                let localTime = String(InvitationFormat.timestamp(wall).dropLast())
                lines.append(local ? "EXDATE;TZID=\(tzid):\(localTime)" : "EXDATE:\(localTime)Z")
            }
        }
        return (local ? timeZoneDefinition() : [], lines)
    }

    /// Embed the transition rules for clients without an IANA database.
    /// DTSTART in a STANDARD/DAYLIGHT observance uses the *old* offset.
    private func timeZoneDefinition() -> [String] {
        let tz = invitationZone
        func offset(_ value: Int) -> String {
            var result = String(format: "%@%02d%02d", value < 0 ? "-" : "+", abs(value) / 3600, abs(value) / 60 % 60)
            if value % 60 != 0 {
                result += String(format: "%02d", abs(value) % 60)
            }
            return result
        }
        struct Change: Hashable {
            let kind: String
            let before: Int
            let after: Int
        }
        let utc = CalendarEntryDraft.calendar
        let firstYear = utc.component(.year, from: wallDay(start)) - 1
        let first = DeadlineTZ.instant(firstYear, 0, 1, 0)
        let lastYear = dateThrough.map { utc.component(.year, from: $0) } ?? firstYear + 16
        let last = DeadlineTZ.instant(min(firstYear + 100, max(firstYear + 8, lastYear + 1)), 0, 1, 0)
        var changes: [Change: [Date]] = [:]
        var cursor = first
        while let change = tz.nextDaylightSavingTimeTransition(after: cursor), change > cursor, change < last {
            let before = tz.secondsFromGMT(for: change.addingTimeInterval(-1))
            let after = tz.secondsFromGMT(for: change)
            let kind = tz.isDaylightSavingTime(for: change) ? "DAYLIGHT" : "STANDARD"
            let key = Change(kind: kind, before: before, after: after)
            changes[key, default: []].append(change.addingTimeInterval(Double(before)))
            cursor = change
        }
        if changes.isEmpty {
            let seconds = tz.secondsFromGMT(for: start)
            changes[Change(kind: "STANDARD", before: seconds, after: seconds)] = [first]
        }

        var lines = ["BEGIN:VTIMEZONE", "TZID:" + tz.identifier]
        func localTime(_ date: Date) -> String {
            String(InvitationFormat.timestamp(date).dropLast())
        }
        for (change, dates) in changes.sorted(by: { $0.value[0] < $1.value[0] }) {
            lines += ["BEGIN:" + change.kind, "DTSTART:" + localTime(dates[0]),
                      "TZOFFSETFROM:" + offset(change.before), "TZOFFSETTO:" + offset(change.after)]
            if let pattern = annualRule(dates) {
                lines.append(pattern)
            } else if dates.count > 1 {
                lines.append("RDATE:" + dates.dropFirst().map(localTime).joined(separator: ","))
            }
            lines.append("END:" + change.kind)
        }
        return lines + ["END:VTIMEZONE"]
    }

    /// Only extrapolate a rule when the zone database agrees across years.
    private func annualRule(_ dates: [Date]) -> String? {
        guard dates.count >= 6 else { return nil }
        let cal = CalendarEntryDraft.calendar
        let first = dates[0]
        let month = cal.component(.month, from: first)
        let weekday = cal.component(.weekday, from: first)
        let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        let firstYear = cal.component(.year, from: first)
        func ordinal(_ date: Date) -> Int {
            if !cal.isDate(date, equalTo: date.addingTimeInterval(7 * 86400), toGranularity: .month) {
                return -1
            }
            return (cal.component(.day, from: date) - 1) / 7 + 1
        }
        let n = ordinal(first)
        for (index, date) in dates.enumerated() {
            guard cal.component(.year, from: date) == firstYear + index,
                  cal.component(.month, from: date) == month, cal.component(.weekday, from: date) == weekday,
                  date.timeIntervalSince(cal.startOfDay(for: date)) == first
                  .timeIntervalSince(cal.startOfDay(for: first)),
                  ordinal(date) == n else { return nil }
        }
        return "RRULE:FREQ=YEARLY;BYMONTH=\(month);BYDAY=\(n)\(names[weekday - 1])"
    }
}
