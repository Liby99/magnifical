// Shared iPhone and iPad app shell. CalendarEngine stores and syncs user
// edits, while CalendarRender draws the same continuous canvas as the Mac.

import CalendarEngine
import CalendarGeometry
import CalendarRender
import SwiftUI
import UIKit

@main
struct CalendarPhoneApp: App {
    /// One engine + one bench runner for the process. Constructed in init() BODY (not property
    /// defaults) because bench-payload staging must land on disk before the engine loads the
    /// store — property defaults run before the init body ever gets a chance.
    @State private var engine: CalendarEngine
    @State private var bench: PhoneBenchRunner
    @State private var watch: WatchCalendarPublisher?

    init() {
        // Phone-fit layout, write-once before the first render (see Layout.labelW/padLeft):
        // gutter collapses to just the rotated month name (no track-name column — the
        // desktop's 250pt gutter would eat most of a portrait screen), flush to the left
        // edge, so the day grid gets the full remaining width (padRight is already 0).
        // 44pt (vs the desktop name zone's 28) so the month timeline's in-gutter hour
        // labels ("9AM") fit; mnameW matches it, which is what flags compact-gutter mode.
        Layout.labelW = 44
        Layout.mnameW = 44
        Layout.padLeft = 0
        // Top and bottom insets, minimum day widths and week columns belong to each
        // measured Viewport. They change with rotation, window size and dashboard placement.
        // Larger event titles: only a screenful of cells is visible at a time on the phone.
        BandStyle.titleSize = 15
        NativeDash.readOnly = false

        // Bench mode (CC_DEMO=bench-*, set in the MagnifiCalPhoneBench scheme): stage the payload
        // into the throwaway Documents/bench-store dir BEFORE the engine loads — the ItemStore
        // base-dir redirect (calendarKitBaseDir) points every demo-mode read there, so a bench
        // run never touches the real store, and isDemoMode also disables sync/import/notify.
        if CalendarEngine.isDemoMode {
            Self.stageBenchPayload()
        }

        // Keep the engine's edge gestures. Only a deliberate pull past the
        // last page should change the month or year.
        let e = CalendarEngine()
        #if DEBUG && targetEnvironment(simulator)
            if CalendarEngine.isDemoMode, ProcessInfo.processInfo.environment["CC_BENCH_PAYLOAD"] == "recovery" {
                guard let old = e.createCalendar(named: "Field work") else { fatalError("Could not stage test calendar") }
                e.beginSyncTracking()
                e.onLocalChange = { _, _ in }
                _ = e.createTimedEvent(year: e.year, month: 4, day: 6, startHour: 9, endHour: 10,
                                       title: "Harbor check", color: "blue")
                precondition(e.applyRemoteCalendars(upserts: [], deletes: [old]))
            }
        #endif
        e.maxZ = 3 // pinch zoom reaches every level — all four touch drivers are mounted
        e.hasDailyDashboard = false // no dashboard webview → day view is a full-width day column
        _engine = State(initialValue: e)
        _watch = State(initialValue: WatchCalendarPublisher(engine: e))

        // The bench runner is inert outside CC_DEMO/CC_FPS_HUD runs (benchTick is a cheap
        // no-op). Frame budget from the real display, so the HUD tints and frames_over_budget
        // are display-rate-aware (60 Hz non-Pro vs 120 Hz ProMotion).
        _bench = State(initialValue: PhoneBenchRunner())
    }

    /// Benchmark resources come from deterministic code. Never ship calendar dumps in an app bundle.
    private static func stageBenchPayload() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("bench-store", isDirectory: true)
        let spec = ProcessInfo.processInfo.environment["CC_BENCH_PAYLOAD"] ?? "display"
        do {
            #if DEBUG && targetEnvironment(simulator)
                if spec == "resume-test-store" { return }
                if spec == "recovery" {
                    try BenchStaging.stageSynthetic("empty", into: dir)
                    return
                }
                if spec == "display-copies" {
                    let url = docs.appendingPathComponent("bench-payloads/provider-transfer.json")
                    let packet = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
                    try BenchStaging.stageDisplayCopies(packet, into: dir)
                    return
                }
            #endif
            if spec.hasPrefix("documents:") {
                let name = String(spec.dropFirst("documents:".count))
                guard !name.isEmpty, !name.contains("/") else { throw CocoaError(.fileReadInvalidFileName) }
                let fixture = docs.appendingPathComponent("bench-payloads").appendingPathComponent(name + ".json")
                try BenchStaging.stage(fixture: fixture, into: dir)
            } else {
                try BenchStaging.stageSynthetic(spec, into: dir)
            }
        } catch {
            // Never silently benchmark the previous run's store on a typo or missing file.
            try? BenchStaging.stageSynthetic("empty", into: dir)
            print("PhoneBench: staging failed, using empty store", error)
        }
    }

    /// Read the unexpanded window here. Only the canvas inside PhoneCalendarView extends
    /// under the system bars. Toolbars and a docked dashboard stay in the safe rectangle.
    private struct PhoneCalendarRoot: View {
        let engine: CalendarEngine
        let bench: PhoneBenchRunner

        var body: some View {
            GeometryReader { geo in
                PhoneCalendarView(engine: engine, bench: bench, window: MobileCalendarWindow(geo))
                    .background(DisplayProbe(bench: bench).allowsHitTesting(false))
            }
            .ignoresSafeArea(.keyboard)
            .modifier(CalendarStorageStatus(engine: engine))
        }
    }

    /// A resizable iPad window may move to a different display. Get its actual display
    /// budget once attached, including on an external screen, without querying UIScreen.main.
    private struct DisplayProbe: UIViewRepresentable {
        let bench: PhoneBenchRunner

        final class Probe: UIView {
            weak var bench: PhoneBenchRunner?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                refreshBudget()
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                refreshBudget()
            }

            private func refreshBudget() {
                guard let screen = window?.windowScene?.screen else { return }
                bench?.budgetMs = 1000.0 / Double(max(30, screen.maximumFramesPerSecond))
            }
        }

        func makeUIView(context: Context) -> Probe { Probe() }

        func updateUIView(_ view: Probe, context: Context) {
            view.bench = bench
        }
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some SwiftUI.Scene { // CalendarGeometry also has a `Scene` (the render item list)
        WindowGroup {
            PhoneCalendarRoot(engine: engine, bench: bench)
                .onAppear { watch?.activate() }
                .onChange(of: watch == nil ? nil : engine.watchCalendarChange) { _, _ in watch?.schedule() }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    watch?.schedule()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                engine.flushPendingEdits()
            } else if !CalendarEngine.isDemoMode {
                watch?.activate()
                engine.syncNow()
                PhoneSettingsBridge.apply(engine) // consume + publish Settings ▸ MagnifiCal
                // Only developer sessions should decode every inactive store and write a diagnostic file.
                #if DEBUG
                    if ProcessInfo.processInfo.environment["CC_STORE_CENSUS"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                            engine.logStoreCensus(reason: "foreground+8s")
                        }
                    }
                #endif
            }
        }
    }
}

/// The app's half of Settings ▸ MagnifiCal (Settings.bundle): system Settings pages are STATIC
/// plists over UserDefaults, so the app PUBLISHES live state into read-only rows and CONSUMES
/// the one writable field on every foreground. Calendar switching = type a name into "Switch
/// to", reopen the app; the bridge matches it (case/whitespace-insensitive) and switches.
enum PhoneSettingsBridge {
    @MainActor static func apply(_ engine: CalendarEngine) {
        let d = UserDefaults.standard
        // Consume a pending switch request first, so the publish below reflects the result.
        let req = (d.string(forKey: "cc.settings.requestedCalendar") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !req.isEmpty {
            d.removeObject(forKey: "cc.settings.requestedCalendar") // one-shot
            if let match = engine.allCalendars.first(where: { $0.name.lowercased() == req.lowercased() }),
               match.id != engine.activeCalendar?.id {
                engine.switchCalendar(to: match.id)
            }
        }
        // Apple Calendar import (Settings ▸ MagnifiCal ▸ "Import from Apple Calendar").
        // The static page owns only the master toggle; connect selects ALL of the phone's
        // calendars (a static plist can't render a picker) and iOS shows the access prompt.
        let wantApple = d.bool(forKey: "cc.settings.appleImport")
        if wantApple, !engine.appleSyncEnabled {
            Task { @MainActor in
                let ok = await engine.connectAppleCalendarAllCalendars()
                if !ok {
                    d.set(false, forKey: "cc.settings.appleImport") // denied → reflect back
                }
                publishAppleRows(engine, d)
            }
        } else if !wantApple, engine.appleSyncEnabled {
            engine.appleSyncEnabled = false
            engine.importAppleCalendar() // disabled → clears the imported layer
        } else if engine.appleSyncEnabled {
            engine.importAppleCalendar() // enabled → refresh on every foreground (cheap)
        }
        publishAppleRows(engine, d)

        // Publish the live state the static page displays.
        d.set(engine.activeCalendar?.name ?? "Main", forKey: "cc.settings.activeCalendarName")
        d.set(engine.allCalendars.map(\.name).joined(separator: ", "),
              forKey: "cc.settings.calendarList")
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        d.set("\(v) (\(b))", forKey: "cc.settings.version")
    }

    /// The Apple-import status rows the static Settings page displays.
    @MainActor private static func publishAppleRows(_ engine: CalendarEngine, _ d: UserDefaults) {
        let access = switch CalendarEngine.appleAccess {
        case .authorized: "Granted"
        case .denied: "Denied — enable in Settings ▸ Privacy ▸ Calendars"
        case .notDetermined: "Not requested yet"
        }
        d.set(access, forKey: "cc.settings.appleAccess")
        let cals = engine.appleSyncEnabled
            ? engine.appleCalendars().map(\.title).joined(separator: ", ")
            : "—"
        d.set(cals.isEmpty ? "—" : cals, forKey: "cc.settings.appleCalendarList")
    }
}
