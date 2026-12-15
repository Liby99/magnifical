import CalendarEngine
import CalendarRender
import XCTest

@MainActor
final class BenchMotionTests: XCTestCase {
    func testFullRefreshCadenceAt60And120Hz() throws {
        for hz in [60, 120] {
            let motion = BenchMotion()
            motion.begin("scroll", at: 10, reference: 100)
            for frame in 0 ... hz {
                motion.tick(at: 10 + Double(frame) / Double(hz))
            }
            motion.end(at: 11)
            let result = try XCTUnwrap(motion.results(budgetMs: 1000 / Double(hz)))
            XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
            XCTAssertEqual(result["intervals"] as? Int, hz)
            XCTAssertEqual(result["p50_ms"] as? Double, hz == 60 ? 16.67 : 8.33)
            XCTAssertEqual(result["p95_ms"] as? Double, hz == 60 ? 16.67 : 8.33)
            XCTAssertEqual(result["p99_ms"] as? Double, hz == 60 ? 16.67 : 8.33)
            XCTAssertEqual(result["delay_ms"] as? Double, 0)
            XCTAssertEqual(result["estimated_missed_refreshes"] as? Int, 0)
            XCTAssertEqual(result["worst_500ms_fps"] as? Double, Double(hz))
        }
    }

    func testPausesAndGapsDoNotCountOrJoinBursts() throws {
        let motion = BenchMotion()
        motion.tick(at: 0)
        motion.begin("forward", at: 1, reference: 10)
        for t in [1.01, 1.02, 1.24, 1.27] {
            motion.tick(at: t)
        }
        motion.end(at: 1.275)
        motion.tick(at: 2)
        motion.begin("back", at: 4, reference: 13)
        for t in [4.00, 4.02, 4.03] {
            motion.tick(at: t)
        }
        motion.end(at: 4.035)
        // Clock slept for 200 ms during the first leg.
        let result = try XCTUnwrap(motion.results(budgetMs: 10) { a, b in
            max(0, min(b, 10.23) - max(a, 10.03))
        })
        XCTAssertEqual(result["intervals"] as? Int, 5)
        XCTAssertEqual(result["max_ms"] as? Double, 30)
        XCTAssertEqual(result["over_budget"] as? Int, 3)
        XCTAssertEqual(result["estimated_missed_refreshes"] as? Int, 4)
        XCTAssertEqual(result["delay_ms"] as? Double, 40)
        XCTAssertEqual(result["late_bursts"] as? Int, 2)
        XCTAssertEqual(result["longest_late_burst"] as? Int, 2)
        XCTAssertNil(result["worst_500ms_fps"])
        let reports = try XCTUnwrap(result["phases"] as? [[String: Any]])
        XCTAssertEqual(reports[0]["active_ms"] as? Double, 75)
        XCTAssertEqual(reports[0]["sleep_ms"] as? Double, 200)
        XCTAssertEqual(reports[0]["late_offsets_ms"] as? [Double], [20, 40])
        XCTAssertEqual(reports[1]["start_ms"] as? Double, 3000)
    }

    func testFirstTickAndTrailingStallsSurviveClipping() throws {
        let motion = BenchMotion()
        motion.begin("frozen", at: 0)
        motion.end(at: 0.6)
        motion.begin("drag", at: 2)
        for t in [2.05, 2.05, 2.04, Double.nan, 2.06, 2.42] {
            motion.tick(at: t)
        }
        motion.end(limit: 0.1, at: 2.5)
        let result = try XCTUnwrap(motion.results(budgetMs: 10))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
        XCTAssertEqual(result["worst_500ms_fps"] as? Double, 0)
        XCTAssertEqual(result["max_ms"] as? Double, 600)
        let reports = try XCTUnwrap(result["phases"] as? [[String: Any]])
        XCTAssertNil(reports[0]["first_tick_ms"])
        XCTAssertEqual(reports[1]["first_tick_ms"] as? Double, 50)
        XCTAssertEqual(reports[1]["tick_offsets_ms"] as? [Double], [50, 60])
        XCTAssertEqual(reports[1]["late_offsets_ms"] as? [Double], [0, 60])
        XCTAssertEqual(reports[1]["estimated_missed_refreshes"] as? Int, 7)
        XCTAssertEqual(reports[1]["max_ms"] as? Double, 50)
    }

    func testReleaseStopsAtFirstSettledTick() throws {
        let motion = BenchMotion()
        motion.begin("pinch-release", settling: true, at: 2)
        motion.tick(at: 2.01, zoom: 1.7, animating: true)
        motion.tick(at: 2.02, zoom: 2, animating: false)
        motion.tick(at: 2.9, zoom: 3)
        motion.end(at: 3)
        let result = try XCTUnwrap(motion.results(budgetMs: 10))
        XCTAssertEqual(result["intervals"] as? Int, 1)
        XCTAssertEqual(result["max_ms"] as? Double, 10)
        let phases = try XCTUnwrap(result["phases"] as? [[String: Any]])
        XCTAssertEqual(phases.first?["zoom_range"] as? [Double], [1.7, 2])
        XCTAssertTrue(motion.moves.isEmpty, "Legacy moving windows only include the original gesture")
        XCTAssertNil(motion.results(budgetMs: 0))
        XCTAssertNil(motion.results(budgetMs: .nan))
        motion.reset()
        XCTAssertNil(motion.results(budgetMs: 10))
    }

    func testProgressUsesRealPositionThroughDwellAndClipsZoomWithTiming() throws {
        let motion = BenchMotion()
        var position: CGFloat = 8
        motion.track("previous", from: 8, to: 4, at: 1) { position }
        for (time, x) in [(1.01, 8), (1.02, 7), (1.02, 6), (1.04, 5), (1.06, 4)] {
            position = CGFloat(x)
            motion.tick(at: time, zoom: time > 1.05 ? 3 : 2)
        }
        motion.end(limit: 0.05, at: 1.08)
        position = 5 // driver snapped back after the mirror reached the correct page
        motion.begin("next", at: 2)
        position = 6
        motion.end(at: 2.05)
        let result = try XCTUnwrap(motion.results(budgetMs: 10))
        let phases = try XCTUnwrap(result["phases"] as? [[String: Any]])
        XCTAssertEqual(phases[0]["progress"] as? [Double], [0, 0.25, 0.75])
        XCTAssertEqual(phases[0]["zoom_range"] as? [Double], [2, 2])
        XCTAssertEqual(phases[0]["stop_progress"] as? Double, 1)
        XCTAssertEqual(phases[0]["settled_progress"] as? Double, 0.75)
        XCTAssertNil(phases[1]["progress"])
    }

    func testOneCallbackPerFrozenAnimationCycleOnMac() throws {
        let before = (RenderLoopClock.enabled, RenderLoopClock.generation)
        defer { (RenderLoopClock.enabled, RenderLoopClock.generation) = before }
        RenderLoopClock.enabled = true
        let motion = BenchMotion()
        motion.begin("scroll", at: 1)
        motion.tick(at: 1.01)
        motion.tick(at: 1.02)
        motion.tick(at: 1.03)
        RenderLoopClock.generation &+= 1
        motion.tick(at: 1.04)
        motion.end(at: 1.045)
        let result = try XCTUnwrap(motion.results(budgetMs: 10))
        let phases = try XCTUnwrap(result["phases"] as? [[String: Any]])
        XCTAssertEqual(phases[0]["tick_offsets_ms"] as? [Double], [10, 40])
        XCTAssertEqual(phases[0]["estimated_missed_refreshes"] as? Int, 2)
    }
}
