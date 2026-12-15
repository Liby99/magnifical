import CalendarGeometry
import Foundation

/// A preview and the editor it opens share the same source and original text.
/// Occurrence annotations use the Mac's canonical key, even on a multi-day tail.
public struct CalendarNoteDraft: Equatable, Sendable, Identifiable {
    public let id: String
    public let text: String
    public let calendarID: String
    fileprivate let entry: CalendarEntryDraft?
    fileprivate let occurrence: String?
}

public extension CalendarEngine {
    func scopeNoteDraft(key: String) -> CalendarNoteDraft {
        CalendarNoteDraft(id: key, text: dailyNote(key), calendarID: activeCalendarId, entry: nil, occurrence: nil)
    }

    /// Imported events have no local entry draft. Their read-only contents
    /// cannot be modified by tapping a checkbox in the event preview.
    func itemNoteDraft(for boxID: String, occurrence: Bool = false) -> CalendarNoteDraft? {
        guard let entry = entryDraft(for: boxID), !occurrence || entry.recurrence != nil else { return nil }
        let key = occurrence ? occurrenceKey(of: boxID) : nil
        let text = key.map { occNote(entry.id, $0) } ?? entry.notes
        return CalendarNoteDraft(id: key ?? entry.id, text: text, calendarID: activeCalendarId,
                                 entry: entry, occurrence: key)
    }

    func saveNote(_ draft: CalendarNoteDraft, text: String) throws {
        guard !cloudReadOnly else { throw DraftError.invalid("This calendar is read-only.") }
        guard let entry = draft.entry else {
            try saveScopeNote(key: draft.id, calendarID: draft.calendarID, original: draft.text, text: text)
            return
        }
        if let issue = syncMonitor.storageIssue, issue == .unreadable {
            throw DraftError.invalid(issue.message)
        }
        guard activeCalendarId == draft.calendarID else { throw DraftError.calendarChanged }
        guard itemNoteDraft(for: draft.id, occurrence: draft.occurrence != nil) == draft else {
            throw DraftError.changed
        }
        guard draft.text != text else { return }
        undoableEdit { applyTodoNote(eventId: entry.id, occKey: draft.occurrence, value: text) }
        flushPendingEdits()
    }

    /// Use the rendered note's original line numbering. Code fences, blank
    /// lines and duplicate task names must not move the destination.
    func toggleNoteTask(_ draft: CalendarNoteDraft, line: Int, stamp: String) throws {
        guard let next = TodoIndex.toggleTodoLine(draft.text, line: line, stamp: stamp),
              ManagedNote.splitNote(next).managed == ManagedNote.splitNote(draft.text).managed else {
            throw DraftError.changed
        }
        try saveNote(draft, text: next)
    }
}
