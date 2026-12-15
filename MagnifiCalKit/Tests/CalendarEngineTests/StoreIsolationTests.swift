@testable import CalendarEngine
import XCTest

@MainActor
final class StoreIsolationTests: XCTestCase {
    func testUnscopedPackageTestsStayOutsideBothAppStores() throws {
        let saved = ProcessInfo.processInfo.environment["CC_DEMO_DATADIR"]
        unsetenv("CC_DEMO_DATADIR")
        defer {
            if let saved {
                setenv("CC_DEMO_DATADIR", saved, 1)
            } else {
                unsetenv("CC_DEMO_DATADIR")
            }
        }
        let root = try XCTUnwrap(CalendarTestSession.fallbackStore)
        XCTAssertEqual(calendarKitBaseDir(), root)
        XCTAssertEqual(root.deletingLastPathComponent().standardizedFileURL,
                       FileManager.default.temporaryDirectory.standardizedFileURL)
        XCTAssertTrue(CalendarTestSession.isolated)
        XCTAssertFalse(CloudSync.isEntitled)
        let instance = CalendarEngine()
        XCTAssertFalse(instance.providerCalendars.available)
        XCTAssertFalse(instance.syncMonitor.cloudEnabled)
        redirectStoreToTemp()
        let perTest = calendarKitBaseDir()
        XCTAssertNotEqual(root, perTest)
        try FileManager.default.removeItem(at: perTest)
    }
}
