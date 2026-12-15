import Foundation
import WatchCalendarCore

/// A calendar projection for one focused date, rebuilt on date, minute, locale
/// or snapshot changes. No lookups, formatting or sorting in Crown callbacks.
struct WatchCalendarScene {
    struct Month {
        let title: String
        let activity: [Int]
        let incomplete: Bool
    }

    struct Cell {
        let number: Int
        let activity: Int
        let incomplete: Bool
    }

    struct Lane {
        let number: Int
        let interval: DateInterval
        let focus: Date
        let incomplete: Bool
        let showsNow: Bool
        let allDay: Int?
        let timed: [WatchCalendarSlice]
    }

    let now: Date
    let headers: [String]
    let footers: [String]
    let accessibility: [String]
    let weekdays: [String]
    let year: [Month]
    let selectedMonth: Int
    let month: [Cell]
    let leading: Int
    let selectedDay: Int
    let week: [Lane]
    let selectedLane: Int
    let hours: [(Date, String)]
    var rowCount: Int { (leading + month.count + 6) / 7 }
    var selectedRow: Int { (leading + selectedDay) / 7 }
    var hasBand: Bool { week.contains { $0.allDay != nil } }

    init(index: WatchCalendarIndex, focus: Date, now: Date, reachable: Bool) {
        self.now = now
        let cal = index.calendar
        let formatter = DateFormatter()
        formatter.calendar = cal
        formatter.timeZone = cal.timeZone
        func format(_ date: Date, _ template: String) -> String {
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter.string(from: date)
        }
        func key(_ date: Date) -> Int { cal.watchDateKey(date) }
        func gap(_ key: Int, details: Bool) -> Bool {
            let state = index.coverage(on: [key], details: details, now: now, reachable: reachable)
            switch state {
            case .recent, .saved: return false
            default: return true
            }
        }

        // CalendarGeometry starts weeks on Sunday. The phone's calendar is Gregorian.
        let components = cal.dateComponents([.year, .month, .day, .weekday], from: focus)
        let y = components.year ?? 1, m = (components.month ?? 1) - 1, d = (components.day ?? 1) - 1
        let weekday = (components.weekday ?? 1) - 1
        selectedMonth = m
        selectedDay = d
        selectedLane = weekday
        weekdays = cal.veryShortStandaloneWeekdaySymbols
        let first = cal.dateInterval(of: .month, for: focus)?.start ?? focus
        leading = cal.component(.weekday, from: first) - 1
        let symbols = cal.shortStandaloneMonthSymbols
        var yearKeys: [Int] = [], monthKeys: [Int] = []
        var cells: [Cell] = [], months: [Month] = []
        for i in 0..<12 {
            guard let start = cal.date(from: DateComponents(year: y, month: i + 1, day: 1)),
                  let dates = cal.range(of: .day, in: .month, for: start) else { continue }
            var activity = [Int](repeating: 0, count: 5)
            var incomplete = false
            for day in dates {
                let k = y * 10000 + (i + 1) * 100 + day
                let slot = index.days[k]?.activity ?? 0
                let missing = gap(k, details: false)
                incomplete = incomplete || missing
                yearKeys.append(k)
                if slot > 0 { activity[(day - 1) / 7] = slot }
                if i == m {
                    monthKeys.append(k)
                    cells.append(Cell(number: day, activity: slot, incomplete: missing))
                }
            }
            months.append(Month(title: symbols[i], activity: activity, incomplete: incomplete))
        }
        year = months
        month = cells

        var lanes: [Lane] = [], weekKeys: [Int] = []
        for j in 0..<7 {
            let date = cal.date(byAdding: .day, value: j - weekday, to: focus) ?? focus
            let k = key(date), slices = index.slices(on: k)
            weekKeys.append(k)
            let interval = cal.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 0)
            lanes.append(Lane(number: k % 100, interval: interval, focus: date,
                              incomplete: gap(k, details: true),
                              showsNow: index.showsCurrentTime(on: k, now: now, reachable: reachable),
                              allDay: slices.first(where: { $0.event.allDay })?.event.color,
                              timed: slices.filter { !$0.event.allDay }))
        }
        week = lanes
        let day = lanes[weekday].interval
        var ticks: [(Date, String)] = []
        var tick = day.start
        formatter.setLocalizedDateFormatFromTemplate("j")
        while tick <= day.end {
            let hour = formatter.string(from: tick).replacingOccurrences(of: formatter.amSymbol, with: "a")
                .replacingOccurrences(of: formatter.pmSymbol, with: "p")
                .filter { !$0.isWhitespace }
            let repeated = ticks.last?.1 == hour
            ticks.append((tick, hour + (repeated ? "′" : "")))
            tick = tick.addingTimeInterval(3600)
        }
        hours = ticks

        let from = lanes[0].interval.start, to = lanes[6].interval.start
        let endTemplate = cal.isDate(from, equalTo: to, toGranularity: .month) ? "d" : "MMMd"
        let weekTitle = format(from, "MMMd") + "–" + format(to, endTemplate)
        headers = [format(focus, "y"), format(focus, "MMMM"), weekTitle, format(focus, "EMMMd")]
        let status = [yearKeys, monthKeys, weekKeys, [key(focus)]].enumerated().map { position, keys in
            index.coverage(on: keys, details: position >= 2, now: now, reachable: reachable)
        }
        let zone = cal.timeZone.secondsFromGMT(for: focus) == TimeZone.current.secondsFromGMT(for: focus)
            ? "" : cal.timeZone.abbreviation(for: focus) ?? cal.timeZone.identifier
        footers = status.map { state in
            let label: String
            switch state {
            case .recent: label = ""
            case .saved(let stamp):
                label = "Saved · " + format(stamp, cal.isDate(stamp, inSameDayAs: now) ? "jm" : "MMMd")
            case .partial: label = "Partial coverage"
            case .timesUnavailable: label = "Times unavailable"
            case .unavailable: label = "Unavailable"
            }
            return [label, zone].filter { !$0.isEmpty }.joined(separator: " · ")
        }

        let spoken = format(focus, "EEEEyMMMMd")
        formatter.setLocalizedDateFormatFromTemplate("jm")
        let spokenEvents = index.slices(on: key(focus)).map { slice in
            let timing = slice.event.allDay ? "All day" :
                formatter.string(from: slice.start) + " to " + formatter.string(from: slice.end)
            return slice.event.title + ", " + timing
        }.joined(separator: ". ")
        let daySpeech = spokenEvents.isEmpty && status.last == .recent ? "No events" : spokenEvents
        let notices = footers
        accessibility = ["Year", "Month", "Week", "Day"].enumerated().map { i, label in
            [label, spoken, notices[i], i == 3 ? daySpeech : ""].filter { !$0.isEmpty }.joined(separator: ". ")
        }
    }
}
