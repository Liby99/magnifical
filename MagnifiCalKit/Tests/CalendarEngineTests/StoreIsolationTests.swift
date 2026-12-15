@testable import CalendarEngine
import XCTest

@MainActor
final class StoreIsolationTests: XCTestCase {
    #if os(macOS)
        func testEditablePhoneDebugBuildCannotRequestProductionCloudKit() throws {
            let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("MagnifiCalApp")
            func entitlements(_ name: String) throws -> [String: Any] {
                let data = try Data(contentsOf: app.appendingPathComponent(name))
                return try XCTUnwrap(PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil
                ) as? [String: Any])
            }
            let debug = try entitlements("CalendarApp-iOS.entitlements")
            let release = try entitlements("CalendarApp-iOS-Release.entitlements")
            let environment = "com.apple.developer.icloud-container-environment"
            let containers = "com.apple.developer.icloud-container-identifiers"
            XCTAssertEqual(debug[environment] as? String, "Development")
            XCTAssertNotEqual(release[environment] as? String, "Development")
            XCTAssertEqual(debug[containers] as? [String], [CloudSync.containerID])
            XCTAssertEqual(release[containers] as? [String], [CloudSync.containerID])
            XCTAssertEqual(debug["aps-environment"] as? String, "development")
            XCTAssertEqual(release["aps-environment"] as? String, "production")
        }
    #endif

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
