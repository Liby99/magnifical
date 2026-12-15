// Offscreen Mac harness for the shared event overlay. No CalendarEngine instance,
// window, calendar store, credentials or display link. See bench/PHONE.md.
import AppKit
import CalendarEngine
import CalendarGeometry
import CalendarRender
import SwiftUI

@main @MainActor
enum CalendarBench {
    static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 2, args[0] == "fixture" {
            let year = Calendar(identifier: .gregorian).component(.year, from: Date())
            let state = try BenchStaging.synthetic(args[1], year: year)
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(state))
            return
        }
        if args.first == "compare", args.count == 3 || (args.count == 4 && args[3] == "--allow-rounding") {
            let ok = try compareFrames(URL(fileURLWithPath: args[1]), URL(fileURLWithPath: args[2]),
                                       allowRounding: args.count == 4)
            if !ok {
                exit(1)
            }
            return
        }
        let adaptive = args.first == "adaptive"
        guard (2 ... 3).contains(args.count), adaptive || args[0] == "overlay" else {
            print("Usage: calendar-bench fixture <payload> | (overlay|adaptive) <payload> [snapshot-directory]")
            print("       calendar-bench compare <before-directory> <after-directory> [--allow-rounding]")
            exit(2)
        }
        let fixture = try BenchStaging.synthetic(args[1], year: 2026)
        let snapshots = args.count == 3 ? URL(fileURLWithPath: args[2], isDirectory: true) : nil
        if let snapshots {
            try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        }
        print("Overlay CPU only • \(args[1]) • \(fixture.events.count) events • \(fixture.bands.count) bands")
        let theme = Theme(dark: false)
        let tracks = Array(repeating: TRACKS.map(\.name), count: 12)
        let fixed = [Viewport(w: 1440, h: 840), Viewport(w: 1032, h: 1376), Viewport(w: 390, h: 844)]
        for vp in adaptive ? adaptiveWindows() : fixed {
            let width = Int(vp.w), height = Int(vp.h)
            // Keep the historical overlay workload available for reproducible A/B comparisons.
            let touch = adaptive || width != 1440
            if touch {
                Layout.labelW = 44
                Layout.mnameW = 44
                Layout.padLeft = 0
                if !adaptive {
                    Layout.yearMinDayW = 45
                    Layout.weekDaysVisible = 3
                }
                BandStyle.titleSize = 15
            }
            func scene(_ z: CGFloat, turn: CGFloat? = nil, week: CGFloat = 0, day: CGFloat = 0) -> SceneInput {
                var g = SceneInput(z: z, focus: 6, week: 2, vp: vp, scrollY: 0, tlScroll: 360,
                                   now: Date(timeIntervalSince1970: 1_784_107_800), year: 2026,
                                   daily: DailyState(dom: 15, frac: touch ? 1 : 0.45),
                                   monthAnim: turn.map { PageAnim(dir: 1, p: $0) },
                                   animating: z != z.rounded() || turn != nil, mainTz: "America/Los_Angeles")
                guard adaptive else { return g }
                // Centre July 15's band and event column. A fixed week index leaves
                // the target offscreen on a three-column window.
                let y = yearFrame(g.focus, vp, 0).bandY + Layout.monthH / 2 - vp.h / 2
                g.scrollY = clamp(y, 0, yearMaxScroll(vp))
                let x = 14.5 * yearDayW(vp) - (vp.w - Layout.labelW) / 2
                g.monthQX = clamp(x, 0, yearQuarterMaxX(vp))
                g.yearQX[g.focus / 3] = g.monthQX
                let slot = CGFloat(firstDOW(g.year, g.focus)) + 14.5
                g.week = (slot - vp.weekDaysVisible / 2) / 7 + week
                g.tlScroll = timelineInfo(g).maxScroll / 2
                if day >= 1 {
                    g.daily.dom += 1
                } else if day > 0 {
                    g.daily.anim = PageAnim(dir: 1, p: day)
                }
                return g
            }
            func overlay(_ input: SceneInput, theme: Theme) -> EventsOverlay {
                EventsOverlay(input: input, events: fixture.events, bands: fixture.bands,
                              selected: nil, hovered: nil, drawerOpen: false, editingId: nil,
                              perfMode: touch, monthLive: input.monthAnim != nil, theme: theme)
            }
            let turns = (0 ... 40).map { scene(1, turn: CGFloat($0) / 40) }
            let pinch = (0 ... 90).map { scene(CGFloat($0) / 30) }
            var sweeps = [("swipe", turns), ("pinch", pinch)]
            if adaptive {
                print("Window \(width)x\(height) • \(Int(vp.weekDaysVisible)) week columns")
                let steps = (0 ... 40).map { CGFloat($0) / 40 }
                sweeps.append(("week", steps.map { scene(2, week: $0) }))
                sweeps.append(("day", steps.map { scene(3, day: $0) }))
            }
            for (name, inputs) in sweeps {
                // Exercise the real body path, including all pre-mounted neighbors. This
                // excludes layout, Canvas drawing and compositor work. Never infer fps.
                let views = inputs.map { overlay($0, theme: theme) }
                for pass in 0 ... 3 {
                    let ms = views.map { view -> Double in
                        let start = DispatchTime.now().uptimeNanoseconds
                        let body = view.body
                        return withExtendedLifetime(body) {
                            Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                        }
                    }.sorted()
                    let label = pass == 0 ? "first" : "warm-\(pass)"
                    print(String(
                        format: "\(width)x\(height) \(name) \(label) n=\(ms.count) p50=%.3f p95=%.3f max=%.3f ms",
                        ms[ms.count / 2],
                        ms[ms.count * 95 / 100],
                        ms.last!
                    ))
                }
            }
            guard let snapshots else { continue }
            for dark in [false, true] {
                let theme = Theme(dark: dark)
                var states = [scene(1), scene(1, turn: 0.45), scene(1.65), scene(2), scene(2.55), scene(3)]
                if adaptive {
                    states += [scene(0), scene(0.55), scene(1, turn: 0.85), scene(2, week: 0.5),
                               scene(3, day: 0.5), scene(3, day: 1)]
                }
                for (index, input) in states.enumerated() {
                    let canvas = ZStack {
                        theme.bg
                        Canvas { ctx, _ in SceneRenderer.drawBelow(input: input, in: &ctx, theme: theme) }
                        overlay(input, theme: theme)
                        Canvas { ctx, _ in
                            SceneRenderer.drawMid(
                                input: input,
                                deadlines: fixture.deadlines,
                                selected: nil,
                                in: &ctx,
                                theme: theme
                            )
                        }
                        if adaptive {
                            DeadlinesOverlay(input: input, deadlines: fixture.deadlines, selected: nil,
                                             hovered: nil, drawerOpen: false, theme: theme)
                            Canvas { ctx, _ in
                                SceneRenderer.drawAbove(input: input, tracks: tracks, in: &ctx, theme: theme)
                            }
                        }
                    }
                    .frame(width: vp.w, height: vp.h)
                    .environment(\.colorScheme, dark ? .dark : .light)
                    let image = ImageRenderer(content: canvas)
                    guard let cg = image.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(
                        using: .png,
                        properties: [:]
                    ) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let path = "\(width)-\(dark ? "dark" : "light")-\(index).png"
                    try png.write(to: snapshots.appendingPathComponent(path))
                }
            }
        }
    }

    private static func adaptiveWindows() -> [Viewport] {
        let phone = TouchLayout(safeTop: 59, safeBottom: 34)
        let tablet = TouchLayout(safeTop: 24, safeBottom: 20)
        var windows = [Viewport(w: 402, h: 874, touch: phone)]
        for (w, h): (CGFloat, CGFloat) in [(834, 1210), (1032, 1376)] {
            windows.append(Viewport(w: w, h: h, touch: tablet))
            if let dock = TouchLayout.dashboardWidth(available: w, compactHeight: false) {
                windows.append(Viewport(w: w - dock, h: h, touch: tablet))
            }
        }
        windows.append(Viewport(w: 1376, h: 1032, touch: tablet))
        return windows
    }
}
