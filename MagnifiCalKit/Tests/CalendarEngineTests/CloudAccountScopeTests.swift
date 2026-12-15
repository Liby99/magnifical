@testable import CalendarEngine
import XCTest

final class CloudAccountScopeTests: XCTestCase {
    func testAccountChangesNeverFallBackToStoredCredentials() throws {
        let key = try XCTUnwrap(CalendarAccount.resolve(userRecordName: "user-1", owner: nil).scope)
        XCTAssertFalse(key.contains("user-1"))
        XCTAssertNotEqual(key, CalendarAccount.localOnly.scope)
        XCTAssertEqual(CalendarAccount.resolve(userRecordName: "user-1", owner: key), .connected(key))
        XCTAssertEqual(CalendarAccount.resolve(userRecordName: "user-2", owner: key), .differentAccount)
        XCTAssertNotEqual(CalendarAccount.resolve(userRecordName: "user-2", owner: nil).scope, key)
        for state in [CalendarAccount.differentAccount, .signedOut, .resolving, .unavailable] {
            XCTAssertNil(state.scope)
        }
    }

    func testOwnerSurvivesRestartAndFailsClosedOnReplacedBinding() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cloud-account")
        let account = CloudAccountBinding(file: file).confirm("user-1")
        XCTAssertNotNil(account.scope)
        XCTAssertEqual(CloudAccountBinding(file: file).confirm("user-2"), .differentAccount)
        XCTAssertEqual(CloudAccountBinding(file: file).confirm("user-1"), account)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), account.scope)
        try Data([0xFF]).write(to: file)
        XCTAssertEqual(CloudAccountBinding(file: file).confirm("user-2"), .unavailable)
    }
}
