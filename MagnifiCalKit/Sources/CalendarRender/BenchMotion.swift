import CalendarEngine
import Foundation

/// Actual TimelineView callback arrivals on a monotonic clock. The legacy metrics
/// still use TimelineView's scheduled dates. Neither source measures GPU presents.
/// Only scripted gestures record samples. Sorting and analysis happen after the run.
@MainActor
public final class BenchMotion {
    private struct Phase {
        let label: String
        let start: Double
        let reference: Double
        let settling: Bool
        var end: Double?
        var ticks: [Double] = []
        var zoomMin: CGFloat?
        var zoomMax: CGFloat?
    }

    private var phases: [Phase] = []
    public private(set) var moves: [(Double, Double)] = []

    private var interruptedSettles = 0

    public init() {}

    public func reset() {
        phases.removeAll(keepingCapacity: true)
        moves.removeAll(keepingCapacity: true)
        interruptedSettles = 0
    }

    public func begin(_ label: String, settling: Bool = false,
                      at now: Double = ProcessInfo.processInfo.systemUptime,
                      reference: Double = Date.timeIntervalSinceReferenceDate) {
        end(at: now)
        phases.append(Phase(label: label, start: now, reference: reference, settling: settling))
        RenderProf.mark("gestureBegin")
    }

    public func tick(at now: Double = ProcessInfo.processInfo.systemUptime, zoom: CGFloat? = nil,
                     animating: @autoclosure () -> Bool = true) {
        guard !phases.isEmpty else { return }
        let i = phases.count - 1
        guard phases[i].end == nil, now.isFinite, now >= phases[i].start,
              phases[i].ticks.last.map({ now > $0 }) ?? true else { return }
        phases[i].ticks.append(now)
        if let zoom, zoom.isFinite {
            phases[i].zoomMin = min(phases[i].zoomMin ?? zoom, zoom)
            phases[i].zoomMax = max(phases[i].zoomMax ?? zoom, zoom)
        }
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
            for time in phase.ticks where time <= end {
                let t = activeMs(time)
                if ticks.last.map({ t > $0 }) ?? true {
                    ticks.append(t)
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
            if let lo = phase.zoomMin, let hi = phase.zoomMax {
                report["zoom_range"] = [Double(lo), Double(hi)]
            }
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
    /// Keep the standard scene's original step count, amplitude and timing.
    func runPinch(engine: CalendarEngine, size: CGSize, interrupt: Bool, steps: Int = 90,
                  pause: (Double) async -> Void) async {
        let pt = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        for _ in 0 ..< 3 {
            for zoomIn in [true, false] {
                let reversing = interrupt && zoomIn
                let amplitude: CGFloat = reversing ? 1.05 : 0.7 * 3
                let count = max(1, reversing ? steps / 2 : steps)
                engine.demoMagnify(delta: 0, atView: pt, began: true, ended: false)
                begin(zoomIn ? "pinch-in" : "pinch-out")
                for _ in 0 ..< count {
                    let delta: CGFloat = (zoomIn ? 1 : -1) * amplitude / CGFloat(count)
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
                await pause(reversing ? 0.055 : 0.35)
                if reversing, engine.isAnimating {
                    interruptedSettles += 1
                }
                end()
            }
        }
    }
}
