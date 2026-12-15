@testable import CalendarEngine
import CalendarGeometry
import Foundation

extension ExternalDisplayBench {
    /// Compare whole ordered rows around every transition the host reports.
    /// Follow the original Foundation calculation, with a slow independent
    /// boundary search when Calendar returns an interval already in the past.
    static func checkZoneTransitions() {
        let from = DeadlineTZ.instant(1970, 0, 1, 0), until = DeadlineTZ.instant(2040, 0, 1, 0)
        let names = TimeZone.knownTimeZoneIdentifiers
        var changes = 0, checked = 0, failures = 0, corrections = 0
        for name in names {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: name)!
            var cursor = from
            var rows = ExternalDisplayRows()
            while let change = calendar.timeZone.nextDaylightSavingTimeTransition(after: cursor),
                  change > cursor, change < until {
                cursor = change
                changes += 1
                for offset in [-172_801, -86401, -60, 0, 60, 86401, 172_801] {
                    let start = change.addingTimeInterval(Double(offset))
                    let event = Event(id: "s", title: "Test", start: start, end: start.addingTimeInterval(93461))
                    rows.timed.removeAll(keepingCapacity: true)
                    rows.append(event, zone: name)
                    let expected = reference(event, zone: name, calendar: calendar, corrections: &corrections)
                    checked += 1
                    if rows.timed != expected {
                        failures += 1
                        if failures <= 5 {
                            print("Mismatch \(name) \(start) expected \(expected), got \(rows.timed)")
                        }
                    }
                }
            }
        }
        print("\(names.count) zones, \(changes) transitions, \(checked) events, " +
            "\(corrections) fallback boundaries, \(failures) mismatches")
        if failures > 0 || checked == 0 {
            exit(1)
        }
    }

    private static func reference(_ event: Event, zone: String, calendar: Calendar,
                                  corrections: inout Int) -> [TimedEvent] {
        func hour(_ instant: Date) -> Double {
            let c = calendar.dateComponents([.hour, .minute, .second], from: instant)
            return Double(c.hour!) + Double(c.minute!) / 60 + Double(c.second!) / 3600
        }
        let fields: Set<Calendar.Component> = [.year, .month, .day]
        var date = event.start
        var output: [TimedEvent] = []
        while date < event.end {
            let c = calendar.dateComponents(fields, from: date)
            var midnight = calendar.dateInterval(of: .day, for: date)?.end ?? date
            if midnight <= date {
                corrections += 1
                midnight = date
                // These fixture instants are integral seconds. Stop when the
                // date changes, or just beyond the event if it ends first.
                while midnight <= event.end, calendar.dateComponents(fields, from: midnight) == c {
                    midnight.addTimeInterval(1)
                }
            }
            let next = min(midnight, event.end)
            let from = hour(date), to = next == midnight ? 24 : hour(next)
            let until = to > from ? to : min(24, from + next.timeIntervalSince(date) / 3600)
            let id = event.boxID + (date == event.start ? "" : "-\(c.year!)-\(c.month!)-\(c.day!)")
            output.append(TimedEvent(id: id, year: c.year!, month: c.month! - 1, day: c.day!,
                                     startHour: from, endHour: until, title: event.title,
                                     color: event.color, anchorTz: zone))
            date = next
        }
        return output
    }
}
