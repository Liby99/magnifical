import CalendarGeometry
import Foundation
import WatchCalendarCore

/// Cheap to observe on the phone. No per-frame scroll or animation state.
/// An unavailable phone account retains the last copy. A confirmed sign-out
/// must invalidate it, even if the phone's local store still contains data.
public struct WatchCalendarChange: Equatable, Sendable {
    public enum Access: Sendable { case wait, clear, publish }

    public let access: Access
    fileprivate let scope: String
    fileprivate let zone: String
    fileprivate let revision: Int
    fileprivate let generation: UInt64
    fileprivate let fetched: Date?
    fileprivate let busy: Bool
    fileprivate let incomplete: Bool
}

public extension CalendarEngine {
    var watchCalendarChange: WatchCalendarChange {
        let access: WatchCalendarChange.Access = switch syncMonitor.account {
        case .differentAccount, .signedOut: .clear
        case .resolving, .unavailable: .wait
        case .connected, .localOnly:
            cloudAccountScope == nil ? .wait : .publish
        }
        let scope = ExternalCalendarSnapshot.opaqueID("WatchCalendar.scope.v1", PrefKeys.storePrefix,
                                                      cloudAccountScope ?? "", activeCalendarId)
        let uncertain = syncMonitor.syncIssue != nil || syncMonitor.externalStoreError ||
            syncMonitor.totalPending > 0 || !providerCalendars.problems.isEmpty
        return WatchCalendarChange(access: access, scope: scope, zone: DeadlineTZ.iana(mainTz),
                                   revision: chrome.contentRevision, generation: displayGen,
                                   fetched: syncMonitor.lastSyncedAt,
                                   busy: syncMonitor.isSyncing || providerCalendars.isBusy, incomplete: uncertain)
    }

    /// Snapshot the same filtered, recurrence-expanded display the phone uses.
    /// Never include promoted bars, hidden layers, deadlines, notes or task fields.
    /// The parent rechecks the change token after the expensive work off actor.
    func watchProjection(focusing requested: Int? = nil, now: Date = Date()) -> WatchCalendarProjection? {
        let change = watchCalendarChange
        guard change.access == .publish, colorPreview == nil, drag == nil,
              let zone = TimeZone(identifier: change.zone) else { return nil }
        var clock = Calendar(identifier: .gregorian)
        clock.timeZone = zone
        let center = requested.flatMap { clock.watchDate($0) } ?? clock.startOfDay(for: now)
        let year = clock.component(.year, from: center)
        guard (1 ... 9998).contains(year),
              let bounds = clock.dateInterval(of: .year, for: center),
              let start = clock.date(byAdding: .day, value: -15, to: center),
              let end = clock.date(byAdding: .day, value: 16, to: center) else { return nil }
        let horizon = DateInterval(start: min(start, bounds.start), end: max(end, bounds.end))
        var timed: [TimedEvent] = []
        var bands: [BandEvent] = []
        let years = clock.component(.year, from: horizon.start) ... clock.component(
            .year,
            from: horizon.end.addingTimeInterval(-1)
        )
        for y in years {
            let eventFlags = eventBadges(for: y)
            timed += displayEvents(for: y).filter { eventFlags[$0.id]?.contains(.hidden) != true }
            if y == years.lowerBound {
                // Items starting on the previous calendar's last night can
                // still occupy January 1. The day index includes this carry.
                let known = Set(timed.map(\.id))
                timed += eventsOn(y, 0, 1)
                    .filter { !known.contains($0.id) && eventFlags[$0.id]?.contains(.hidden) != true }
            }
            let flags = bandBadges(for: y)
            bands += displayBands(for: y).filter {
                flags[$0.id, default: []].isDisjoint(with: [.promoted, .hidden])
            }
        }
        let sources = externalSnapshots
        let available = Set(sources.map(\.id))
        let missing = providerCalendars.accounts.contains { !$0.selected.keys.allSatisfy(available.contains) }
        // A local-only import with no snapshot has no verified coverage window.
        let unverified = imported.events.contains { !$0.id.hasPrefix("external-") } ||
            imported.bands.contains { !$0.id.hasPrefix("external-") }
        let checked = change.incomplete || change.busy || missing || unverified ? nil : change.fetched
        return WatchCalendarProjection(change: change, clock: clock, center: center,
                                       horizon: horizon, now: now, checkedAt: checked,
                                       timed: timed, bands: bands, sources: sources, localEvents: items.events)
    }
}

/// Immutable input for background projection. Only the returned wire value may
/// leave the phone. Imported event instants take precedence over split display rows.
public struct WatchCalendarProjection: Sendable {
    public let change: WatchCalendarChange
    let clock: Calendar
    let center: Date
    let horizon: DateInterval
    let now: Date
    let checkedAt: Date?
    let timed: [TimedEvent]
    let bands: [BandEvent]
    let sources: [ExternalCalendarSnapshot]
    let localEvents: [TimedEvent]

    private struct Interval {
        var start: Date
        var end: Date
        let title: String
        let slot: Int
        let allDay: Bool
    }

    private struct Day {
        let key: Int
        var color = 0
        var check: Date?
    }

    private func check(_ day: DateInterval) -> Date? {
        guard var oldest = checkedAt else { return nil }
        for source in sources {
            if let windows = source.refreshWindows {
                var cursor = day.start
                for window in windows where window.to > cursor && window.from < day.end {
                    guard window.from <= cursor else { return nil }
                    cursor = window.to
                    oldest = min(oldest, window.refreshed)
                    if cursor >= day.end {
                        break
                    }
                }
                guard cursor >= day.end else { return nil }
            } else {
                guard source.from <= day.start, source.to >= day.end else { return nil }
                oldest = min(oldest, source.receivedAt)
            }
        }
        return oldest
    }

    public func snapshot(senderID: String, revision: UInt64) throws -> WatchCalendarSnapshot {
        var days: [Day] = []
        var indexes: [Int: Int] = [:]
        var cursor = horizon.start
        while cursor < horizon.end, let range = clock.dateInterval(of: .day, for: cursor), range.end > cursor {
            let key = clock.watchDateKey(cursor)
            indexes[key] = days.count
            days.append(Day(key: key, check: check(range)))
            cursor = range.end
        }
        guard let focus = indexes[clock.watchDateKey(center)] else { throw WatchCalendarWire.Failure.invalidDay }

        var originals: [String: ExternalCalendarSnapshot.Event] = [:]
        for source in sources {
            for event in source.events where originals[event.id] == nil {
                originals[event.id] = event
            }
        }
        var entries: [String: Interval] = [:]
        func append(_ boxID: String, title: String, color: String, allDay: Bool, start: Date?, end: Date?, day: Int) {
            var begin = start
            var finish = end
            var identity = occurrenceKey(of: boxID)
            if boxID.hasPrefix("external-") {
                let key = String(boxID.dropFirst("external-".count).prefix(64))
                if let row = originals[key] {
                    identity = row.boxID
                    begin = row.allDay ? DeadlineTZ.resolvedInstant(row.start, in: change.zone) : row.start
                    finish = row.allDay ? DeadlineTZ.resolvedInstant(row.end, in: change.zone) : row.end
                }
            }
            guard let begin, let finish, finish > begin else {
                if let i = indexes[day] {
                    days[i].check = nil
                }
                return
            }
            guard begin < horizon.end, finish > horizon.start else { return }
            let key = (allDay ? "b:" : "t:") + identity
            if var previous = entries[key] {
                previous.start = min(previous.start, begin)
                previous.end = max(previous.end, finish)
                entries[key] = previous
            } else {
                entries[key] = Interval(start: begin, end: finish, title: title,
                                        slot: WatchCalendarPalette.slot(for: color), allDay: allDay)
            }
        }
        // A display clock has a single row for both 1:30s when the clocks
        // turn back. Resolve local meetings in the original anchor instead.
        let seeds = Dictionary(localEvents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for event in timed {
            let source = sourceId(of: event.id)
            let seed = seeds[source] ?? event
            var origin = YMD(seed.year, seed.month, seed.day)
            if seeds[source] != nil, event.id != source {
                let suffix = occurrenceKey(of: event.id).dropFirst(source.count + 1)
                let parts = suffix.split(separator: "-").compactMap { Int($0) }
                if parts.count == 3 {
                    origin = YMD(parts[0], parts[1], parts[2])
                }
            }
            let zone = seeds[source]?.anchorTz ?? change.zone
            let wall = DeadlineTZ.instant(origin.year, origin.month, origin.day, seed.startHour)
            let end = DeadlineTZ.instant(origin.year, origin.month, origin.day, seed.endHour)
            append(event.id, title: event.title, color: event.color, allDay: false,
                   start: DeadlineTZ.resolvedInstant(wall, in: zone),
                   end: DeadlineTZ.resolvedInstant(end, in: zone),
                   day: event.year * 10000 + (event.month + 1) * 100 + event.day)
        }
        for band in bands {
            let start = DeadlineTZ.instant(band.year, band.month, band.startDay, 0)
            let end = start.addingTimeInterval(Double(band.endDay - band.startDay + 1) * 86400)
            // A base crossing New Year gets a dated suffix only on the
            // January segment. Canonicalize the December half to the same key.
            let identity = sourceId(of: band.id) == band.id && !band.id.hasPrefix("external-")
                ? occKey(band.id, YMD(band.year, band.month, band.startDay)) : band.id
            append(identity, title: band.title, color: band.color, allDay: true,
                   start: DeadlineTZ.resolvedInstant(start, in: change.zone),
                   end: DeadlineTZ.resolvedInstant(end, in: change.zone),
                   day: band.year * 10000 + (band.month + 1) * 100 + band.startDay)
        }

        var intervals: [(distance: Int, value: WatchCalendarEvent)] = []
        for (key, item) in entries.sorted(by: { a, b in
            a.value.start == b.value.start ? a.key < b.key : a.value.start < b.value.start
        }) {
            let start = max(horizon.start, item.start)
            let end = min(horizon.end, item.end)
            guard let first = indexes[clock.watchDateKey(start)],
                  let last = indexes[clock.watchDateKey(end.addingTimeInterval(-0.001))], first <= last
            else { continue }
            for i in first ... last where days[i].color == 0 {
                days[i].color = item.slot
            }
            let distance = max(first - focus, focus - last, 0)
            guard distance <= 15 else { continue }
            let hash = ExternalCalendarSnapshot.opaqueID(change.scope, key)
            intervals.append((
                distance,
                WatchCalendarEvent(id: String(hash.prefix(32)), title: Self.shortTitle(item.title),
                                   start: item.start, end: item.end,
                                   color: item.slot, allDay: item.allDay)
            ))
        }

        // Never truncate a busy day into a deceptively free schedule. Drop
        // complete outer days until the encoded application context fits.
        for radius in [15, 7, 3, 1, 0, -1] {
            let selected = intervals.compactMap { $0.distance <= radius ? $0.value : nil }
            let marks = days.enumerated().map { index, day in
                WatchCalendarDay(date: day.key, activity: day.color,
                                 hasDetails: abs(index - focus) <= radius, checkedAt: day.check)
            }
            let value = WatchCalendarSnapshot(senderID: senderID, scopeID: change.scope, revision: revision,
                                              generatedAt: now, timeZoneID: change.zone, days: marks, events: selected)
            if try WatchCalendarWire.encode(value).count <= WatchCalendarWire.maxPayloadBytes {
                return value
            }
        }
        throw WatchCalendarWire.Failure.oversized
    }

    private static func shortTitle(_ title: String) -> String {
        let tokens = title.split(whereSeparator: \.isWhitespace).filter {
            !$0.contains("@") && !$0.contains("://") && !$0.lowercased().hasPrefix("www.")
        }
        return String(tokens.joined(separator: " ").prefix(80))
    }
}
