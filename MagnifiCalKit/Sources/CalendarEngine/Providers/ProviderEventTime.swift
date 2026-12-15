import Foundation

extension ProviderDates {
    /// Graph may return the original Outlook zone as a Windows identifier even
    /// when the requested representation of the actual instant is UTC.
    static func zone(_ name: String, provider: CalendarProvider) throws -> TimeZone {
        let id = provider == .microsoft ? ICSImport.windowsTZ[name] ?? name : name
        guard let zone = TimeZone(identifier: id) else { throw ProviderFailure.timeZone }
        return zone
    }

    /// An offset-free stamp must resolve to exactly one instant. Around DST a
    /// local time can have zero or two matches. Never let Calendar normalize
    /// a spring gap or choose one of two fall-back hours on the user's behalf.
    private static func resolve(_ wall: Date, in zone: TimeZone) throws -> Date {
        let offset = zone.secondsFromGMT(for: wall)
        let before = zone.secondsFromGMT(for: wall.addingTimeInterval(-86400))
        let after = zone.secondsFromGMT(for: wall.addingTimeInterval(86400))
        let offsets = Set([offset, before, after])
        let matches = offsets.compactMap { value -> Date? in
            let instant = wall.addingTimeInterval(-Double(value))
            return zone.secondsFromGMT(for: instant) == value ? instant : nil
        }
        guard matches.count == 1, let instant = matches.first else { throw ProviderFailure.ambiguousTime }
        return instant
    }

    private static func hasOffset(_ string: String) -> Bool {
        string.hasSuffix("Z") || string.dropFirst(10).contains { $0 == "+" || $0 == "-" }
    }

    static func timed(_ string: String, zoneID: String?, provider: CalendarProvider) throws -> Date {
        if hasOffset(string) {
            return try instant(string)
        }
        guard let zoneID else { throw ProviderFailure.invalidResponse }
        let wall = try instant(string + "Z")
        if zoneID == "UTC" {
            return wall
        }
        return try resolve(wall, in: zone(zoneID, provider: provider))
    }

    /// Graph all-day endpoints are normally floating midnight. If Graph instead
    /// converted them to UTC, accept only an exact midnight in the original zone.
    /// An arbitrary non-midnight timestamp must never be truncated into a date.
    static func graphDay(_ string: String, zoneID: String?, original: String?) throws -> Date {
        if string.dropFirst(10).hasPrefix("T00:00:00") {
            let clock = try instant(hasOffset(string) ? string : string + "Z")
            guard clock.timeIntervalSinceReferenceDate.rounded() == clock.timeIntervalSinceReferenceDate else {
                throw ProviderFailure.invalidResponse
            }
            return try day(String(string.prefix(10)))
        }
        guard let original else { throw ProviderFailure.invalidResponse }
        let value = try timed(string, zoneID: zoneID, provider: .microsoft)
        let offset = try zone(original, provider: .microsoft).secondsFromGMT(for: value)
        let local = value.addingTimeInterval(Double(offset))
        guard utc.startOfDay(for: local) == local else { throw ProviderFailure.invalidResponse }
        return local
    }

    /// Retain fractional seconds when moving an existing endpoint. Graph
    /// accepts seven decimal places. The normal minute picker emits none.
    static func timestamp(_ instant: Date, in zone: TimeZone, provider: CalendarProvider) throws -> String {
        let offset = zone.secondsFromGMT(for: instant)
        let wall = instant.addingTimeInterval(Double(offset))
        if provider == .microsoft {
            _ = try resolve(wall, in: zone)
        }
        let value = wall.timeIntervalSinceReferenceDate
        let ticks = Int(((value - floor(value)) * 10_000_000).rounded())
        let seconds = floor(value) + (ticks == 10_000_000 ? 1 : 0)
        var stamp = String(Date(timeIntervalSinceReferenceDate: seconds).ISO8601Format().dropLast())
        if ticks != 0 && ticks < 10_000_000 {
            stamp += String(format: ".%07d", ticks)
        }
        if provider == .microsoft {
            return stamp
        }
        if offset == 0 {
            return stamp + "Z"
        }
        let minutes = abs(offset) / 60
        return stamp + (offset < 0 ? "-" : "+") + String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}

extension ProviderClient {
    /// Prefer Graph's original time zone over the representation selected by
    /// the request's Prefer header. Google supplies the zone on each endpoint.
    func zoneID(_ event: Object, field: String) -> String? {
        if provider == .microsoft {
            let key = field == "start" ? "originalStartTimeZone" : "originalEndTimeZone"
            if let original = event[key] as? String, !original.isEmpty {
                return original
            }
        }
        return (event[field] as? Object)?["timeZone"] as? String
    }

    func eventDate(_ object: Object, allDay: Bool, original: String? = nil) throws -> Date {
        if allDay && provider == .google {
            guard let date = object["date"] as? String, object["dateTime"] == nil else {
                throw ProviderFailure.incomplete
            }
            return try ProviderDates.day(date)
        }
        guard let string = object["dateTime"] as? String else { throw ProviderFailure.incomplete }
        let zone = object["timeZone"] as? String
        if allDay {
            return try ProviderDates.graphDay(string, zoneID: zone, original: original)
        }
        return try ProviderDates.timed(string, zoneID: zone, provider: provider)
    }

    func dateFields(for draft: ProviderEventDraft, current: Object) throws -> Object {
        let original = draft.original?.row
        let conversion = original != nil && original?.allDay != draft.allDay
        var fields: Object = [:]
        if provider == .microsoft, conversion || original == nil {
            fields["isAllDay"] = draft.allDay
        }
        for key in ["start", "end"] {
            let start = key == "start"
            let value = start ? draft.start : draft.end
            if !conversion, (start ? original?.start : original?.end) == value {
                continue
            }
            let name = zoneID(current, field: draft.allDay ? "start" : key) ?? "UTC"
            var endpoint: Object
            if draft.allDay {
                let day = ProviderDates.day(value)
                endpoint = provider == .google ? ["date": day] : ["dateTime": day + "T00:00:00", "timeZone": name]
            } else {
                let zone = try ProviderDates.zone(name, provider: provider)
                let stamp = try ProviderDates.timestamp(value, in: zone, provider: provider)
                endpoint = ["dateTime": stamp, "timeZone": name]
            }
            if provider == .google && conversion {
                // A nested PATCH otherwise retains the incompatible old field.
                endpoint[draft.allDay ? "dateTime" : "date"] = NSNull()
                if draft.allDay {
                    endpoint["timeZone"] = NSNull()
                }
            }
            fields[key] = endpoint
        }
        return fields
    }
}
