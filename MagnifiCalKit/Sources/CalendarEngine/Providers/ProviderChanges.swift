import Foundation

/// A complete read can disambiguate a bad delta. If the complete read is itself
/// ambiguous, leave both the previous display and its cursor intact.
struct AmbiguousProviderChanges: Error {}

/// Graph can deliver one item on multiple pages in any order. Keep raw write
/// IDs separate from logical recurrence slots until all pages have arrived.
struct ProviderChanges {
    private var updates: [String: ProviderOccurrence] = [:]
    private var sourcesBySlot: [String: String] = [:]
    private var removed = Set<String>()
    private var cancelledSlots = Set<String>()

    mutating func record(_ event: ProviderOccurrence) throws {
        let source = event.sourceID
        guard !removed.contains(source) else { throw AmbiguousProviderChanges() }
        if let prior = updates[source] {
            guard prior == event else { throw AmbiguousProviderChanges() }
            return
        }
        if let other = sourcesBySlot[event.row.id], let prior = updates[other] {
            // A complete view can include both the original expanded occurrence
            // and the moved exception. Prefer explicit modification times, then
            // the moved occurrence, regardless of pagination order.
            if let before = prior.modified, let after = event.modified, before != after {
                if before > after {
                    return
                }
            } else {
                guard prior.moved != event.moved else { throw AmbiguousProviderChanges() }
                if prior.moved {
                    return
                }
            }
            updates[other] = nil
        }
        updates[source] = event
        sourcesBySlot[event.row.id] = source
    }

    mutating func remove(_ source: String, slot: String) throws {
        guard updates[source] == nil else { throw AmbiguousProviderChanges() }
        removed.insert(source)
        cancelledSlots.insert(slot)
    }

    mutating func apply(to baseline: ProviderWindow?, incremental: Bool, in range: Range<Date>) throws
        -> [String: ProviderOccurrence] {
        if let baseline {
            if incremental, updates.isEmpty, removed.isEmpty {
                return baseline.events
            }
            for old in baseline.events.values {
                // A move may change the write ID. A cancelled old ID on a later
                // page cannot remove the corresponding live exception.
                if let source = sourcesBySlot[old.row.id] {
                    if let before = old.modified, let after = updates[source]?.modified, before > after {
                        throw AmbiguousProviderChanges()
                    }
                    continue
                }
                // A full read may validate previous modification dates, but
                // must not carry forward events absent from the new result.
                if !incremental || removed.contains(old.sourceID) || updates[old.sourceID] != nil {
                    continue
                }
                // A different cancelled ID for this slot can mean a fresh
                // cancellation or a replay of a previous move. Read the view
                // again instead of guessing whether to keep the saved row.
                guard !cancelledSlots.contains(old.row.id) else { throw AmbiguousProviderChanges() }
                updates[old.sourceID] = old
            }
        }
        // Filter only after reconciliation so a move out of the window still
        // displaces its original occurrence. Never publish the old and new IDs.
        for (id, event) in updates where event.row.start >= range.upperBound || event.row.end <= range.lowerBound {
            updates.removeValue(forKey: id)
        }
        return updates
    }
}
