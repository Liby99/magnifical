import CryptoKit
import Foundation

/// A display-only calendar. Fresh fetches cover [from, to). A merged copy
/// can contain separately refreshed ranges, with gaps explicitly recorded.
/// The receiving device never needs a provider session to draw these rows.
/// Keep raw provider IDs, write permissions, version tags, cursors and credentials local.
public struct ExternalCalendarSnapshot: Identifiable, Codable, Equatable, Sendable {
    public enum Provider: String, Codable, Sendable {
        case google, microsoft, apple, ics
    }

    public struct Event: Identifiable, Codable, Hashable, Sendable {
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
        public var boxID: String {
            "external-" + id
        }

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

    // Original files have a single continuous range. Store extra metadata
    // only when combining multiple refresh windows from different devices.
    var refreshWindows: [RefreshWindow]?
    public var id: String {
        calendarID
    }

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

    private static let hexadecimal = Array("0123456789abcdef".utf8)

    /// Keep this byte format stable across versions. Stored account scopes,
    /// write grants and display records all depend on the exact digest.
    public static func opaqueID(_ components: String...) -> String {
        var frame: [UInt8] = []
        frame.reserveCapacity(components.reduce(0) { $0 + $1.utf8.count + 4 })
        for part in components {
            frame.append(contentsOf: String(part.utf8.count).utf8)
            frame.append(UInt8(ascii: ":"))
            frame.append(contentsOf: part.utf8)
        }
        // This also runs once per imported row during projection. Avoid 32
        // Foundation formatting operations per identifier on the main actor.
        var result: [UInt8] = []
        result.reserveCapacity(64)
        for byte in SHA256.hash(data: frame) {
            result.append(hexadecimal[Int(byte >> 4)])
            result.append(hexadecimal[Int(byte & 15)])
        }
        return String(decoding: result, as: UTF8.self)
    }
}

public extension CalendarEngine {
    /// Complete display copies for the active calendar, including disconnected
    /// accounts. These do not grant permission to write to the provider.
    var externalSnapshots: [ExternalCalendarSnapshot] {
        syncMonitor.externalSnapshots
    }

    /// Display may split a long event into several local rows. Details and
    /// access checks must use the original provider occurrence, including its location.
    func externalEvent(for boxID: String) -> (calendar: ExternalCalendarSnapshot, event: ExternalCalendarSnapshot.Event)? {
        guard let id = providerCalendars.occurrenceID(boxID) else { return nil }
        for calendar in externalSnapshots {
            if let event = calendar.events.first(where: { $0.id == id }) {
                return (calendar, event)
            }
        }
        return nil
    }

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
