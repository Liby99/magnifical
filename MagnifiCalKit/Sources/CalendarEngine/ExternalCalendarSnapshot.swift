import CryptoKit
import Foundation

/// The complete, display-only result of one external calendar fetch for [from, to).
/// The receiving device never needs a provider session to draw these rows.
/// Keep raw provider IDs, write permissions, version tags, cursors and credentials local.
public struct ExternalCalendarSnapshot: Identifiable, Codable, Equatable, Sendable {
    public enum Provider: String, Codable, Sendable {
        case google, microsoft, apple, ics
    }

    public struct Event: Identifiable, Codable, Equatable, Sendable {
        /// An opaque globally scoped occurrence ID, stable across title/time edits.
        public let id: String
        public let title: String
        /// Absolute instants for timed events. For all-day events use the floating
        /// calendar dates encoded as GMT midnight. The end is always exclusive.
        public let start: Date
        public let end: Date
        public let allDay: Bool
        public let location: String?
        public let color: String
        public var boxID: String { "external-" + id }

        public init(id: String, title: String, start: Date, end: Date, allDay: Bool = false,
                    location: String? = nil, color: String = "blue") {
            self.id = id
            self.title = title
            self.start = start
            self.end = end
            self.allDay = allDay
            self.location = location
            self.color = color
        }
    }

    public let provider: Provider
    /// Opaque account and calendar keys. Scope the calendar key by provider and
    /// account so two sign-ins sharing a calendar can never overwrite each other.
    public let accountID: String
    public let calendarID: String
    public let title: String
    public let receivedAt: Date
    public let from: Date
    public let to: Date
    public let events: [Event]
    public var id: String { calendarID }

    public init(provider: Provider, accountID: String, calendarID: String, title: String,
                receivedAt: Date, from: Date, to: Date, events: [Event]) {
        self.provider = provider
        self.accountID = accountID
        self.calendarID = calendarID
        self.title = title
        self.receivedAt = receivedAt
        self.from = from
        self.to = to
        self.events = events
    }

    /// Length framing avoids collisions between identifier components containing separators.
    public static func opaqueID(_ components: String...) -> String {
        var digest = SHA256()
        for part in components {
            digest.update(data: Data("\(part.utf8.count):".utf8))
            digest.update(data: Data(part.utf8))
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public extension CalendarEngine {
    /// Complete display copies for the active calendar, including disconnected
    /// accounts. These do not grant permission to write to the provider.
    var externalSnapshots: [ExternalCalendarSnapshot] { syncMonitor.externalSnapshots }

    func externalCalendarRemoved(at id: String) -> Date? {
        syncMonitor.removedExternalCalendars[id]
    }

    /// Call only after an explicit subscription and a successful complete fetch.
    /// The next delivery consumes this opt-in without exposing an empty window.
    func resumeExternalCalendar(_ id: String) {
        if externalCalendarRemoved(at: id) != nil {
            syncMonitor.resumingExternalCalendars.insert(id)
        }
    }
}
