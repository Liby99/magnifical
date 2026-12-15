import Foundation

/// Keep device-only provider and mail sessions tied to the same account as the
/// calendar store. An unavailable account must never fall back to a local token.
enum CalendarAccount: Equatable {
    case localOnly
    case resolving
    case connected(String)
    case signedOut
    case unavailable
    case differentAccount

    var scope: String? {
        switch self {
        case .localOnly: return "local-only"
        case let .connected(key): return key
        case .resolving, .signedOut, .unavailable, .differentAccount: return nil
        }
    }

    /// The container-scoped record name stays off disk and out of UI and logs.
    static func resolve(userRecordName: String, owner: String?) -> Self {
        guard !userRecordName.isEmpty else { return .unavailable }
        let key = ExternalCalendarSnapshot.opaqueID("MagnifiCal.CloudAccount.v1", userRecordName)
        if let owner, owner != key { return .differentAccount }
        return .connected(key)
    }
}

public extension CalendarEngine {
    /// Combine this device session namespace with activeCalendarId. Capture both
    /// before awaiting provider work and recheck them before applying the result.
    /// A nil scope disables account access during account changes and in demos.
    var cloudAccountScope: String? {
        Self.isDemoMode || syncMonitor.storageIssue == .unreadable ? nil : syncMonitor.account.scope
    }
}
