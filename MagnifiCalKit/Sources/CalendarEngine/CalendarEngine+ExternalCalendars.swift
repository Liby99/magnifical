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
        let native = Set((imported.events.map(\.id) + imported.bands.map(\.id)).map {
            ExternalCalendarSnapshot.opaqueID("import", $0)
        })
        var rows = ExternalDisplayRows()
        var seen = Set<String>()
        for source in externalSnapshots {
            for event in source.events where !native.contains(event.id) && seen.insert(event.id).inserted {
                rows.append(event, zone: mainTz)
            }
        }
        imported.events += rows.timed
        imported.bands += rows.bands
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

    mutating func append(_ row: ExternalCalendarSnapshot.Event, zone: String) {
        guard row.start < row.end else { return }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = row.allDay ? .gmt : TimeZone(identifier: DeadlineTZ.iana(zone)) ?? .gmt
        var start = row.start
        let end = row.end
        while start < end {
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: start)
            guard let y = c.year, let month = c.month, let day = c.day else { return }
            let suffix = start == row.start ? "" : "-\(y)-\(month)-\(day)"
            let id = row.boxID + suffix
            if row.allDay {
                guard let limit = cal.date(from: DateComponents(year: y + 1, month: 1, day: 1)) else { return }
                let next = min(end, limit)
                guard next > start else { return }
                let length = cal.dateComponents([.day], from: start, to: next).day ?? 1
                bands.append(BandEvent(id: id, year: y, month: month - 1, track: 0, startDay: day,
                                       endDay: day + max(0, length - 1), title: row.title, color: row.color))
                start = next
            } else {
                guard let midnight = cal.dateInterval(of: .day, for: start)?.end, midnight > start else { return }
                let next = min(end, midnight)
                let from = Self.hour(c)
                let to = next == midnight ? 24 : Self.hour(cal.dateComponents([.hour, .minute, .second], from: next))
                // A fall-back clock can repeat a wall hour. Preserve a visible duration in that hour.
                let until = to > from ? to : min(24, from + next.timeIntervalSince(start) / 3600)
                timed.append(TimedEvent(id: id, year: y, month: month - 1, day: day,
                                        startHour: from, endHour: until, title: row.title,
                                        color: row.color, anchorTz: DeadlineTZ.concrete(zone)))
                start = next
            }
        }
    }

    private static func hour(_ c: DateComponents) -> Double {
        Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
    }
}
