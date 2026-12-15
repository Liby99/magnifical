import Foundation

public enum CalendarProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case google, microsoft

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .google: "Google Calendar"
        case .microsoft: "Microsoft Outlook"
        }
    }

    var snapshotProvider: ExternalCalendarSnapshot.Provider {
        self == .google ? .google : .microsoft
    }
}

/// Account-facing metadata. Provider record identifiers stay in the local session.
public struct ProviderCalendar: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let canEdit: Bool
    let sourceID: String
    let accountID: String
    let isDefault: Bool

    init(accountID: String, sourceID: String, title: String, canEdit: Bool, isDefault: Bool) {
        id = ExternalCalendarSnapshot.opaqueID(accountID, sourceID)
        self.sourceID = sourceID
        self.accountID = accountID
        self.title = title
        self.canEdit = canEdit
        self.isDefault = isDefault
    }
}

struct ProviderOccurrence: Equatable, Sendable {
    let sourceID: String
    let version: String?
    let modified: Date?
    let moved: Bool
    let recurring: Bool
    let canEditLocation: Bool
    let restriction: ProviderFailure?
    let row: ExternalCalendarSnapshot.Event

    func requireMutable(in calendar: ProviderCalendar) throws -> String {
        guard calendar.canEdit else { throw ProviderFailure.readOnly }
        if let restriction {
            throw restriction
        }
        // A single strong Google or weak Graph entity tag. An unquoted wildcard
        // or a list would permit updating a different revision.
        guard let version else { throw ProviderFailure.missingVersion }
        let tag = version.dropFirst(version.hasPrefix("W/") ? 2 : 0)
        guard tag.count > 2, tag.first == "\"", tag.last == "\"",
              tag.dropFirst().dropLast().utf8.allSatisfy({ $0 == 33 || (35 ... 126).contains($0) })
        else { throw ProviderFailure.missingVersion }
        return version
    }
}

/// A window and its change cursor are one value. A partial page must never advance
/// the cursor or replace a snapshot. Only the display projection is sent to iCloud.
struct ProviderWindow: Sendable {
    let calendar: ProviderCalendar
    let range: Range<Date>
    let events: [String: ProviderOccurrence]
    let cursor: String?

    /// Keep the full sort off the main actor even for a multi-year initial pull.
    func projection(provider: CalendarProvider) async -> ExternalCalendarSnapshot {
        snapshot(provider: provider, receivedAt: Date())
    }

    func snapshot(provider: CalendarProvider, receivedAt: Date) -> ExternalCalendarSnapshot {
        // A provider can repeat its raw calendar ID as the default title.
        let repeatsID = calendar.title.caseInsensitiveCompare(calendar.sourceID) == .orderedSame
        let title = repeatsID ? provider.title : calendar.title
        return ExternalCalendarSnapshot(provider: provider.snapshotProvider, accountID: calendar.accountID,
                                        calendarID: calendar.id, title: title, receivedAt: receivedAt,
                                        from: range.lowerBound, to: range.upperBound,
                                        events: events.values.map(\.row).sorted {
                                            $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id
                                        })
    }
}

/// All-day start and end are floating dates encoded as GMT midnight. As on both
/// providers, the end is exclusive. This ID survives retries of an uncertain POST.
public struct ProviderEventDraft: Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public var location: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    let original: ProviderOccurrence?

    public init(start: Date, end: Date) {
        id = UUID()
        title = ""
        location = ""
        self.start = start
        self.end = end
        allDay = false
        original = nil
    }

    init(_ occurrence: ProviderOccurrence) {
        id = UUID()
        title = occurrence.row.title
        location = occurrence.row.location ?? ""
        start = occurrence.row.start
        end = occurrence.row.end
        allDay = occurrence.row.allDay
        original = occurrence
    }

    public var isOccurrence: Bool {
        original?.recurring == true
    }

    public var canEditLocation: Bool {
        original?.canEditLocation ?? true
    }

    public var validationMessage: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Add a title."
        }
        if end <= start {
            return "Choose an end after the start."
        }
        if allDay && (ProviderDates.utc.startOfDay(for: start) != start ||
            ProviderDates.utc.startOfDay(for: end) != end) {
            return "All-day events need whole calendar days."
        }
        return nil
    }
}

enum ProviderFailure: Error, LocalizedError, Equatable {
    case readOnly, meeting, specialEvent, missingVersion, conflict, reconnect, noAccess
    case invalidYear, coverageChanged, staleReadback, timeZone, ambiguousTime, structuredLocation
    case invalidResponse, incomplete, gone, busy, offline, uncertain, invalidEvent
    case storage, configuration, keychain, entitlement, cancelled, callback, consent, accountMismatch, unavailable

    var errorDescription: String? {
        switch self {
        case .readOnly: "This calendar is read-only. Check permissions with its owner."
        case .meeting: "Open this meeting in the provider’s calendar to manage guests or send updates."
        case .specialEvent: "Open this type of event in the provider’s calendar to make changes."
        case .missingVersion: "This event has no version to check. Refresh before editing."
        case .invalidYear: "Choose a calendar year between 2 and 9997."
        case .structuredLocation: "Use Outlook to change multiple locations, room details or saved addresses."
        case .timeZone: "This event uses an unsupported time zone. Check the original calendar."
        case .ambiguousTime: "This local time is skipped or repeated by a clock change. Check the provider’s calendar."
        case .staleReadback: "The calendar has not returned your latest change yet. Refresh to check it."
        case .coverageChanged: "This calendar changed during the refresh. Check the dates and refresh again."
        case .conflict: "This event has changed. Refresh and reopen it before making your changes."
        case .reconnect: "Sign in again to refresh or change events on this device."
        case .noAccess: "The provider denied access. Check calendar permissions and reconnect."
        case .invalidResponse: "The provider returned an unreadable response. Try refreshing again."
        case .incomplete: "The provider returned an incomplete result. The last complete calendar is still displayed."
        case .gone: "The event or calendar is no longer available. Refresh to check for changes."
        case .busy: "The provider is busy or limiting requests. Try again later."
        case .offline: "Couldn’t reach the calendar service. Check your connection and refresh."
        case .uncertain: "The calendar service didn’t confirm your change. Refresh before trying again."
        case .invalidEvent: "Check the event title, start and end."
        case .storage: "Couldn’t save the display copy. Check available storage and refresh."
        case .configuration: "Enter a public client ID registered for this app."
        case .keychain: "Couldn’t access the device Keychain. Unlock your device and try again."
        case .entitlement: "This build lacks Keychain access. Install a signed build to connect calendar accounts."
        case .cancelled: "Sign-in cancelled."
        case .callback: "Sign-in could not be verified. Check the app registration and try again."
        case .consent: "Allow calendar access and offline refresh to connect this account."
        case .accountMismatch: "Sign in to the original account to reconnect it."
        case .unavailable: "Connect this calendar on this device and refresh to edit events."
        }
    }
}

enum ProviderDates {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func day(_ value: Date) -> String {
        let parts = utc.dateComponents([.year, .month, .day], from: value)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func day(_ string: String) throws -> Date {
        let parts = string.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
              let day = Int(parts[2]),
              let date = utc.date(from: DateComponents(year: year, month: month, day: day)),
              self.day(date) == string else { throw ProviderFailure.invalidResponse }
        return date
    }

    /// Foundation's ISO parser accepts a valid prefix and normalizes e.g. Feb 30
    /// into March. A malformed provider row must fail the page, never move a meeting.
    private static let timestamp = try! NSRegularExpression(
        pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])\z"#
    )

    static func instant(_ string: String) throws -> Date {
        guard (20 ... 35).contains(string.utf8.count),
              timestamp.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil
        else { throw ProviderFailure.invalidResponse }
        _ = try day(String(string.prefix(10)))
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: string.contains("."))
        guard let date = try? format.parse(string) else { throw ProviderFailure.invalidResponse }
        return date
    }
}

public extension ProviderEventDraft {
    /// Preserve the local dates covered by the event across DST and zone offsets.
    /// Floating days are always GMT midnights in storage and use an exclusive end.
    mutating func setAllDay(_ enabled: Bool, zone: TimeZone) {
        guard enabled != allDay else { return }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        let utc = ProviderDates.utc
        let source = enabled ? local : utc
        let target = enabled ? utc : local
        func date(_ value: Date, hour: Int) -> Date? {
            var day = source.dateComponents([.year, .month, .day], from: value)
            day.hour = hour
            return target.date(from: day)
        }
        // An end a fraction of a second after midnight still covers that last day.
        let exclusiveMidnight = source.startOfDay(for: end) == end
        let last = max(start, exclusiveMidnight ? end.addingTimeInterval(-1) : end)
        guard let first = date(start, hour: enabled ? 0 : 9),
              let final = date(last, hour: enabled ? 0 : 10) else { return }
        start = first
        end = enabled ? final.addingTimeInterval(86400) : final
        allDay = enabled
    }
}
