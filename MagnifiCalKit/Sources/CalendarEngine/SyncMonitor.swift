import Foundation
import Observation

/// Status for the active calendar and the separately synchronized list of calendars.
/// Only a successful fetch can advance the active calendar's freshness date.
@MainActor @Observable public final class SyncMonitor {
    enum Source: Hashable { case calendar, registry }
    enum Phase: Hashable { case download, upload }

    public private(set) var lastSyncedAt: Date?
    public var isSyncing: Bool {
        !running.isEmpty
    }

    public internal(set) var pendingUploadCount = 0
    var externalPending = 0
    var registryPending = 0
    public var totalPending: Int {
        pendingUploadCount + externalPending + registryPending
    }

    public enum StorageIssue: Equatable {
        case unreadable, unsaved

        public var message: String {
            switch self {
            case .unreadable:
                "MagnifiCal couldn’t read this calendar or the calendar list. Check storage or restore a readable copy, then try again."
            case .unsaved:
                "Changes are in memory only. Keep MagnifiCal open, check available storage and try saving again."
            }
        }
    }

    public internal(set) var storageIssue: StorageIssue?
    public internal(set) var externalStoreError = false
    var registryStorageError = false
    public internal(set) var listChangeFailed = false
    public internal(set) var listDownloadBlocked = false
    @ObservationIgnored var pendingCalendarRemovals = Set<String>()
    public private(set) var calendarRecoveries: [CalendarRecovery]? = []

    func refreshCalendarRecoveries() {
        calendarRecoveries = try? CalendarRecovery.available()
    }

    public func dismissListChangeFailure() {
        listChangeFailed = false
    }

    public var calendarListIssue: String? {
        if listDownloadBlocked { return "Couldn’t save the calendar list from iCloud. Check storage and sync again." }
        if listChangeFailed { return "Couldn’t update the calendar list. Check storage and try the change again." }
        return nil
    }
    public let cloudEnabled: Bool

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var calendarID: String?
    @ObservationIgnored private var timestampKey: String?
    private var running: Set<Source> = []
    private var failures: [Source: Set<Phase>] = [:]

    var account: CalendarAccount {
        didSet {
            guard oldValue != account else { return }
            running.removeAll()
            failures.removeAll()
            restoreDate()
        }
    }

    public var accountMessage: String? {
        switch account {
        case .differentAccount: "Sync paused. Sign in to the original iCloud account to resume."
        case .unavailable: "Couldn’t verify the iCloud account. Your edits are saved locally."
        case .signedOut: "Signed out"
        case .resolving: "Checking iCloud…"
        case .connected, .localOnly: nil
        }
    }

    public var syncIssue: String? {
        if let storageIssue { return storageIssue.message }
        if let calendarListIssue { return calendarListIssue }
        if registryStorageError {
            return "Couldn’t save pending calendar list changes on this device."
        }
        guard cloudEnabled, case .connected = account else { return nil }
        if failures[.calendar]?.contains(.download) == true {
            return "Couldn’t refresh this calendar from iCloud. Some events may be out of date."
        }
        if failures[.registry]?.contains(.download) == true {
            return "Couldn’t refresh the calendar list from iCloud."
        }
        if failures[.calendar]?.contains(.upload) == true || failures[.registry]?.contains(.upload) == true {
            return "Some changes haven’t reached iCloud. Try syncing again."
        }
        return nil
    }

    public var connectivityLabel: String {
        if let storageIssue { return storageIssue.message }
        if let calendarListIssue { return calendarListIssue }
        guard cloudEnabled else { return "iCloud: Local only" }
        if let message = accountMessage ?? syncIssue {
            return message
        }
        if externalStoreError {
            return "Check the calendar display copies on this device."
        }
        if totalPending > 0 {
            return "Awaiting upload: \(totalPending)"
        }
        guard let at = lastSyncedAt else { return "Last iCloud fetch: never" }
        let day = at.formatted(.dateTime.month(.abbreviated).day().year().hour().minute())
        return "Last iCloud fetch: \(day)"
    }

    var externalSnapshots: [ExternalCalendarSnapshot] = []
    var removedExternalCalendars: [String: Date] = [:]
    @ObservationIgnored var resumingExternalCalendars = Set<String>()

    public init(cloudEnabled: Bool, defaults: UserDefaults = .standard) {
        self.cloudEnabled = cloudEnabled
        self.defaults = defaults
        account = cloudEnabled ? .resolving : .localOnly
    }

    func activate(_ id: String) {
        guard calendarID != id else { return }
        calendarID = id
        running.remove(.calendar)
        failures.removeValue(forKey: .calendar)
        restoreDate()
    }

    private func restoreDate() {
        timestampKey = nil
        lastSyncedAt = nil
        guard cloudEnabled, case let .connected(scope) = account, let calendarID else { return }
        // Old unscoped timestamps cannot be attributed to this account or calendar.
        let key = PrefKeys.storePrefix + "cc.sync.lastFetch." + ExternalCalendarSnapshot.opaqueID(scope, calendarID)
        timestampKey = key
        let value = defaults.double(forKey: key)
        if value > 0 {
            lastSyncedAt = Date(timeIntervalSince1970: value)
        }
    }

    func setRunning(_ source: Source, _ active: Bool) {
        if active {
            running.insert(source)
        } else {
            running.remove(source)
        }
    }

    func finish(_ source: Source, _ phase: Phase, succeeded: Bool, at date: Date = Date()) {
        guard case .connected = account else { return }
        guard succeeded else {
            failures[source, default: []].insert(phase)
            return
        }
        failures[source]?.remove(phase)
        guard source == .calendar, phase == .download, storageIssue == nil, !externalStoreError, let timestampKey else { return }
        lastSyncedAt = date
        defaults.set(date.timeIntervalSince1970, forKey: timestampKey)
    }
}
