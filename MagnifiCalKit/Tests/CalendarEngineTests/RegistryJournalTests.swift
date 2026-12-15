@testable import CalendarEngine
import XCTest

final class RegistryJournalTests: XCTestCase {
    func testOfflineCreateAndRenameSurviveRestartAndEarlierReceipt() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var original = RegistryJournal(file: file)
        original.record("A", delete: false)
        var restarted = RegistryJournal(file: file)
        XCTAssertEqual(restarted.outstanding, original.outstanding)
        restarted.begin("A")
        restarted.record("A", delete: false)
        restarted.acknowledge("A", deleted: false)
        XCTAssertNotEqual(original.outstanding, restarted.outstanding)
        XCTAssertEqual(restarted.outstanding["A"]?.delete, false)
        restarted.begin("A")
        restarted.acknowledge("A", deleted: false)
        XCTAssertTrue(RegistryJournal(file: file).outstanding.isEmpty)
    }

    func testRemovalSupersedesAnInFlightSave() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var journal = RegistryJournal(file: file)
        journal.record("A", delete: false)
        journal.begin("A")
        journal.record("A", delete: true)
        journal.record("B", delete: false)
        journal.acknowledge("A", deleted: false)
        var restarted = RegistryJournal(file: file)
        XCTAssertEqual(restarted.outstanding["A"]?.delete, true)
        restarted.begin("A")
        restarted.acknowledge("A", deleted: true)
        XCTAssertEqual(Array(restarted.outstanding.keys), ["B"])
    }
}
