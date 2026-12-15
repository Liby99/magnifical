@testable import CalendarEngine
import CalendarGeometry
import XCTest

final class SyntheticBenchTests: XCTestCase {
    #if DEBUG && os(macOS)
        @MainActor
        func testOpeningCachedPreviewAlwaysCreatesItsOwnCalendar() throws {
            let saved = ProcessInfo.processInfo.environment
            defer {
                for key in ["CC_DEMO", "CC_DEMO_DATADIR"] {
                    if let value = saved[key] {
                        setenv(key, value, 1)
                    } else {
                        unsetenv(key)
                    }
                }
            }
            let first = try BenchStaging.prepareMacPreview()
            defer { try? FileManager.default.removeItem(at: first) }
            let original = try Data(contentsOf: first.appendingPathComponent("data.json"))
            unsetenv("CC_DEMO")
            let second = try BenchStaging.prepareMacPreview()
            defer { try? FileManager.default.removeItem(at: second) }
            XCTAssertNotEqual(first, second)
            XCTAssertEqual(calendarKitBaseDir().standardizedFileURL, second.standardizedFileURL)
            XCTAssertEqual(CalendarEngine.demoScene, "idle")
            let preview = CalendarEngine()
            XCTAssertGreaterThanOrEqual(preview.liveItemCount, 730)
            XCTAssertNil(preview.syncMonitor.storageIssue)
            XCTAssertFalse(preview.syncMonitor.cloudEnabled)
            XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("data.json")), original)
        }
    #endif

    func testFixturesAreDeterministicAndYearAware() throws {
        let dense = try BenchStaging.synthetic("dense", year: 2028)
        XCTAssertEqual(dense.events.count, 366 * 9)
        XCTAssertEqual(Set(dense.events.map(\.id)).count, dense.events.count)
        XCTAssertEqual(try BenchStaging.synthetic("dense", year: 2028).events, dense.events)
        XCTAssertTrue(dense.bands.allSatisfy { $0.endDay <= daysInMonth($0.year, $0.month) })
        XCTAssertEqual(try BenchStaging.synthetic("display", year: 2027).events.count, 730)
        let bands = try BenchStaging.synthetic("bands", year: 2027)
        XCTAssertEqual(bands.bands, try BenchStaging.synthetic("display", year: 2027).bands)
        XCTAssertTrue(bands.events.isEmpty && bands.deadlines.isEmpty && bands.dailyNotes == nil)
        XCTAssertThrowsError(try BenchStaging.synthetic("invalid", year: 2026))
    }

    func testStagingResetsTheTemporaryStore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try BenchStaging.stageSynthetic("todos", into: url)
        let data = url.appendingPathComponent("data.json")
        let first = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: data))
        XCTAssertTrue(first.dailyNotes?.values.contains { $0.contains("Review draft") } == true)
        try BenchStaging.stageSynthetic("empty", into: url)
        let empty = try JSONDecoder().decode(PersistedState.self, from: Data(contentsOf: data))
        XCTAssertTrue(empty.events.isEmpty)
        XCTAssertNil(empty.dailyNotes)
    }

    func testOfflinePreviewNeverOverwritesAnotherStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try BenchStaging.seedPreview(in: dir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let marker = dir.appendingPathComponent("calendars")
        try Data([42]).write(to: marker)
        XCTAssertThrowsError(try BenchStaging.seedPreview(in: dir))
        XCTAssertEqual(try Data(contentsOf: marker), Data([42]))
        try FileManager.default.removeItem(at: marker)
        try BenchStaging.seedPreview(in: dir)
        let url = dir.appendingPathComponent("data.json")
        let data = try Data(contentsOf: url)
        let state = try JSONDecoder().decode(PersistedState.self, from: data)
        XCTAssertGreaterThanOrEqual(state.events.count, 730)
        XCTAssertThrowsError(try BenchStaging.seedPreview(in: dir))
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}
