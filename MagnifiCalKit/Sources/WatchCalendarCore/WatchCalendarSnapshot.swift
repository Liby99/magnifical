import Foundation

/// The phone selects visible occurrences. The Watch never receives provider credentials,
/// account names, attendees, locations, notes, task metadata or an editing identifier.
public struct WatchCalendarSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public let senderID: String
    public let scopeID: String
    public let revision: UInt64
    public let generatedAt: Date
    public let timeZoneID: String
    public let days: [WatchCalendarDay]
    public let events: [WatchCalendarEvent]

    public init(senderID: String, scopeID: String, revision: UInt64, generatedAt: Date,
                timeZoneID: String, days: [WatchCalendarDay], events: [WatchCalendarEvent]) {
        self.version = 1
        self.senderID = senderID
        self.scopeID = scopeID
        self.revision = revision
        self.generatedAt = generatedAt
        self.timeZoneID = timeZoneID
        self.days = days
        self.events = events
    }
}

/// YYYYMMDD in the snapshot zone. Zero activity means no known events. It can
/// only be read as free time when checkedAt is present and recent.
public struct WatchCalendarDay: Codable, Equatable, Sendable {
    public let date: Int
    public let activity: Int
    public let hasDetails: Bool
    public let checkedAt: Date?

    public init(date: Int, activity: Int, hasDetails: Bool, checkedAt: Date?) {
        self.date = date
        self.activity = activity
        self.hasDetails = hasDetails
        self.checkedAt = checkedAt
    }

    private enum CodingKeys: String, CodingKey {
        case date = "d", activity = "a", hasDetails = "t", checkedAt = "c"
    }
}

/// A half-open interval. All-day spans use local midnights in the phone calendar zone.
public struct WatchCalendarEvent: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let start: Date
    public let end: Date
    public let color: Int
    public let allDay: Bool

    public init(id: String, title: String, start: Date, end: Date, color: Int, allDay: Bool = false) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.color = color
        self.allDay = allDay
    }

    private enum CodingKeys: String, CodingKey {
        case id = "i", title = "t", start = "s", end = "e", color = "c", allDay = "a"
    }
}

public enum WatchCalendarPalette {
    public static func slot(for key: String) -> Int {
        switch key.lowercased() {
        case "green", "darkgreen": return 1
        case "purple": return 3
        case "red": return 4
        case "yellow": return 5
        case "orange": return 6
        case "cyan": return 7
        case "indigo": return 8
        default: return 2
        }
    }

    /// Dark-mode sticker colors from CalendarRender.Theme, without its UIKit dependency.
    public static func rgb(for slot: Int) -> UInt32 {
        switch slot {
        case 1: return 0xb2ffb2
        case 3: return 0xdab3ff
        case 4: return 0xffb3b3
        case 5: return 0xffe082
        case 6: return 0xec9846
        case 7: return 0x68c4ce
        case 8: return 0x7c96e2
        default: return 0xb3cfff
        }
    }
}
