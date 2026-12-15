// Deadline origin-timezone display — a port of the web's tz helpers (lib/calendar/api.ts).
//
// A deadline's `hour` is stored in the user's MAIN timezone; a CfP is often *given* in another
// zone ("AOE 23:59"). We keep that origin zone on the deadline and derive the origin-tz time for
// display: "AOE 23:59" alongside the main-tz "18:59". Conversion is DST-aware via Foundation's
// TimeZone. Two pseudo-ids: "AOE" (Anywhere on Earth = UTC-12 → Etc/GMT+12) and "auto" (the main
// tz sentinel → the device's current zone).

import Foundation

public enum DeadlineTZ {
    /// Resolve a stored tz id to a concrete IANA zone. "auto" → device zone; "AOE" → Etc/GMT+12.
    public static func iana(_ tz: String) -> String {
        if tz == "auto" {
            return TimeZone.current.identifier
        }
        if tz == "AOE" {
            return "Etc/GMT+12"
        }
        return tz
    }

    /// The calendar grid always uses Gregorian months and the selected display zone.
    public static func calendar(_ zone: String) -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: iana(zone)) ?? .current
        return value
    }

    /// Short abbreviation shown in the "(ABBR HH:MM)" part; "AOE" keeps its own label.
    public static func shortLabel(_ tz: String, at date: Date) -> String {
        if tz == "AOE" {
            return "AOE"
        }
        let z = TimeZone(identifier: iana(tz)) ?? .gmt
        return z.abbreviation(for: date) ?? tz
    }

    private static func offset(_ tz: String, at date: Date) -> Int {
        (TimeZone(identifier: iana(tz)) ?? .gmt).secondsFromGMT(for: date)
    }

    /// Resolve "auto" to the concrete device zone id; pass everything else through (incl. "AOE").
    /// Used to stamp a FIXED anchor at create/migration time — a stored anchor must never be "auto"
    /// (that would drift as the device zone changes).
    public static func concrete(_ tz: String) -> String {
        tz == "auto" ? TimeZone.current.identifier : tz
    }

    /// True when two zone ids denote the same UTC offset at `date` — so no display shift or secondary
    /// label is needed. Resolves "auto"/"AOE" first, so e.g. "auto"==device and equal-offset zones match.
    public static func sameOffset(_ a: String, _ b: String, at date: Date) -> Bool {
        offset(a, at: date) == offset(b, at: date)
    }

    /// Encode date-picker fields in GMT. This is a floating clock reading, not yet an instant in a zone.
    public static func instant(_ y: Int, _ m0: Int, _ d: Int, _ hour: CGFloat) -> Date {
        utcInstant(y, m0, d, hour)
    }

    /// Resolve a floating local time before looking up any offsets. Foundation picks the first occurrence
    /// of a repeated hour. Reject nonexistent times for edits and invitations, but keep legacy items visible.
    public static func resolvedInstant(_ wall: Date, in zone: String, strict: Bool = true) -> Date? {
        guard let timeZone = TimeZone(identifier: iana(zone)) else { return nil }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        let components = utcCal.dateComponents(fields, from: wall)
        guard let date = local.date(from: components),
              !strict || local.dateComponents(fields, from: date) == components else { return nil }
        return date
    }

    private static func asWall(_ date: Date, in zone: String) -> Date {
        date.addingTimeInterval(Double(offset(zone, at: date)))
    }

    private static func parts(_ wall: Date) -> (year: Int, month: Int, day: Int, hour: CGFloat) {
        let c = utcCal.dateComponents([.year, .month, .day, .hour, .minute], from: wall)
        return (c.year ?? 1970, (c.month ?? 1) - 1, c.day ?? 1, CGFloat(c.hour ?? 0) + CGFloat(c.minute ?? 0) / 60)
    }

    /// Re-express an anchor wall clock in the display zone, normalizing hours across midnight.
    public static func convertWall(_ y: Int, _ m0: Int, _ d: Int, _ hour: CGFloat,
                                   from: String, to: String) -> (year: Int, month: Int, day: Int, hour: CGFloat) {
        let wall = utcInstant(y, m0, d, hour)
        guard iana(from) != iana(to) else { return parts(wall) }
        let date = resolvedInstant(wall, in: from, strict: false) ?? wall
        return parts(asWall(date, in: to))
    }

    /// Resolve endpoints independently. A local two-hour meeting can occupy one or three hours in UTC.
    /// The end stays relative to the displayed start date, including when it passes midnight.
    public static func convertRange(_ y: Int, _ m0: Int, _ d: Int, _ start: CGFloat, _ end: CGFloat,
                                    from: String, to: String)
        -> (year: Int, month: Int, day: Int, start: CGFloat, end: CGFloat) {
        guard iana(from) != iana(to) else { return (y, m0, d, start, end) }
        let a = utcInstant(y, m0, d, start), b = utcInstant(y, m0, d, end)
        let first = resolvedInstant(a, in: from, strict: false) ?? a
        let last = resolvedInstant(b, in: from, strict: false) ?? b
        let local = asWall(first, in: to)
        let c = parts(local)
        var length = asWall(last, in: to).timeIntervalSince(local)
        // The grid has a single row per clock hour. Keep a meeting inside a repeated hour tappable.
        if length <= 0, end > start {
            length = last > first ? last.timeIntervalSince(first) : b.timeIntervalSince(a)
        }
        return (c.year, c.month, c.day, c.hour, c.hour + CGFloat(length) / 3600)
    }

    /// Fractional-hour shift to add to a `mainTz` wall-clock hour to get the same instant's `altTz`
    /// wall-clock hour (e.g. ET→Tokyo ≈ +13/+14, ET→India = +9.5/+10.5). DST-aware at `date`. Used to
    /// label the alternative-timezone hour column on the timeline.
    public static func hourShift(from mainTz: String, to altTz: String, at date: Date) -> Double {
        Double(offset(altTz, at: date) - offset(mainTz, at: date)) / 3600
    }

    private static let utcCal = utcCalendar // canonical UTC calendar (Dates.swift)
    /// The floating wall-clock (y, m0, d, fractional hour) as a UTC-encoded instant — matching the
    /// web's parseWallClock: the string is treated as if it were UTC so only y/m/d/h/m are meaningful.
    private static func utcInstant(_ y: Int, _ m0: Int, _ d: Int, _ hour: CGFloat) -> Date {
        let h = Int(hour), mi = Int((hour - CGFloat(h)) * 60 + 0.5)
        return utcCal
            .date(from: DateComponents(year: y, month: m0 + 1, day: d, hour: h, minute: mi)) ??
            Date(timeIntervalSince1970: 0)
    }

    /// The deadline's time re-expressed in its origin timezone, as "ABBR HH:MM" (e.g. "AOE 23:59").
    /// nil when the deadline has no distinct origin tz. `mainTz` is where `hour` is expressed.
    public static func originLabel(_ d: Deadline, mainTz: String) -> String? {
        guard let otz = d.originTz, otz != mainTz else { return nil }
        let wall = utcInstant(d.year, d.month, d.day, d.hour)
        let base = resolvedInstant(wall, in: mainTz, strict: false) ?? wall
        let shifted = asWall(base, in: otz)
        let c = utcCal.dateComponents([.hour, .minute], from: shifted)
        return String(format: "%@ %02d:%02d", shortLabel(otz, at: base), c.hour ?? 0, c.minute ?? 0)
    }
}
