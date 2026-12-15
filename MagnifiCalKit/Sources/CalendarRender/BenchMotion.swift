import CalendarEngine
import CalendarGeometry
import Foundation

/// Actual TimelineView callback arrivals on a monotonic clock. The legacy metrics
/// still use TimelineView's scheduled dates. Neither source measures GPU presents.
/// Only scripted gestures record samples. Sorting and analysis happen after the run.
@MainActor
public final class BenchMotion {
    private struct Tick {
        let time: Double
        let zoom: CGFloat?
        let progress: Double?
    }

    private struct Phase {
        let label: String
        let start: Double
        let reference: Double
        let settling: Bool
        var end: Double?
        var ticks: [Tick] = []
        var stopProgress: Double?
        var settledProgress: Double?
        var releaseZoom: [CGFloat]?
        var reversalShift: [CGFloat]?
    }

    private var phases: [Phase] = []
    public private(set) var moves: [(Double, Double)] = []

    private var interruptedSettles = 0
    private var readProgress: (() -> Double)?
    private var generation: UInt64?

    public init() {}

    public func reset() {
        phases.removeAll(keepingCapacity: true)
        moves.removeAll(keepingCapacity: true)
        interruptedSettles = 0
        readProgress = nil
        generation = nil
    }

    public func begin(_ label: String, settling: Bool = false,
                      at now: Double = ProcessInfo.processInfo.systemUptime,
                      reference: Double = Date.timeIntervalSinceReferenceDate) {
        end(at: now)
        landed()
        phases.append(Phase(label: label, start: now, reference: reference, settling: settling))
        RenderProf.mark("gestureBegin")
    }

    /// Sample the actual mirror at a callback, independently of the requested input.
    /// Zero distance is invalid. A layout that fits should skip the scene explicitly.
    public func track(_ label: String, from: CGFloat, to: CGFloat,
                      at now: Double = ProcessInfo.processInfo.systemUptime,
                      position: @escaping () -> CGFloat) {
        begin(label, at: now)
        readProgress = { from == to ? 0 : Double((position() - from) / (to - from)) }
    }

    public enum Page: String {
        case month, week, day
    }

    public func track(_ page: Page, from: Int, to: Int, engine: CalendarEngine) {
        let name = page.rawValue + (to > from ? "-next" : "-previous")
        track(name, from: CGFloat(from), to: CGFloat(to)) {
            func offset(_ anim: PageAnim?) -> CGFloat {
                guard let anim else { return 0 }
                return CGFloat(anim.dir) * anim.p
            }
            switch page {
            case .month: return CGFloat(engine.focus) + offset(engine.snapshotInput().monthAnim)
            case .week: return engine.week
            case .day: return CGFloat(engine.daily.dom) + offset(engine.daily.anim)
            }
        }
    }

    /// Read once after the dwell. A prior move can arrive correctly then snap back.
    private func landed() {
        guard let readProgress, !phases.isEmpty else { return }
        phases[phases.count - 1].settledProgress = readProgress()
        self.readProgress = nil
    }

    public func tick(at now: Double = ProcessInfo.processInfo.systemUptime, zoom: CGFloat? = nil,
                     animating: @autoclosure () -> Bool = true) {
        guard !phases.isEmpty else { return }
        let i = phases.count - 1
        guard phases[i].end == nil, now.isFinite, now >= phases[i].start,
              phases[i].ticks.last.map({ now > $0.time }) ?? true else { return }
        // On Mac several distinct TimelineView dates can belong to one frozen
        // animation clock in the same run-loop cycle. Count that cycle only once.
        if RenderLoopClock.enabled {
            guard generation != RenderLoopClock.generation else { return }
            generation = RenderLoopClock.generation
        }
        phases[i].ticks.append(Tick(time: now, zoom: zoom, progress: readProgress?()))
        if phases[i].settling, !animating() {
            end(at: now)
        }
    }

    /// Cap nominal-duration Mac animations at their existing moving window.
    /// Release phases finish at the first settled tick, or the next interruption.
    public func end(limit: Double? = nil, at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard !phases.isEmpty else { return }
        let i = phases.count - 1
        guard phases[i].end == nil else { return }
        let duration = min(now - phases[i].start, limit ?? .infinity)
        phases[i].end = phases[i].start + duration
        phases[i].stopProgress = readProgress?()
        if !phases[i].settling {
            let start = phases[i].reference
            moves.append((start, start + (limit ?? duration)))
        }
        RenderProf.mark("gestureEnd")
    }

    /// Include a clipped boundary wait only if it already exceeds the frame
    /// budget. A short partial interval must never improve the percentiles.
    public func results(budgetMs: Double, sleepOverlap: (Double, Double) -> Double = { _, _ in 0 }) -> [String: Any]? {
        guard budgetMs.isFinite, budgetMs > 0, let first = phases.first else { return nil }
        if phases.last?.end != nil {
            landed()
        }
        var all = Samples()
        var reports: [[String: Any]] = []
        for phase in phases {
            guard let end = phase.end, end.isFinite, end > phase.start else { continue }
            func activeMs(_ time: Double) -> Double {
                let elapsed = time - phase.start
                let asleep = sleepOverlap(phase.reference, phase.reference + elapsed)
                return max(0, elapsed - max(0, asleep)) * 1000
            }
            let duration = activeMs(end)
            guard duration > 0 else { continue }
            var ticks: [Double] = []
            var progress: [Double] = []
            var zoom: [CGFloat] = []
            for sample in phase.ticks where sample.time <= end {
                let t = activeMs(sample.time)
                guard ticks.last.map({ t > $0 }) ?? true else { continue }
                ticks.append(t)
                if let p = sample.progress, p.isFinite {
                    progress.append(p)
                }
                if let z = sample.zoom, z.isFinite {
                    zoom.append(z)
                }
            }
            var samples = Samples()
            var lateOffsets: [Double] = []
            let boundaries = [0.0] + ticks + [duration]
            for i in 1 ..< boundaries.count {
                let delta = boundaries[i] - boundaries[i - 1]
                guard delta > 0 else { continue }
                let late = delta > budgetMs + 0.5
                if !late && (i == 1 || i == boundaries.count - 1) {
                    continue
                }
                if late {
                    lateOffsets.append(roundMs(boundaries[i - 1]))
                }
                samples.add(delta, budgetMs: budgetMs, late: late)
            }
            samples.worstHalfSecond = worstHalfSecond(ticks, duration: duration)
            all.merge(samples)
            var report = samples.json
            report["phase"] = phase.label
            report["index"] = reports.count + 1
            report["start_ms"] = roundMs((phase.start - first.start) * 1000)
            report["active_ms"] = roundMs(duration)
            report["sleep_ms"] = roundMs((end - phase.start) * 1000 - duration)
            report["tick_offsets_ms"] = ticks.map(roundMs)
            report["late_offsets_ms"] = lateOffsets
            report["first_tick_ms"] = ticks.first.map(roundMs)
            if let lo = zoom.min(), let hi = zoom.max() {
                report["zoom_range"] = [Double(lo), Double(hi)]
            }
            if let stop = phase.stopProgress, let settled = phase.settledProgress,
               stop.isFinite, settled.isFinite {
                report["progress"] = progress
                report["stop_progress"] = stop
                report["settled_progress"] = settled
            }
            report["release_zoom"] = phase.releaseZoom
            report["reversal_shift_points"] = phase.reversalShift
            reports.append(report)
        }
        guard !reports.isEmpty else { return nil }
        var result = all.json
        result["source"] = "timeline_callback_uptime"
        result["budget_ms"] = roundMs(budgetMs)
        result["phases"] = reports
        result["interrupted_settles"] = interruptedSettles
        return result
    }
}

private func roundMs(_ ms: Double) -> Double {
    (ms * 100).rounded() / 100
}

/// Lowest callback rate in any complete 500 ms window in this gesture. A
/// minimum occurs at the phase start or as a tick leaves the open left edge.
/// Count empty windows too, even when a stall spans the entire half-second.
private func worstHalfSecond(_ ticks: [Double], duration: Double) -> Double? {
    guard duration >= 500 - 0.0001 else { return nil }
    var worst = ticks.count
    var lo = 0
    var hi = 0
    for start in [0.0] + ticks {
        let end = start + 500
        guard end <= duration + 0.0001 else { break }
        while lo < ticks.count, ticks[lo] <= start {
            lo += 1
        }
        while hi < ticks.count, ticks[hi] <= end + 0.0001 {
            hi += 1
        }
        worst = min(worst, hi - lo)
    }
    return Double(worst * 2)
}

private struct Samples {
    var deltas: [Double] = []
    var lateCount = 0
    var missed = 0
    var bursts = 0
    var longestBurst = 0
    var delayMs = 0.0
    var worstHalfSecond: Double?
    private var consecutive = 0

    mutating func add(_ delta: Double, budgetMs: Double, late: Bool) {
        deltas.append(delta)
        guard late else {
            consecutive = 0
            return
        }
        if consecutive == 0 {
            bursts += 1
        }
        consecutive += 1
        longestBurst = max(longestBurst, consecutive)
        lateCount += 1
        // Round to nominal display periods. This is an estimate on adaptive-rate displays.
        missed += max(0, Int((delta / budgetMs).rounded()) - 1)
        delayMs += delta - budgetMs
    }

    mutating func merge(_ phase: Samples) {
        deltas += phase.deltas
        lateCount += phase.lateCount
        missed += phase.missed
        bursts += phase.bursts
        longestBurst = max(longestBurst, phase.longestBurst)
        delayMs += phase.delayMs
        if let rate = phase.worstHalfSecond {
            worstHalfSecond = min(worstHalfSecond ?? rate, rate)
        }
    }

    var json: [String: Any] {
        var report: [String: Any] = [
            "intervals": deltas.count,
            "over_budget": lateCount,
            "estimated_missed_refreshes": missed,
            "late_bursts": bursts,
            "longest_late_burst": longestBurst,
            "delay_ms": roundMs(delayMs),
        ]
        report["worst_500ms_fps"] = worstHalfSecond
        let sorted = deltas.sorted()
        if let last = sorted.last {
            report["p50_ms"] = roundMs(sorted[sorted.count / 2])
            report["p95_ms"] = roundMs(sorted[sorted.count * 95 / 100])
            report["p99_ms"] = roundMs(sorted[sorted.count * 99 / 100])
            report["max_ms"] = roundMs(last)
        }
        return report
    }
}

public extension BenchMotion {
    /// The simulator kernel reports the host architecture, so prefer the model
    /// identifier from CoreSimulator. Always encode a plain string in JSON.
    internal static func mobileDevice(_ simulator: String?) -> String {
        if let simulator, !simulator.isEmpty {
            return simulator
        }
        var u = utsname()
        guard uname(&u) == 0 else { return "unknown" }
        return withUnsafeBytes(of: &u.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    /// Whitelist only the controls affecting this benchmark. Never copy the full
    /// environment, store path, user tag, or custom fixture filename into a trace.
    static func setup(viewport: Viewport?) -> [String: Any] {
        let env = ProcessInfo.processInfo.environment
        let controls = [
            "CC_BENCH_HOVER", "CC_BENCH_DWELL", "CC_BENCH_MONTHS", "CC_BENCH_MOUNT_ALL",
            "CC_BENCH_WEEKS", "CC_BENCH_WEEK_MONTH", "CC_BENCH_DASH", "CC_BENCH_DASH_LEVEL",
            "CC_BENCH_DASH_TAB", "CC_BENCH_DASH_PERIOD", "CC_BENCH_DASH_TOGGLES", "CC_BENCH_HOTKEY",
            "CC_BENCH_FLING_STEPS", "CC_BENCH_SWIPE_STEPS", "CC_BENCH_SWIPE_GAP",
            "CC_PERF_OFF", "CC_ZOOMCANVAS_OFF", "CC_BANDGRAIN_OFF", "CC_TOOLBAR", "CC_TRACE", "CC_FPS_HUD",
        ]
        let payload = env["CC_BENCH_PAYLOAD"] ?? "display"
        let synthetic = ["display", "dense", "empty", "todos", "bands"]
        #if os(macOS)
            var count = 0
            sysctlbyname("hw.model", nil, &count, nil, 0)
            var model = [CChar](repeating: 0, count: max(1, count))
            sysctlbyname("hw.model", &model, &count, nil, 0)
            let device = String(cString: model)
        #else
            let device = mobileDevice(env["SIMULATOR_MODEL_IDENTIFIER"])
        #endif
        var result: [String: Any] = [
            "version": 2, "device": device, "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "payload": synthetic.contains(payload) ? payload : "custom",
            "profiled": RenderProf.on, "debug": _isDebugAssertConfiguration(),
            "settings": env.filter { controls.contains($0.key) },
            "cycle_clock": RenderLoopClock.enabled,
        ]
        if let viewport {
            result["viewport_points"] = [viewport.w, viewport.h]
            result["week_days"] = Int(viewport.weekDaysVisible)
            if let touch = viewport.touch {
                result["safe_vertical_points"] = [touch.safeTop, touch.safeBottom]
            }
        }
        return result
    }

    /// A cross-month jump can have a year scroll AND a day fly-in. Both
    /// rebase on their first frame, so a fixed sleep can time a year view
    /// masquerading as a day swipe. Wait for the engine's actual landing.
    static func prepareDay(engine: CalendarEngine, month: Int, day: Int) async -> Bool {
        var landed = false
        engine.jumpToDay(engine.year, month, day) { landed = true }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !landed, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
            engine.wake()
            try? await Task.sleep(for: .milliseconds(16))
        }
        return landed && engine.z == 3 && engine.focus == month && engine.daily.dom == day
    }

    /// Drive identical real pinch gestures on Mac and mobile. The interruption
    /// variant turns back during a fractional zoom's snap toward the week level.
    /// Scale the input to the actual remaining distance. Continuing to drive a
    /// clamped endpoint used to fill half of an interrupted return with idle ticks.
    func runPinch(engine: CalendarEngine, size: CGSize, interrupt: Bool, steps: Int = 90,
                  pause: (Double) async -> Void) async {
        let pt = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        for _ in 0 ..< 3 {
            for zoomIn in [true, false] {
                let reversing = interrupt && zoomIn
                let before = interrupt && !zoomIn ? engine.snapshotInput() : nil
                engine.demoMagnify(delta: 0, atView: pt, began: true, ended: false)
                if var before, phases.last?.settling == true {
                    // Cancel samples wall time. Evaluate both sets of anchors at the
                    // exact same zoom to isolate jumps before the new fingers move.
                    let after = engine.snapshotInput()
                    before.z = after.z
                    let old = timelineInfo(before), new = timelineInfo(after)
                    phases[phases.count - 1].reversalShift = [
                        new.x0 - old.x0, (new.tlTop - new.scroll) - (old.tlTop - old.scroll),
                    ]
                }
                let target: CGFloat = zoomIn ? (reversing ? 1.68 : 3) : 0
                let distance = target - engine.z
                let count = max(1, Int((CGFloat(steps) * abs(distance) / 3).rounded()))
                let ratio = pow(CGFloat(3), distance / CGFloat(count))
                let delta = engine.pinchDelta(ratio: ratio, spreadPerLevel: 3)
                track(zoomIn ? "pinch-in" : "pinch-out", from: engine.z, to: target) { engine.z }
                for _ in 0 ..< count {
                    engine.demoMagnify(delta: delta, atView: pt, began: false, ended: false)
                    engine.wake()
                    await pause(0.008)
                }
                end()
                engine.demoMagnify(delta: 0, atView: pt, began: false, ended: true)
                // A clamped endpoint can still have a zero-distance tween.
                // Exclude those stationary callbacks from moving statistics.
                if engine.isAnimating, abs(engine.z - engine.z.rounded()) > 0.0001 {
                    begin("pinch-release", settling: true)
                }
                let released = engine.z
                await pause(reversing ? 0.055 : 0.35)
                if reversing, phases.last?.settling == true {
                    phases[phases.count - 1].releaseZoom = [released, engine.z]
                    // A tween may exist without having drawn even one moving frame.
                    if engine.isAnimating, engine.z > released, engine.z < released.rounded() {
                        interruptedSettles += 1
                    }
                }
                end()
            }
        }
    }
}
