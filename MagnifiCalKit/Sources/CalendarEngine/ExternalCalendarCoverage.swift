import Foundation

extension ExternalCalendarSnapshot {
    /// Half-open dates, sorted and disjoint. A missing interval has never
    /// been fetched. An empty interval of events may be a confirmed deletion.
    struct RefreshWindow: Codable, Equatable, Sendable {
        let from: Date
        var to: Date
        let refreshed: Date
    }

    private var windows: [RefreshWindow] {
        refreshWindows ?? [RefreshWindow(from: from, to: to, refreshed: receivedAt)]
    }

    public var oldestRefresh: Date {
        refreshWindows?.map(\.refreshed).min() ?? receivedAt
    }

    public var coverageGaps: [DateInterval] {
        guard let refreshWindows else { return [] }
        return zip(refreshWindows, refreshWindows.dropFirst()).compactMap { a, b in
            a.to < b.from ? DateInterval(start: a.to, end: b.from) : nil
        }
    }

    var validCoverage: Bool {
        guard from < to, from.timeIntervalSince1970.isFinite, to.timeIntervalSince1970.isFinite,
              receivedAt.timeIntervalSince1970.isFinite else { return false }
        guard let refreshWindows else { return true }
        guard refreshWindows.first?.from == from, refreshWindows.last?.to == to,
              refreshWindows.map(\.refreshed).max() == receivedAt else { return false }
        var last = from
        for window in refreshWindows {
            guard last <= window.from, window.from < window.to,
                  window.refreshed.timeIntervalSince1970.isFinite else { return false }
            last = window.to
        }
        return true
    }

    /// Two devices can discover the same events in a different page order.
    /// Avoid publishing a new revision solely to reorder identical events.
    func sameDisplay(as other: Self) -> Bool {
        guard provider == other.provider, accountID == other.accountID, id == other.id,
              title == other.title, receivedAt == other.receivedAt, from == other.from, to == other.to,
              refreshWindows == other.refreshWindows, events.count == other.events.count else { return false }
        return events == other.events || Set(events) == Set(other.events)
    }

    /// Prefer the latest *covering fetch* for each interval. Receiving a copy
    /// refreshed in January must not make its older June data authoritative.
    func preservingOtherDates(from previous: Self?) -> Self {
        guard let previous, previous.id == id, previous.accountID == accountID, previous.provider == provider,
              validCoverage, previous.validCoverage else { return self }
        if refreshWindows == nil, from <= previous.from, to >= previous.to, receivedAt >= previous.receivedAt {
            return self
        }
        let current = windows
        let old = previous.windows
        let combined = Self.union(current, old)
        let olderRows = previous.events
        var rows = [Event]()
        rows.reserveCapacity(max(events.count, olderRows.count))
        var selected = [String: (index: Int, refreshed: Date)]()
        selected.reserveCapacity(rows.capacity)

        /// A newer complete response that overlaps an event but omits it
        /// denotes a removal. A moved occurrence keeps its stable opaque ID.
        func collect(_ events: [Event], own: [RefreshWindow], other: [RefreshWindow], fallback: Date,
                     preferOnTie: Bool) {
            for event in events {
                let stamp = Self.latest(own, covering: event) ?? fallback
                if let otherStamp = Self.latest(other, covering: event),
                   otherStamp > stamp || (otherStamp == stamp && !preferOnTie) {
                    continue
                }
                if let existing = selected[event.id] {
                    guard stamp > existing.refreshed else { continue }
                    rows[existing.index] = event
                    selected[event.id] = (existing.index, stamp)
                } else {
                    selected[event.id] = (rows.count, stamp)
                    rows.append(event)
                }
            }
        }
        collect(events, own: current, other: old, fallback: receivedAt, preferOnTie: true)
        collect(olderRows, own: old, other: current, fallback: previous.receivedAt, preferOnTie: false)
        var copy = Self(provider: provider, accountID: accountID, calendarID: calendarID, title: title,
                        receivedAt: max(receivedAt, previous.receivedAt),
                        from: min(from, previous.from), to: max(to, previous.to), events: rows)
        if combined.count > 1 {
            copy.refreshWindows = combined
        }
        return copy
    }

    private static func latest(_ windows: [RefreshWindow], covering event: Event) -> Date? {
        var low = 0
        var high = windows.count
        while low < high {
            let mid = (low + high) / 2
            if windows[mid].to <= event.start {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var date: Date?
        for window in windows[low...] {
            if window.from >= event.end {
                break
            }
            date = max(date ?? window.refreshed, window.refreshed)
        }
        return date
    }

    private static func union(_ a: [RefreshWindow], _ b: [RefreshWindow]) -> [RefreshWindow] {
        let boundaries = Set((a + b).flatMap { [$0.from, $0.to] }).sorted()
        var left = a[...], right = b[...]
        var result = [RefreshWindow]()
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            while let w = left.first, w.to <= start {
                left.removeFirst()
            }
            while let w = right.first, w.to <= start {
                right.removeFirst()
            }
            var stamp: Date?
            if let w = left.first, w.from <= start {
                stamp = w.refreshed
            }
            if let w = right.first, w.from <= start {
                stamp = max(stamp ?? w.refreshed, w.refreshed)
            }
            guard let stamp else { continue }
            if let last = result.last, last.to == start, last.refreshed == stamp {
                result[result.count - 1].to = end
            } else {
                result.append(RefreshWindow(from: start, to: end, refreshed: stamp))
            }
        }
        return result
    }
}
