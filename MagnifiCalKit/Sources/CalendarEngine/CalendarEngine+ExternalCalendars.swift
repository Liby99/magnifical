import CalendarGeometry
import Foundation

extension CalendarEngine {
    public func isProviderEvent(_ id: String) -> Bool {
        providerCalendars.provenance(sourceId(of: id)) != nil
    }

    /// Install the display layer before provider checks or CloudKit startup.
    /// A cold launch with no network or provider login still has complete data.
    func restoreExternalCalendars() {
        let calendar = activeCalendarId
        externalMirrors = ExternalMirrorStore(folder: calendarDir(calendar)
            .appendingPathComponent("display-copies", isDirectory: true))
        syncMonitor.resumingExternalCalendars.removeAll()
        onExternalCalendarSnapshot = { [weak self] snapshot in
            guard let self, self.activeCalendarId == calendar else { return }
            self.acceptExternalCalendar(snapshot)
        }
        onRemoveExternalCalendar = { [weak self] id in
            guard let self, self.activeCalendarId == calendar, !self.cloudReadOnly else { return }
            defer { self.syncMonitor.externalStoreError = self.externalMirrors.storageIssue }
            if let record = self.externalMirrors.remove(id) {
                self.externalCopiesChanged()
                self.onLocalChange?([record.name], [])
            }
        }
        externalCopiesChanged()
    }

    func acceptExternalCalendar(_ snapshot: ExternalCalendarSnapshot) {
        defer { syncMonitor.externalStoreError = externalMirrors.storageIssue }
        let resume = syncMonitor.resumingExternalCalendars.remove(snapshot.id) != nil
        guard !cloudReadOnly, let record = externalMirrors.publish(snapshot, resume: resume) else { return }
        externalCopiesChanged()
        onLocalChange?([record.name], [])
    }

    func externalCopiesChanged() {
        let records = externalMirrors.records
        syncMonitor.externalSnapshots = records.compactMap(\.snapshot).sorted { $0.id < $1.id }
        syncMonitor.removedExternalCalendars = Dictionary(uniqueKeysWithValues: records.compactMap {
            $0.snapshot == nil ? ($0.calendarID, $0.changedAt) : nil
        })
        syncMonitor.externalPending = externalMirrors.pending.count
        syncMonitor.externalStoreError = externalMirrors.storageIssue
        refreshExternalDisplay()
    }

    func refreshExternalDisplay() {
        imported.events.removeAll { $0.id.hasPrefix("external-") }
        imported.bands.removeAll { $0.id.hasPrefix("external-") }
        let sources = externalSnapshots
        let count = sources.reduce(0) { $0 + $1.events.count }
        if count > 0 {
            // Native rows take precedence. One set also deduplicates the remaining
            // provider occurrences, preserving first-seen order across all sources.
            var seen = Set<String>(minimumCapacity: imported.events.count + imported.bands.count + count)
            for event in imported.events {
                seen.insert(ExternalCalendarSnapshot.opaqueID("import", event.id))
            }
            for band in imported.bands {
                seen.insert(ExternalCalendarSnapshot.opaqueID("import", band.id))
            }
            let zone = DeadlineTZ.concrete(mainTz)
            var rows = ExternalDisplayRows()
            for source in sources {
                for event in source.events where seen.insert(event.id).inserted {
                    rows.append(event, zone: zone)
                }
            }
            imported.events += rows.timed
            imported.bands += rows.bands
        }
        caches.editGen &+= 1
        caches.deadlineGen &+= 1
        chrome.contentRevision &+= 1
        if let id = selectedId, id.hasPrefix("external-"), !itemExists(sourceId(of: id)) {
            select(nil)
        }
        onExternalDataChange?()
        wake()
    }

    func refreshAfterYearChange() {
        externalRefreshTask?.cancel()
        guard !Self.isDemoMode, ProcessInfo.processInfo.environment["CC_DEMO_DATADIR"] == nil else { return }
        externalRefreshTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self else { return }
            self.refreshProviderCalendars()
            self.importAppleCalendar()
            if let urls = self.icsFeedURLs?() {
                self.importICSFeeds(urls: urls)
            }
        }
    }
}

/// Convert absolute provider instants exactly once for a particular display
/// zone. All-day values are floating dates and must not shift across zones.
struct ExternalDisplayRows {
    var timed: [TimedEvent] = []
    var bands: [BandEvent] = []

    /// A local clock reading, independent of the length of the particular day.
    /// Resolve the GMT offset at each endpoint, even when both are on the same date.
    private struct Clock {
        let dayKey: Double
        let hour: Double
        let offset: Int

        init(_ instant: Date, calendar: Calendar) {
            offset = calendar.timeZone.secondsFromGMT(for: instant)
            let utc = instant.timeIntervalSinceReferenceDate
            let wall = utc + Double(offset)
            dayKey = floor(wall / 86400)
            // Whole-second timestamps can be decomposed without an ICU calendar
            // query. Keep the same hour + minute + second evaluation order.
            let h, m, s: Int
            if utc.rounded() == utc, let seconds = Int(exactly: wall - dayKey * 86400) {
                h = seconds / 3600
                m = seconds / 60 % 60
                s = seconds % 60
            } else {
                let fields = calendar.dateComponents([.hour, .minute, .second], from: instant)
                h = fields.hour ?? 0
                m = fields.minute ?? 0
                s = fields.second ?? 0
            }
            hour = Double(h) + Double(m) / 60 + Double(s) / 3600
        }
    }

    private struct Day {
        let year, month, day: Int
        let bounds: DateInterval
    }

    // These tables live for one refresh only. Keep the zone's actual
    // short, long and skipped days when the local offset changes.
    private var days: [Double: Day] = [:]
    private var yearEnds: [Int: Date] = [:]
    private var anchor: String?
    private var local = Calendar(identifier: .gregorian)
    private static let floating: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }()

    private func bounds(containing start: Date, clock: Clock) -> DateInterval? {
        let zone = local.timeZone
        let midnight = Date(timeIntervalSinceReferenceDate: clock.dayKey * 86400 - Double(clock.offset))
        let next = midnight.addingTimeInterval(86400)
        let before = midnight.addingTimeInterval(-1)
        // Ordinary days occupy exactly 24 hours between local midnights.
        // Ask Calendar to resolve any nearby transitions (including changes to
        // the base offset), rather than assuming the day starts at 00:00.
        if midnight <= start, start < next,
           zone.secondsFromGMT(for: before) == clock.offset, zone.secondsFromGMT(for: next) == clock.offset,
           zone.nextDaylightSavingTimeTransition(after: before).map({ $0 > next }) ?? true {
            return DateInterval(start: midnight, end: next)
        }
        guard let interval = local.dateInterval(of: .day, for: start) else { return nil }
        if interval.end > start {
            return interval
        }
        // A rollback just after midnight can repeat the tail of yesterday.
        // Calendar may return the *first* midnight, now in the past. Check the
        // civil date on both sides of the second midnight, and cache only this
        // repeated stretch so an earlier meeting still uses the first one.
        let fields: Set<Calendar.Component> = [.year, .month, .day]
        let today = local.dateComponents(fields, from: start)
        guard start < next,
              local.dateComponents(fields, from: next.addingTimeInterval(-1)) == today,
              local.dateComponents(fields, from: next) != today else { return nil }
        return DateInterval(start: start, end: next)
    }

    private mutating func day(containing start: Date, clock: Clock) -> Day? {
        let key = clock.dayKey
        if let day = days[key], day.bounds.start <= start, start < day.bounds.end {
            return day
        }
        let c = local.dateComponents([.year, .month, .day], from: start)
        guard let y = c.year, let m = c.month, let d = c.day,
              let interval = bounds(containing: start, clock: clock), interval.end > start else { return nil }
        let day = Day(year: y, month: m, day: d, bounds: interval)
        days[key] = day
        return day
    }

    mutating func append(_ row: ExternalCalendarSnapshot.Event, zone: String) {
        guard row.start < row.end else { return }
        if row.allDay {
            return appendFloating(row)
        }
        let zone = DeadlineTZ.concrete(zone)
        if anchor != zone {
            anchor = zone
            local.timeZone = TimeZone(identifier: DeadlineTZ.iana(zone)) ?? .gmt
            days.removeAll(keepingCapacity: true)
        }
        var start = row.start
        while start < row.end {
            let clock = Clock(start, calendar: local)
            guard let d = day(containing: start, clock: clock) else { return }
            let next = min(row.end, d.bounds.end)
            let from = clock.hour
            let to = next == d.bounds.end ? 24 : Clock(next, calendar: local).hour
            // A fall-back clock can repeat a wall hour. Preserve a visible duration in that hour.
            let until = to > from ? to : min(24, from + next.timeIntervalSince(start) / 3600)
            let id = start == row.start ? row.boxID : row.boxID + "-\(d.year)-\(d.month)-\(d.day)"
            timed.append(TimedEvent(id: id, year: d.year, month: d.month - 1, day: d.day,
                                    startHour: from, endHour: until, title: row.title,
                                    color: row.color, anchorTz: zone))
            start = next
        }
    }

    private mutating func appendFloating(_ row: ExternalCalendarSnapshot.Event) {
        var start = row.start
        while start < row.end {
            let c = Self.floating.dateComponents([.year, .month, .day], from: start)
            guard let y = c.year, let month = c.month, let day = c.day else { return }
            if yearEnds[y] == nil {
                yearEnds[y] = Self.floating.date(from: DateComponents(year: y + 1, month: 1, day: 1))
            }
            guard let limit = yearEnds[y] else { return }
            let next = min(row.end, limit)
            guard next > start else { return }
            // Floating GMT dates have fixed-length days. Preserve the calendar
            // calculation for legacy spans containing a partial day.
            let span = next.timeIntervalSince(start) / 86400
            let length = Int(exactly: span) ?? Self.floating.dateComponents([.day], from: start, to: next).day ?? 1
            let id = start == row.start ? row.boxID : row.boxID + "-\(y)-\(month)-\(day)"
            bands.append(BandEvent(id: id, year: y, month: month - 1, track: 0, startDay: day,
                                   endDay: day + max(0, length - 1), title: row.title, color: row.color))
            start = next
        }
    }
}
