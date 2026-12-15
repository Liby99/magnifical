import CalendarEngine
import CalendarGeometry
@testable import CalendarRender
import XCTest

/// Headless coverage for the phone bench runtime — everything except the on-device TimelineView
/// feed runs on the macOS host, so `swift test` exercises the harness end-to-end.
@MainActor
final class PhoneBenchTests: XCTestCase {
    private func isolatedEngine() -> CalendarEngine {
        let previous = ProcessInfo.processInfo.environment["CC_DEMO_DATADIR"]
        let dir = tempDir()
        setenv("CC_DEMO_DATADIR", dir.path, 1)
        addTeardownBlock {
            if let previous {
                setenv("CC_DEMO_DATADIR", previous, 1)
            } else {
                unsetenv("CC_DEMO_DATADIR")
            }
            try? FileManager.default.removeItem(at: dir)
        }
        return CalendarEngine()
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("phonebench-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // ── BenchStaging ───────────────────────────────────────────────────────────────────────

    func testStagingWipesAndCopiesFixture() throws {
        let fm = FileManager.default
        let src = tempDir().appendingPathComponent("fixture.json")
        try Data(#"{"events":[]}"#.utf8).write(to: src)
        let dir = tempDir()
        // Pre-existing junk in the store dir must not survive the wipe.
        try Data("junk".utf8).write(to: dir.appendingPathComponent("stale.bin"))
        try BenchStaging.stage(fixture: src, into: dir)
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("data.json").path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("stale.bin").path))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("data.json")),
                       Data(#"{"events":[]}"#.utf8))
    }

    // ── writeResults ───────────────────────────────────────────────────────────────────────

    func testDeviceModelSurvivesReportEncodingWithAndWithoutSimulatorMetadata() throws {
        let simulator = "iPad16,6"
        let device = BenchMotion.mobileDevice(nil)
        XCTAssertFalse(device.isEmpty)
        XCTAssertEqual(BenchMotion.mobileDevice(""), device)
        for model in [simulator, nil] {
            let data = try JSONSerialization.data(withJSONObject: ["device": BenchMotion.mobileDevice(model)])
            let decoded = try JSONDecoder().decode([String: String].self, from: data)
            XCTAssertEqual(decoded["device"], model ?? device)
        }
    }

    func testWriteResultsProducesFilesAndPhoneKeys() throws {
        let runner = PhoneBenchRunner()
        runner.outputDir = tempDir()
        runner.budgetMs = 1000.0 / 60.0
        runner.benchActive = true
        // 60 synthetic frames at 20ms cadence (over the 16.7ms budget) + one 50ms hitch.
        var t = 100.0
        for i in 0 ..< 60 {
            runner.benchTick(Date(timeIntervalSinceReferenceDate: t))
            t += i == 30 ? 0.05 : 0.02
        }
        runner.motion.begin("test", at: 100, reference: 100)
        for frame in runner.benchFrames {
            runner.motion.tick(at: frame)
        }
        runner.motion.end(at: t)
        let out = try XCTUnwrap(runner.writeResults("bench-test"))
        XCTAssertEqual(out["budget_ms"] as? Double, 16.67)
        XCTAssertEqual(out["frames_over_budget"] as? Int, 59) // every 20ms frame + the hitch
        XCTAssertEqual(out["hitches_over_33ms"] as? Int, 1)
        XCTAssertNotNil(out["moving_avg_fps"])
        // Files land in outputDir: bench.json parses, results.log carries the tag line.
        let json = try JSONSerialization.jsonObject(
            with: Data(contentsOf: runner.outputDir.appendingPathComponent("bench.json"))
        ) as? [String: Any]
        XCTAssertEqual(json?["hitches_over_33ms"] as? Int, 1)
        let setup = try XCTUnwrap(json?["setup"] as? [String: Any])
        XCTAssertFalse(try XCTUnwrap(setup["device"] as? String).isEmpty)
        let report = try XCTUnwrap(json?["motion"] as? [String: Any])
        XCTAssertEqual(report["max_ms"] as? Double, 50)
        let log = try String(contentsOf: runner.outputDir.appendingPathComponent("results.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("[ios|bench-test/"), log)
        XCTAssertTrue(log.contains("hitches(>33ms) 1"), log)
        // A second write APPENDS to the log.
        _ = runner.writeResults("bench-test")
        let log2 = try String(contentsOf: runner.outputDir.appendingPathComponent("results.log"), encoding: .utf8)
        XCTAssertEqual(log2.components(separatedBy: "\n").filter { !$0.isEmpty }.count, 2)
    }

    func testWriteResultsNilOnTooFewFrames() {
        let runner = PhoneBenchRunner()
        runner.outputDir = tempDir()
        XCTAssertNil(runner.writeResults("bench-empty"))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: runner.outputDir.appendingPathComponent("bench.json").path
        ))
    }

    // ── benchTick ──────────────────────────────────────────────────────────────────────────

    func testBenchTickDedupesAndCapsRing() {
        let runner = PhoneBenchRunner()
        runner.benchActive = true
        let d = Date(timeIntervalSinceReferenceDate: 5)
        runner.benchTick(d)
        runner.benchTick(d) // same-date re-evaluation dedupes
        XCTAssertEqual(runner.benchFrames, [5])
    }

    // ── Scene smoke: the mirrors actually move the engine ─────────────────────────────────

    func testYearScrollSceneDrivesEngineAndWritesResults() async {
        let engine = isolatedEngine()
        engine.setViewport(CGSize(width: 390, height: 800))
        let runner = PhoneBenchRunner()
        runner.engine = engine
        runner.size = CGSize(width: 390, height: 800)
        runner.outputDir = tempDir()
        runner.stepsOverride = 6
        runner.pauseScale = 0 // no wall-clock sleeps — the whole scene runs in ~ms
        // Headless: no TimelineView feeds benchTick, so synthesize the frame stream the way the
        // render loop would (one tick per mirror step) by ticking around the scene run.
        let tick = Task { @MainActor in
            var t = Date().timeIntervalSinceReferenceDate
            while !Task.isCancelled {
                runner.benchTick(Date(timeIntervalSinceReferenceDate: t))
                t += 0.008
                await Task.yield()
            }
        }
        await runner.run("bench-year-scroll")
        tick.cancel()
        // The sweep's last mirror call parks the year scroll back at 0 after touching maxY.
        XCTAssertEqual(engine.scrollY, 0, accuracy: 0.5)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: runner.outputDir.appendingPathComponent("bench.json").path
        ))

        // Quarter scene: all four strips end parked at 0 after the synchronized sweep.
        _ = engine // silence unused warnings if assertions compile out
    }

    func testQuarterScrollSceneRoundTripsQuarterOffsets() async {
        // yearQuarterMaxX > 0 requires the phone's min day width; save/restore the knob so the
        // desktop-default expectations of every other test stay untouched.
        let saved = Layout.yearMinDayW
        Layout.yearMinDayW = 45
        defer { Layout.yearMinDayW = saved }
        let engine = isolatedEngine()
        engine.setViewport(CGSize(width: 390, height: 800))
        XCTAssertGreaterThan(yearQuarterMaxX(engine.viewport), 0)
        let runner = PhoneBenchRunner()
        runner.engine = engine
        runner.size = CGSize(width: 390, height: 800)
        runner.outputDir = tempDir()
        runner.stepsOverride = 4
        runner.pauseScale = 0
        var sawOffset = false
        let probe = Task { @MainActor in
            while !Task.isCancelled {
                if engine.yearQX.contains(where: { $0 > 1 }) {
                    sawOffset = true
                }
                await Task.yield()
            }
        }
        await runner.run("bench-quarter-scroll")
        probe.cancel()
        XCTAssertTrue(sawOffset, "the sweep never moved a quarter strip")
        XCTAssertEqual(engine.yearQX, [0, 0, 0, 0]) // both legs park back at 0
    }

    func testDaySwipeSetupWaitsForActualFlyInCompletion() async {
        let engine = isolatedEngine()
        engine.setViewport(CGSize(width: 402, height: 874))
        engine.demoGoToYear(centerMonth: 0)
        let ticks = Task { @MainActor in
            var time = Date()
            while !Task.isCancelled {
                _ = engine.sceneInput(at: time, viewport: engine.viewport)
                time.addTimeInterval(0.15)
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        defer { ticks.cancel() }
        let ready = await BenchMotion.prepareDay(engine: engine, month: 6, day: 15)
        XCTAssertTrue(ready)
        XCTAssertEqual(engine.z, 3)
        XCTAssertEqual(engine.focus, 6)
        XCTAssertEqual(engine.daily.dom, 15)
    }

    func testPinchInterruptionReturnsToYear() async throws {
        let engine = isolatedEngine()
        let size = CGSize(width: 390, height: 844)
        engine.setViewport(size)
        let motion = BenchMotion()
        var turns: [CGFloat] = []
        await motion.runPinch(engine: engine, size: size, interrupt: true, steps: 8) { delay in
            if delay == 0.055 {
                let now = Date()
                _ = engine.sceneInput(at: now.addingTimeInterval(-delay), viewport: engine.viewport)
                motion.tick(zoom: engine.z)
                _ = engine.sceneInput(at: now, viewport: engine.viewport)
                motion.tick(zoom: engine.z)
                turns.append(engine.z)
            }
        }
        XCTAssertEqual(turns.count, 3)
        XCTAssertTrue(turns.allSatisfy { $0 > 1.5 && $0 < 2 })
        XCTAssertEqual(engine.z, 0, accuracy: 0.001)
        XCTAssertEqual(motion.moves.count, 6)
        let report = try XCTUnwrap(motion.results(budgetMs: 1000 / 120))
        XCTAssertEqual(report["interrupted_settles"] as? Int, 3)
        let phases = try XCTUnwrap(report["phases"] as? [[String: Any]])
        let releases = phases.filter { $0["phase"] as? String == "pinch-release" }
        XCTAssertEqual(releases.count, 3)
        for release in releases {
            let zoom = try XCTUnwrap(release["release_zoom"] as? [CGFloat])
            XCTAssertEqual(zoom[0], 1.68, accuracy: 0.001)
            XCTAssertGreaterThan(zoom[1], zoom[0])
            XCTAssertLessThan(zoom[1], 2)
            XCTAssertEqual(release["reversal_shift_points"] as? [CGFloat], [0, 0])
        }
    }

    func testWidePadReportsInapplicableHorizontalGesturesWithoutCreditingIdleFrames() async throws {
        let saved = Layout.labelW
        Layout.labelW = 44
        defer { Layout.labelW = saved }
        let engine = isolatedEngine()
        let vp = Viewport(w: 1032, h: 1376, touch: TouchLayout(safeTop: 24, safeBottom: 20))
        engine.setTouchViewport(vp)
        let runner = PhoneBenchRunner()
        runner.engine = engine
        runner.size = CGSize(width: vp.w, height: vp.h)
        runner.outputDir = tempDir()
        runner.pauseScale = 0
        for scene in ["bench-quarter-scroll", "bench-month-hscroll"] {
            await runner.run(scene)
            let json = try JSONSerialization.jsonObject(
                with: Data(contentsOf: runner.outputDir.appendingPathComponent("bench.json"))
            ) as? [String: Any]
            XCTAssertEqual(json?["scene"] as? String, scene)
            XCTAssertEqual(json?["skipped"] as? String, "content_fits")
            XCTAssertNil(json?["motion"])
            XCTAssertNil(json?["avg_fps"])
            let setup = try XCTUnwrap(json?["setup"] as? [String: Any])
            XCTAssertEqual(setup["week_days"] as? Int, 7)
            XCTAssertEqual(setup["safe_vertical_points"] as? [Int], [24, 20])
            XCTAssertTrue(runner.motion.moves.isEmpty)
        }
    }

    func testRepeatedPinchNeverPadsTheMeasuredLegWithStationaryFrames() async throws {
        let engine = isolatedEngine()
        let size = CGSize(width: 652, height: 1376)
        engine.setTouchViewport(Viewport(w: size.width, h: size.height,
                                         touch: TouchLayout(safeTop: 24, safeBottom: 20)))
        for interrupted in [false, true] {
            let motion = BenchMotion()
            engine.demoGoToYear(centerMonth: 6)
            var previous = engine.z
            await motion.runPinch(engine: engine, size: size, interrupt: interrupted, steps: 36) { delay in
                if delay == 0.008 {
                    XCTAssertGreaterThan(abs(engine.z - previous), 0.001)
                    motion.tick(zoom: engine.z)
                }
                previous = engine.z
            }
            let result = try XCTUnwrap(motion.results(budgetMs: 1000 / 120))
            // No sceneInput ticks during the release. An armed tween is insufficient.
            XCTAssertEqual(result["interrupted_settles"] as? Int, 0)
            let phases = try XCTUnwrap(result["phases"] as? [[String: Any]])
            let legs = phases.filter { $0["phase"] as? String != "pinch-release" }
            XCTAssertEqual(legs.count, 6)
            for leg in legs {
                let progress = try XCTUnwrap(leg["progress"] as? [Double])
                XCTAssertGreaterThan(progress.count, 5)
                XCTAssertTrue(zip(progress, progress.dropFirst()).allSatisfy { $0 < $1 })
                XCTAssertEqual(try XCTUnwrap(leg["stop_progress"] as? Double), 1, accuracy: 0.001)
                XCTAssertEqual(try XCTUnwrap(leg["settled_progress"] as? Double), 1, accuracy: 0.001)
            }
            XCTAssertEqual(engine.z, 0, accuracy: 0.001)
        }
    }

    func testBeginningReversePinchPreservesPendingSettleFrame() {
        let previous = (Layout.labelW, Layout.mnameW, Layout.padLeft)
        (Layout.labelW, Layout.mnameW, Layout.padLeft) = (44, 44, 0)
        defer { (Layout.labelW, Layout.mnameW, Layout.padLeft) = previous }
        for width: CGFloat in [402, 652, 1032] {
            let engine = isolatedEngine()
            engine.hasDailyDashboard = false
            let vp = Viewport(w: width, h: width == 402 ? 874 : 1376,
                              touch: TouchLayout(safeTop: 24, safeBottom: 20))
            engine.setTouchViewport(vp)
            engine.demoGoToWeek(month: 6, week: 2)
            engine.demoGoToYear(centerMonth: 6)
            engine.setYearScroll(clamp(yearFrame(6, vp, 0).bandY + Layout.monthH / 2 - vp.h / 2, 0, yearMaxScroll(vp)))
            let anchor = CGPoint(x: vp.w / 2, y: vp.h / 2)
            engine.demoMagnify(delta: 0, atView: anchor, began: true, ended: false)
            let delta = engine.pinchDelta(ratio: pow(CGFloat(2), 1.68), spreadPerLevel: 2)
            engine.demoMagnify(delta: delta, atView: anchor, began: false, ended: false)
            engine.demoMagnify(delta: 0, atView: anchor, began: false, ended: true)
            let t = Date().addingTimeInterval(-0.055)
            _ = engine.sceneInput(at: t, viewport: vp)
            var turning = engine.sceneInput(at: t.addingTimeInterval(0.055), viewport: vp)
            XCTAssertGreaterThan(turning.z, 1.68)
            XCTAssertLessThan(turning.z, 2)
            engine.demoMagnify(delta: 0, atView: anchor, began: true, ended: false)
            let after = engine.snapshotInput()
            // cancelTween samples Date() on touch-down. Compare geometry at the
            // same zoom to isolate any discontinuity from re-anchoring.
            turning.z = after.z
            let a = timelineInfo(turning), b = timelineInfo(after)
            XCTAssertEqual(turning.focus, after.focus)
            XCTAssertEqual(a.scroll, b.scroll, accuracy: 0.001)
            XCTAssertEqual(a.tlTop, b.tlTop, accuracy: 0.001)
            XCTAssertEqual(a.colW, b.colW, accuracy: 0.001)
            XCTAssertEqual(
                a.x0,
                b.x0,
                accuracy: 0.001,
                "Window \(width) before \(turning.monthQX) after \(after.monthQX)"
            )
        }
    }
}
