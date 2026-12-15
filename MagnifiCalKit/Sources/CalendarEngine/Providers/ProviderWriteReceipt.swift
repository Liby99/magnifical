import Foundation

/// Keep provider write IDs and versions local, and verify the resulting calendar
/// before it can replace the screen, advance a cursor, or navigate to an event.
struct ProviderWriteReceipt: Sendable {
    let sourceID: String
    let version: String?
    let draft: ProviderEventDraft
    let deleting: Bool

    func confirmedID(in window: ProviderWindow) throws -> String? {
        let original = draft.original
        let expectedID = original?.row.id ?? ExternalCalendarSnapshot.opaqueID(window.calendar.id, sourceID)
        if deleting {
            guard window.events[sourceID] == nil,
                  !window.events.values.contains(where: { $0.row.id == expectedID }) else {
                throw ProviderFailure.staleReadback
            }
            return nil
        }
        guard let event = window.events[sourceID], event.row.id == expectedID,
              version == nil || version == event.version,
              event.row.title == draft.title, (event.row.location ?? "") == draft.location,
              event.row.allDay == draft.allDay,
              abs(event.row.start.timeIntervalSince(draft.start)) < 0.001,
              abs(event.row.end.timeIntervalSince(draft.end)) < 0.001 else {
            throw ProviderFailure.staleReadback
        }
        // A changed occurrence must no longer present the pre-edit version.
        if let original, event.row != original.row, event.version == original.version {
            throw ProviderFailure.staleReadback
        }
        return event.row.boxID
    }
}
