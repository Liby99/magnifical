import CalendarGeometry
import Foundation

/// A separate switch per MagnifiCal calendar. Existing Apple and URL
/// subscriptions were device-only, so keep them that way until enabled.
public extension CalendarEngine {
    var shareSubscriptionCopies: Bool {
        get {
            _ = chrome.contentRevision
            return !Self.isDemoMode && UserDefaults.standard.bool(forKey: subscriptionKey)
        }
        set {
            guard !Self.isDemoMode, !cloudReadOnly else { return }
            UserDefaults.standard.set(newValue, forKey: subscriptionKey)
            chrome.contentRevision &+= 1
            if newValue {
                refreshSubscriptionCopies(resume: true)
            }
        }
    }

    var subscriptionCopies: [ExternalCalendarSnapshot] {
        externalSnapshots.filter { $0.provider == .apple || $0.provider == .ics }
    }

    /// A new explicit opt-in can republish only sources currently connected on
    /// this device and only after their next successful fetch.
    func refreshSubscriptionCopies(resume: Bool = false) {
        if resume, shareSubscriptionCopies {
            for id in appleCalendarIds {
                resumeExternalCalendar(SubscriptionCopy.appleKey(id))
            }
            for url in icsFeedURLs?() ?? [] {
                resumeExternalCalendar(SubscriptionCopy.feedKey(ICSFeedKey.feedKey(url)))
            }
        }
        importAppleCalendar()
        if let urls = icsFeedURLs?() {
            importICSFeeds(urls: urls)
        }
    }

    private var subscriptionKey: String {
        #if DEBUG
            PrefKeys.storePrefix + "cc.subscription-copies.dev." + activeCalendarId
        #else
            "cc.subscription-copies." + activeCalendarId
        #endif
    }
}

/// Device-local IDs, shared feed addresses, attendees, notes and conference
/// links never enter a display copy. Event IDs use the same one-way mapping
/// on the source so its live rows take precedence over the cached rows.
enum SubscriptionCopy {
    typealias Copy = ExternalCalendarSnapshot
    static func appleKey(_ id: String) -> String {
        Copy.opaqueID("apple", id)
    }

    static func feedKey(_ key: String) -> String {
        Copy.opaqueID("ics", key)
    }

    static func appleOccurrence(_ e: FetchedAppleEvent, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: e.start)
        let suffix = String(format: "%04d%02d%02d-%02d%02d", c.year ?? 0, c.month ?? 1,
                            c.day ?? 1, c.hour ?? 0, c.minute ?? 0)
        return "apple-" + e.uid + "-" + suffix
    }

    static func floatingDate(_ date: Date, calendar: Calendar) -> Date {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return DeadlineTZ.instant(components.year ?? 0, (components.month ?? 1) - 1, components.day ?? 1, 0)
    }

    @MainActor
    static func apple(_ events: [FetchedAppleEvent], source: AppleCalendarInfo,
                      range: Range<Date>, now: Date = Date()) -> Copy {
        let cal = Calendar(identifier: .gregorian)
        var seen = Set<String>()
        let rows = events.compactMap { event -> Copy.Event? in
            guard event.calendarId == source.id else { return nil }
            let id = Copy.opaqueID("import", appleOccurrence(event, calendar: cal))
            guard seen.insert(id).inserted else { return nil }
            let start = event.allDay ? floatingDate(event.start, calendar: cal) : event.start
            let end = event.allDay ? floatingDate(event.end, calendar: cal) : event.end
            return Copy.Event(id: id, title: event.title, start: start,
                              end: max(start.addingTimeInterval(event.allDay ? 86400 : 60), end),
                              allDay: event.allDay, location: event.location,
                              color: CalendarEngine.nearestEventColor(event.colorHex))
        }
        return Copy(provider: .apple, accountID: Copy.opaqueID("eventkit", source.id),
                    calendarID: appleKey(source.id), title: source.title, receivedAt: now,
                    from: range.lowerBound, to: range.upperBound, events: rows)
    }

    /// Interpret the feed importer's local wall dates in the original zone.
    /// DATE spans always keep floating midnight and an exclusive upper bound.
    static func feed(key: String, title: String?, events: [TimedEvent], bands: [BandEvent],
                     years: ClosedRange<Int>, color: String?, now: Date = Date()) -> Copy {
        var rows = [Copy.Event]()
        let utc = CalendarEntryDraft.calendar
        var local = Calendar(identifier: .gregorian)
        var seen = Set<String>()
        for e in events {
            let id = Copy.opaqueID("import", e.id)
            guard seen.insert(id).inserted else { continue }
            local.timeZone = TimeZone(identifier: DeadlineTZ.iana(e.anchorTz ?? "auto")) ?? .current
            func date(_ hour: Double) -> Date? {
                let wall = DeadlineTZ.instant(e.year, e.month, e.day, hour)
                return local.date(from: utc.dateComponents([.year, .month, .day, .hour, .minute], from: wall))
            }
            guard let start = date(e.startHour), let end = date(e.endHour) else { continue }
            rows.append(Copy.Event(id: id, title: e.title, start: start, end: max(start.addingTimeInterval(60), end),
                                   color: color ?? e.color))
        }
        for b in bands {
            let id = Copy.opaqueID("import", b.id)
            guard seen.insert(id).inserted else { continue }
            rows.append(Copy.Event(id: id, title: b.title,
                                   start: DeadlineTZ.instant(b.year, b.month, b.startDay, 0),
                                   end: DeadlineTZ.instant(b.year, b.month, b.endDay + 1, 0),
                                   allDay: true, color: color ?? b.color))
        }
        let displayName = title.flatMap { $0.isEmpty || $0.contains("://") ? nil : $0 } ?? "Calendar feed"
        return Copy(provider: .ics, accountID: Copy.opaqueID("subscription", key), calendarID: feedKey(key),
                    title: displayName, receivedAt: now, from: DeadlineTZ.instant(years.lowerBound, 0, 1, 0),
                    to: DeadlineTZ.instant(years.upperBound + 1, 0, 1, 0), events: rows)
    }
}
