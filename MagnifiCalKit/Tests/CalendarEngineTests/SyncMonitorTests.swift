@testable import CalendarEngine
import Foundation
import XCTest

final class SyncMonitorTests: XCTestCase {
    func testEmptyAutomaticCompletionDoesNotReportSuccess() {
        var attempt = SyncAttempt()
        attempt.begin(explicit: false)
        XCTAssertNil(attempt.finish())
        attempt.begin(explicit: false)
        attempt.record(success: false)
        attempt.record(success: true)
        XCTAssertEqual(attempt.finish(), false)
        attempt.begin(explicit: false)
        attempt.record(success: true)
        XCTAssertEqual(attempt.finish(), true)
    }

    func testExplicitCallNeedsBothSuccessfulBatchesAndSuccessfulReturn() {
        var attempt = SyncAttempt()
        attempt.begin(explicit: true)
        attempt.begin(explicit: false)
        attempt.record(success: true)
        XCTAssertNil(attempt.finish())
        XCTAssertEqual(attempt.finish(returned: false), false)
        attempt.begin(explicit: true)
        attempt.record(success: false)
        attempt.begin(explicit: false)
        attempt.record(success: true)
        XCTAssertNil(attempt.finish())
        XCTAssertEqual(attempt.finish(returned: true), false)
        attempt.begin(explicit: true)
        XCTAssertEqual(attempt.finish(returned: true), true)
        attempt.begin(explicit: true)
        XCTAssertNil(attempt.finish(returned: true, allowEmpty: false))
    }

    @MainActor
    func testLastFetchBelongsToOneCalendarAndAccountAcrossRestart() throws {
        let suite = "test.MagnifiCal." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(86400.0, forKey: "cc.sync.lastAt")
        let monitor = SyncMonitor(cloudEnabled: true, defaults: defaults)
        monitor.activate("main")
        monitor.account = .connected("account one")
        XCTAssertNil(monitor.lastSyncedAt)
        let date = Date(timeIntervalSince1970: 123_456)
        monitor.finish(.calendar, .download, succeeded: true, at: date)
        XCTAssertEqual(monitor.lastSyncedAt, date)
        monitor.activate("other")
        XCTAssertNil(monitor.lastSyncedAt)
        monitor.finish(.calendar, .download, succeeded: true, at: date.addingTimeInterval(30))
        monitor.activate("main")
        XCTAssertEqual(monitor.lastSyncedAt, date)
        monitor.account = .resolving
        XCTAssertNil(monitor.lastSyncedAt)
        monitor.account = .connected("account two")
        XCTAssertNil(monitor.lastSyncedAt)
        let relaunched = SyncMonitor(cloudEnabled: true, defaults: defaults)
        relaunched.account = .connected("account one")
        relaunched.activate("main")
        XCTAssertEqual(relaunched.lastSyncedAt, date)
        XCTAssertFalse(defaults.dictionaryRepresentation().keys.contains { $0.contains("account one") })
    }

    @MainActor
    func testUploadAndRegistryCannotMaskAnUnsuccessfulCalendarFetch() throws {
        let suite = "test.MagnifiCal." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = SyncMonitor(cloudEnabled: true, defaults: defaults)
        monitor.activate("A")
        monitor.account = .connected("owner")
        let date = Date(timeIntervalSince1970: 111)
        monitor.finish(.calendar, .download, succeeded: true, at: date)
        monitor.finish(.calendar, .download, succeeded: false)
        monitor.finish(.calendar, .upload, succeeded: true)
        monitor.finish(.registry, .download, succeeded: true)
        XCTAssertEqual(monitor.lastSyncedAt, date)
        XCTAssertNotNil(monitor.syncIssue)
        monitor.finish(.calendar, .upload, succeeded: false)
        monitor.finish(.calendar, .download, succeeded: true)
        XCTAssertNotNil(monitor.syncIssue)
        monitor.finish(.calendar, .upload, succeeded: true)
        XCTAssertNil(monitor.syncIssue)
        monitor.pendingUploadCount = 1
        monitor.registryPending = 2
        monitor.externalPending = 3
        XCTAssertEqual(monitor.totalPending, 6)
        XCTAssertTrue(monitor.connectivityLabel.contains("6"))
    }

    @MainActor
    func testSwitchKeepsRegistryActivityButSignOutClearsAllActivity() {
        let monitor = SyncMonitor(cloudEnabled: true)
        monitor.account = .connected("owner")
        monitor.activate("A")
        monitor.setRunning(.registry, true)
        monitor.setRunning(.calendar, true)
        monitor.finish(.registry, .download, succeeded: false)
        monitor.activate("B")
        XCTAssertTrue(monitor.isSyncing)
        XCTAssertNotNil(monitor.syncIssue)
        monitor.setRunning(.registry, false)
        XCTAssertFalse(monitor.isSyncing)
        monitor.setRunning(.calendar, true)
        monitor.account = .signedOut
        XCTAssertFalse(monitor.isSyncing)
        XCTAssertNil(monitor.syncIssue)
        monitor.finish(.calendar, .download, succeeded: true)
        XCTAssertNil(monitor.lastSyncedAt)
        XCTAssertEqual(monitor.connectivityLabel, monitor.accountMessage)
    }
}
