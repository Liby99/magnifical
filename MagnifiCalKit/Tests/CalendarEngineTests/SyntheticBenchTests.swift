import CalendarEngine
import CalendarGeometry
import XCTest

final class SyntheticBenchTests: XCTestCase {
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
}
