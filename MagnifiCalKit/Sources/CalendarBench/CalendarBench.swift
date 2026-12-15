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
        guard (2 ... 3).contains(args.count), args[0] == "overlay" else {
            print("Usage: calendar-bench fixture <payload> | overlay <payload> [snapshot-directory]")
            exit(2)
        }
        let fixture = try BenchStaging.synthetic(args[1], year: 2026)
        let snapshots = args.count == 3 ? URL(fileURLWithPath: args[2], isDirectory: true) : nil
        if let snapshots {
            try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        }
        print("Overlay CPU only • \(args[1]) • \(fixture.events.count) events • \(fixture.bands.count) bands")
        let theme = Theme(dark: false)
        for (width, height) in [(1440, 840), (1032, 1376), (390, 844)] {
            let vp = Viewport(w: CGFloat(width), h: CGFloat(height))
            // Match the compact touch layout on narrower surfaces in this standalone process.
            let touch = width != 1440
            if touch {
                Layout.labelW = 44
                Layout.mnameW = 44
                Layout.padLeft = 0
                Layout.yearMinDayW = 45
                Layout.weekDaysVisible = 3
                BandStyle.titleSize = 15
            }
            func scene(_ z: CGFloat, turn: CGFloat? = nil) -> SceneInput {
                SceneInput(z: z, focus: 6, week: 2, vp: vp, scrollY: 0, tlScroll: 360,
                           now: Date(timeIntervalSince1970: 1_784_107_800), year: 2026,
                           daily: DailyState(dom: 15, frac: touch ? 1 : 0.45),
                           monthAnim: turn.map { PageAnim(dir: 1, p: $0) },
                           animating: z != z.rounded() || turn != nil, mainTz: "America/Los_Angeles")
            }
            func overlay(_ input: SceneInput, theme: Theme) -> EventsOverlay {
                EventsOverlay(input: input, events: fixture.events, bands: fixture.bands,
                              selected: nil, hovered: nil, drawerOpen: false, editingId: nil,
                              perfMode: touch, monthLive: input.monthAnim != nil, theme: theme)
            }
            let turns = (0 ... 40).map { scene(1, turn: CGFloat($0) / 40) }
            let pinch = (0 ... 90).map { scene(CGFloat($0) / 30) }
            for (name, inputs) in [("swipe", turns), ("pinch", pinch)] {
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
                let states = [scene(1), scene(1, turn: 0.45), scene(1.65), scene(2), scene(2.55), scene(3)]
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
}
