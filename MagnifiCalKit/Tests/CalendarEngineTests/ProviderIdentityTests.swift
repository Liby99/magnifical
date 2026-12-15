@testable import CalendarEngine
import CryptoKit
import XCTest

final class ProviderIdentityTests: XCTestCase {
    /// Frozen SHA-256 vectors ensure that existing Keychain grants, iCloud
    /// record names and occurrence IDs survive implementation changes.
    func testLengthFramingAndHexEncodingRemainByteCompatible() {
        typealias Snapshot = ExternalCalendarSnapshot
        XCTAssertEqual(Snapshot.opaqueID(),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(Snapshot.opaqueID(""),
                       "ba768b331fd86cec803be04e56ab2b3d4c0e98ef4ee4fcd4e72ad7cce61a1d1f")
        XCTAssertEqual(Snapshot.opaqueID("ab", "c"),
                       "430fb1b4ac43316eca81fab27a1930ab8eff8fef6a1dc7903dce44bbc2790dc5")
        XCTAssertEqual(Snapshot.opaqueID("a", "bc"),
                       "5310a58788781ab25d5ad7c3f85035824b4eb7bdfa394e0ac2186271472b5492")
        XCTAssertEqual(Snapshot.opaqueID("a:b", "c"),
                       "1c2de18a3ef3c0cdcce3495f7903aff96f0fa91c6a862095865919b9be96554b")
        XCTAssertEqual(Snapshot.opaqueID("naïve", "会議🧑🏽‍🎨"),
                       "a0cff1c3af17137555146cf66681e455fe4ec751d4b98873c26af5b02e7cd6d2")
        XCTAssertEqual(Snapshot.opaqueID("import", "apple-707@example.invalid-20260330-1400"),
                       "3575431fc4f2c7e5663b76bca6fbe382c3c4aaa67e42fe4db06649ae977938ce")
    }

    /// Optional local benchmark. The normal suite checks compatibility on a
    /// smaller set and avoids machine-dependent timing thresholds.
    func testSyntheticImportIdentifiers() {
        let measure = ProcessInfo.processInfo.environment["MGC_PROVIDER_ID_BENCH"] == "1"
        let rows = (0 ..< (measure ? 10000 : 32)).map { "apple-\($0)@example.invalid-20260330-1400" }
        func original(_ item: String) -> String {
            var digest = SHA256()
            for part in ["import", item] {
                digest.update(data: Data("\(part.utf8.count):".utf8))
                digest.update(data: Data(part.utf8))
            }
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }
        var before: [Double] = []
        var after: [Double] = []
        for _ in 0 ..< (measure ? 5 : 1) {
            let start = DispatchTime.now().uptimeNanoseconds
            let expected = rows.map(original)
            let middle = DispatchTime.now().uptimeNanoseconds
            let actual = rows.map { ExternalCalendarSnapshot.opaqueID("import", $0) }
            let end = DispatchTime.now().uptimeNanoseconds
            before.append(Double(middle - start) / 1_000_000)
            after.append(Double(end - middle) / 1_000_000)
            XCTAssertTrue(expected == actual)
        }
        if measure {
            print(
                "10,000 synthetic import IDs, median ms. Original \(before.sorted()[2]), current \(after.sorted()[2])"
            )
        }
    }
}
