import CalendarGeometry
import CryptoKit
import Foundation

/// A local comparison of the stored records behind one calendar. Compare before
/// filtering, shifting clocks or expanding a series, so two different views of
/// the same calendar agree. The result never carries event or note bodies.
public struct CalendarComparison: Equatable, Sendable {
    public struct Group: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let count: Int
        public let code: String
        public let gaps: Int
    }

    public let code: String
    public let local: [Group]
    public let copies: [Group]

    private struct DisplayCopy: Encodable {
        let from: Date
        let to: Date
        let gaps: [Date]
        let events: [ExternalCalendarSnapshot.Event]
    }

    /// Include every source and its fetched date ranges, even an empty source. The time of a
    /// successful fetch, transport revision and upload queue may legitimately differ by device.
    static func build(calendar: String, state: PersistedState,
                      sources: [ExternalCalendarSnapshot]) throws -> CalendarComparison {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var whole = SHA256()
        let scope = ExternalCalendarSnapshot.opaqueID("calendar-comparison-v1", calendar)
        whole.update(data: Data(scope.utf8))

        func code(_ digest: SHA256.Digest) -> String {
            let hex = digest.prefix(6).map { String(format: "%02X", $0) }
            return [hex[0 ..< 2].joined(), hex[2 ..< 4].joined(), hex[4 ..< 6].joined()].joined(separator: " ")
        }

        func group(_ id: String, _ name: String, count: Int, gaps: Int = 0,
                   body: some Encodable) throws -> Group {
            try Task.checkCancellation()
            var hash = SHA256()
            hash.update(data: Data(ExternalCalendarSnapshot.opaqueID(scope, id).utf8))
            try hash.update(data: encoder.encode(body))
            let digest = hash.finalize()
            whole.update(data: Data(digest))
            return Group(id: id, name: name, count: count, code: code(digest), gaps: gaps)
        }

        try Task.checkCancellation()
        let daily = (state.dailyNotes ?? [:]).filter { !$0.value.isEmpty }
        // CloudKit materializes a default rich record on read even for a bare event.
        // Its absence locally and that empty record represent the same data.
        let rich = (state.rich ?? [:]).filter { $0.value != RichFields() }
        let local = try [
            group("timed", "Timed events", count: state.events.count, body: state.events.sorted { $0.id < $1.id }),
            group("bands", "All-day events", count: state.bands.count, body: state.bands.sorted { $0.id < $1.id }),
            group(
                "deadlines",
                "Deadlines",
                count: state.deadlines.count,
                body: state.deadlines.sorted { $0.id < $1.id }
            ),
            group("details", "Event details and repeats", count: rich.count, body: rich),
            group("notes", "Dashboard notes", count: daily.count, body: daily),
        ]
        var copies: [Group] = []
        for source in sources.sorted(by: { $0.id < $1.id }) {
            try Task.checkCancellation()
            let gaps = source.coverageGaps
            let copy = DisplayCopy(from: source.from, to: source.to,
                                   gaps: gaps.flatMap { [$0.start, $0.end] },
                                   events: source.events.sorted { $0.id < $1.id })
            let key = ExternalCalendarSnapshot.opaqueID(source.provider.rawValue, source.accountID, source.id)
            try copies.append(group(key, source.title, count: source.events.count, gaps: gaps.count, body: copy))
        }
        try Task.checkCancellation()
        return CalendarComparison(code: code(whole.finalize()), local: local, copies: copies)
    }
}

public extension CalendarEngine {
    /// Capture immutable array references on the main actor. Sort, encode and hash on a background task.
    /// No CloudKit operation, file export or device pairing is needed to compare two offline copies.
    func calendarComparison() async throws -> CalendarComparison {
        let calendar = activeCalendarId, state = syncSnapshot(), sources = externalSnapshots
        let work = Task.detached(priority: .utility) {
            try CalendarComparison.build(calendar: calendar, state: state, sources: sources)
        }
        return try await withTaskCancellationHandler {
            let result = try await work.value
            try Task.checkCancellation()
            guard activeCalendarId == calendar else { throw CancellationError() }
            return result
        } onCancel: {
            work.cancel()
        }
    }
}
