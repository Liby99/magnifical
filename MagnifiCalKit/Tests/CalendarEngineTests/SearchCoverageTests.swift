@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class SearchCoverageTests: XCTestCase {
    override func setUp() {
        super.setUp()
        redirectStoreToTemp()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: calendarKitBaseDir())
        unsetenv("CC_DEMO_DATADIR")
        super.tearDown()
    }

    func testRevealsImportedEventsOutsideTheYearMenu() async {
        let engine = CalendarEngine(cloudReadOnly: true)
        engine.mainTz = "UTC"
        let meeting = TimedEvent(id: "external-early", year: 2018, month: 5, day: 10, startHour: 4,
                                 endHour: 6, title: "Harbor breakfast", color: "blue")
        let trip = BandEvent(id: "external-later", year: engine.systemYear + 8, month: 9, track: 1,
                             startDay: 23, endDay: 25, title: "Harbor ferry", color: "blue")
        engine.imported.events = [meeting]
        engine.imported.bands = [trip]
        let result = await engine.search("Harbor")
        XCTAssertEqual(Set(result.hits.map(\.id)), [meeting.id, trip.id])
        engine.revealAndSelect(id: meeting.id)
        XCTAssertEqual(engine.selectedId, meeting.id)
        let next = CalendarEngine(cloudReadOnly: true)
        next.imported.bands = [trip]
        // A provider write has no search corpus to consult.
        next.revealAndSelect(id: trip.id)
        XCTAssertEqual(next.selectedId, trip.id)
    }

    func testFindsLocalEventsThatChangeYearInTheViewZone() async throws {
        let engine = CalendarEngine()
        engine.mainTz = "America/Los_Angeles"
        for kind in [CalendarEntryDraft.Kind.timed, .deadline, .band] {
            let initial = engine.newEntry(on: YMD(2016, 0, 1), hour: 1)
            var draft = initial
            draft.zone = "UTC"
            draft.kind = kind
            draft.title = "Expedition " + kind.rawValue
            let id = try engine.saveEntry(draft, original: initial)
            let matches = await engine.search("Expedition")
            let match = try XCTUnwrap(matches.hits.first { $0.id == id })
            XCTAssertEqual(match.year, kind == .band ? 2016 : 2015)
            engine.revealAndSelect(id: id)
            XCTAssertEqual(engine.selectedId, id)
        }
    }

    func testNavigatingToAnotherYearIncludesItsOccurrencesEvenAfterWarmingSearch() async {
        let engine = CalendarEngine()
        engine.mainTz = "UTC"
        engine.items.events = [TimedEvent(id: "anniversary", year: 2024, month: 3, day: 2, startHour: 5,
                                          endHour: 6, title: "Festival", color: "green")]
        engine.items.richById["anniversary"] = RichFields()
        engine.items.richById["anniversary"]?.repeatJSON = #"{"kind":"yearly","n":1}"#
        _ = await engine.searchCorpus()
        let year = engine.systemYear + 12
        engine.year = year
        let updated = await engine.searchCorpus()
        let ghost = occKey("anniversary", YMD(year, 3, 2))
        XCTAssertTrue(updated.contains { $0.year == year && $0.id == ghost })
        engine.revealAndSelect(id: ghost)
        XCTAssertEqual(engine.selectedId, ghost)
    }
}
