import Foundation

public enum WatchCalendarUpdate: Equatable, Sendable {
    case snapshot(WatchCalendarSnapshot)
    case reset(senderID: String, revision: UInt64)

    public var senderID: String {
        switch self {
        case .snapshot(let value): return value.senderID
        case .reset(let senderID, _): return senderID
        }
    }

    public var revision: UInt64 {
        switch self {
        case .snapshot(let value): return value.revision
        case .reset(_, let revision): return revision
        }
    }
}

public enum WatchCalendarWire {
    /// App budget, deliberately below the protocol's envelope. The phone can
    /// measure first, drop *whole* detailed days, and retain their activity.
    public static let maxPayloadBytes = 48 * 1024
    public static let requestKey = "watchCalendarDate"
    public static let payloadKey = "watchCalendar"
    public static let senderKey = "watchCalendarSender"
    public static let revisionKey = "watchCalendarRevision"
    public static let resetKey = "watchCalendarReset"

    public enum Failure: Error, Equatable {
        case invalidHeader, unsupportedVersion, oversized, invalidDay, invalidEvent
    }

    public static func encode(_ snapshot: WatchCalendarSnapshot) throws -> Data {
        try JSONEncoder().encode(snapshot)
    }

    public static func decode(_ data: Data) throws -> WatchCalendarSnapshot {
        guard data.count <= maxPayloadBytes else { throw Failure.oversized }
        let value = try JSONDecoder().decode(WatchCalendarSnapshot.self, from: data)
        try validate(value)
        return value
    }

    public static func context(for snapshot: WatchCalendarSnapshot) throws -> [String: Any] {
        let data = try encode(snapshot)
        guard data.count <= maxPayloadBytes else { throw Failure.oversized }
        try validate(snapshot)
        return [payloadKey: data, senderKey: snapshot.senderID, revisionKey: snapshot.revision]
    }

    public static func reset(senderID: String, revision: UInt64) -> [String: Any] {
        [resetKey: true, senderKey: senderID, revisionKey: revision]
    }

    public static func read(_ context: [String: Any]) throws -> WatchCalendarUpdate {
        guard let sender = context[senderKey] as? String, !sender.isEmpty,
              let revision = context[revisionKey] as? UInt64, revision > 0 else {
            throw Failure.invalidHeader
        }
        if context[resetKey] as? Bool == true {
            guard context[payloadKey] == nil else { throw Failure.invalidHeader }
            return .reset(senderID: sender, revision: revision)
        }
        guard let data = context[payloadKey] as? Data else { throw Failure.invalidHeader }
        let value = try decode(data)
        guard value.senderID == sender, value.revision == revision else { throw Failure.invalidHeader }
        return .snapshot(value)
    }

    private static func validate(_ value: WatchCalendarSnapshot) throws {
        guard value.version == 1 else { throw Failure.unsupportedVersion }
        guard !value.scopeID.isEmpty, !value.senderID.isEmpty, value.revision > 0,
              value.generatedAt.timeIntervalSinceReferenceDate.isFinite,
              let zone = TimeZone(identifier: value.timeZoneID) else { throw Failure.invalidHeader }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var keys = Set<Int>()
        for day in value.days {
            guard keys.insert(day.date).inserted, (0...8).contains(day.activity),
                  calendar.watchDate(day.date) != nil,
                  day.checkedAt?.timeIntervalSinceReferenceDate.isFinite != false else {
                throw Failure.invalidDay
            }
        }
        var eventIDs = Set<String>()
        for event in value.events {
            guard !event.id.isEmpty, eventIDs.insert(event.id).inserted,
                  (1...8).contains(event.color), event.start < event.end,
                  event.start.timeIntervalSinceReferenceDate.isFinite,
                  event.end.timeIntervalSinceReferenceDate.isFinite else {
                throw Failure.invalidEvent
            }
        }
    }
}

public extension Calendar {
    func watchDateKey(_ date: Date) -> Int {
        let c = dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    /// Calendar.date(from:) normalizes February 30 to March, so check the round trip.
    func watchDate(_ key: Int) -> Date? {
        guard (10101...99991231).contains(key),
              let result = date(from: DateComponents(year: key / 10000, month: key / 100 % 100, day: key % 100)),
              watchDateKey(result) == key else { return nil }
        return startOfDay(for: result)
    }
}
