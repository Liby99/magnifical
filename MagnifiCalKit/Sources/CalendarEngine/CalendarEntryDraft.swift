import CalendarGeometry
import Foundation

/// Detached editor state. A Date here encodes a wall clock in GMT, matching
/// DeadlineTZ.instant. Display the pickers with a Gregorian calendar and GMT.
/// Changing devices/timezones must not move the source event.
public struct CalendarEntryDraft: Equatable, Sendable, Identifiable {
    public enum Kind: String, CaseIterable, Sendable {
        case timed = "Event"
        case band = "All-day"
        case deadline = "Deadline"
    }

    public let calendarID: String
    public let source: String?
    public let id: String
    public var kind: Kind
    public var title: String
    public var start: Date
    public var end: Date
    public var color: String
    public var notes: String
    public var track: Int
    public var zone: String
    public var recurrence: Repeat?

    public static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        return cal
    }

    public var validationMessage: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a title."
        }
        if kind != .band {
            guard TimeZone(identifier: DeadlineTZ.iana(zone)) != nil else { return "Select a valid time zone." }
            guard DeadlineTZ.resolvedInstant(start, in: zone) != nil else {
                return "The clock skips this time in the selected time zone. Choose another start time."
            }
            if kind == .timed, DeadlineTZ.resolvedInstant(end, in: zone) == nil {
                return "The clock skips this time in the selected time zone. Choose another end time."
            }
        }
        let dayCount = span
        switch kind {
        case .timed:
            if end <= start || end.timeIntervalSince(start) < 60 {
                return "End at least one minute after the start."
            }
            if end.timeIntervalSince(start) > 86400 {
                return "Use All-day for events longer than 24 hours."
            }
        case .band:
            if dayCount < 0 {
                return "The last day must be on or after the first day."
            }
            if !(0 ... 3).contains(track) {
                return "Select a lane."
            }
        case .deadline:
            break
        }
        if let rule = recurrence {
            if let until = rule.until, until < startISO {
                return "Choose a repeat end on or after the start."
            }
            if rule.kind == "weekdays", rule.days?.isEmpty != false {
                return "Select a weekday."
            }
        }
        return nil
    }

    var span: Int {
        let cal = Self.calendar
        return cal.dateComponents([.day], from: cal.startOfDay(for: start), to: cal.startOfDay(for: end)).day ?? 0
    }

    public var startISO: String {
        let c = Self.calendar.dateComponents([.year, .month, .day], from: start)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

public enum DraftError: LocalizedError, Equatable {
    case changed, calendarChanged, invalid(String)
    public var errorDescription: String? {
        switch self {
        case .changed: "This item changed on another device. Copy your edits before reopening it."
        case .calendarChanged: "The active calendar changed. Reopen the original calendar to edit this item."
        case let .invalid(message): message
        }
    }
}

public extension CalendarEngine {
    func newEntry(on date: YMD? = nil, hour: CGFloat = 9) -> CalendarEntryDraft {
        let y = chrome.year, m = chrome.displayFocus
        let fallback = YMD(y, m, max(1, min(daysInMonth(y, m), chrome.displayDom)))
        let date = date ?? fallback
        let start = DeadlineTZ.instant(date.year, date.month, date.day, hour)
        return CalendarEntryDraft(calendarID: activeCalendarId, source: nil, id: "new-" + UUID().uuidString,
                                  kind: .timed, title: "", start: start, end: start.addingTimeInterval(3600),
                                  color: "blue", notes: "", track: 0, zone: anchorNow)
    }

    /// Edit the source (including a series' base date), never a display ghost or provider projection.
    func entryDraft(for boxID: String) -> CalendarEntryDraft? {
        let id = sourceId(of: boxID)
        guard !isImported(id) else { return nil }
        func draft(_ kind: CalendarEntryDraft.Kind, _ title: String, _ color: String, _ start: Date,
                   _ end: Date, track: Int = 0, zone: String? = nil) -> CalendarEntryDraft {
            CalendarEntryDraft(calendarID: activeCalendarId, source: id, id: id, kind: kind,
                               title: title, start: start, end: end, color: color, notes: notes(id),
                               track: track, zone: zone ?? anchorNow, recurrence: repeatRule(id))
        }
        if let t = items.events.first(where: { $0.id == id }) {
            return draft(.timed, t.title, t.color, DeadlineTZ.instant(t.year, t.month, t.day, t.startHour),
                         DeadlineTZ.instant(t.year, t.month, t.day, t.endHour), zone: t.anchorTz)
        }
        if let b = items.bands.first(where: { $0.id == id }) {
            return draft(.band, b.title, b.color, DeadlineTZ.instant(b.year, b.month, b.startDay, 0),
                         DeadlineTZ.instant(b.year, b.month, b.endDay, 0), track: b.track)
        }
        if let d = items.deadlines.first(where: { $0.id == id }) {
            let date = DeadlineTZ.instant(d.year, d.month, d.day, d.hour)
            return draft(.deadline, d.title, d.color, date, date, zone: d.anchorTz)
        }
        return nil
    }

    /// Apply the validated body, notes and recurrence as one edit. Works even
    /// without connectivity. Reject stale forms, including after a remote delete.
    @discardableResult
    func saveEntry(_ draft: CalendarEntryDraft, original: CalendarEntryDraft) throws -> String {
        if let issue = syncMonitor.storageIssue, issue == .unreadable { throw DraftError.invalid(issue.message) }
        guard draft.calendarID == activeCalendarId else { throw DraftError.calendarChanged }
        guard draft.id == original.id, draft.source == original.source else { throw DraftError.changed }
        if let source = original.source {
            guard original.kind == draft.kind, entryDraft(for: source) == original else { throw DraftError.changed }
        } else if kind(of: draft.id) != nil {
            throw DraftError.changed
        }
        if let error = draft.validationMessage {
            throw DraftError.invalid(error)
        }
        let cal = CalendarEntryDraft.calendar
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: draft.start)
        guard let y = c.year, let month = c.month, let d = c.day else { throw DraftError.invalid("Invalid date.") }
        let m = month - 1, id = draft.id
        let hour = CGFloat(c.hour ?? 0) + CGFloat(c.minute ?? 0) / 60
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let color = draft.color
        let repeatData = try draft.recurrence.map { try JSONEncoder().encode($0) }
        commitTxn()
        beginTxn()
        func set<T: Identifiable>(_ rows: inout [T], _ item: T) where T.ID == String {
            if let i = rows.firstIndex(where: { $0.id == id }) {
                rows[i] = item
            } else {
                rows.append(item)
            }
        }
        switch draft.kind {
        case .timed:
            let duration = CGFloat(draft.end.timeIntervalSince(draft.start)) / 3600
            set(&items.events, TimedEvent(id: id, year: y, month: m, day: d, startHour: hour, endHour: hour + duration,
                                          title: title, color: color, anchorTz: DeadlineTZ.concrete(draft.zone)))
        case .band:
            set(&items.bands, BandEvent(id: id, year: y, month: m, track: draft.track, startDay: d,
                                        endDay: d + draft.span, title: title, color: color))
        case .deadline:
            set(&items.deadlines, Deadline(id: id, year: y, month: m, day: d, hour: hour,
                                           title: title, color: color, anchorTz: DeadlineTZ.concrete(draft.zone)))
        }
        var rich = items.richById[id] ?? RichFields()
        rich.notes = draft.notes.isEmpty ? nil : draft.notes
        rich.repeatJSON = repeatData.flatMap { String(data: $0, encoding: .utf8) }
        items.richById[id] = rich
        syncTagCache(id)
        select(id)
        commitTxn()
        flushPendingEdits()
        return id
    }

    /// Text stays in the editor until Save. A stale note never overwrites another device’s work.
    func saveScopeNote(key: String, calendarID: String, original: String, text: String) throws {
        if let issue = syncMonitor.storageIssue, issue == .unreadable { throw DraftError.invalid(issue.message) }
        guard activeCalendarId == calendarID else { throw DraftError.calendarChanged }
        guard dailyNote(key) == original else { throw DraftError.changed }
        guard original != text else { return }
        undoableEdit { setDailyNote(key, text) }
        flushPendingEdits()
    }
}
