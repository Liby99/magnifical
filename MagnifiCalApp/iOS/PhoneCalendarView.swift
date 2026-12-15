// The touch calendar shares the Mac scene and edits the same local calendar model.
//
// Layer stack (bottom → top):
//   PhoneDriverLayer  — invisible per-level ScrollView drivers (touch physics → engine state)
//   render layers     — Canvas passes + glass overlays, allowsHitTesting(false), exactly the
//                       Mac's CalendarView.calendarScene reduced to its read-only layers
//   chrome            — responsive breadcrumb, actions and dashboard
// Pinch (semantic zoom) and taps ride as simultaneous gestures over the drivers. A single
// tap selects an event (empty space clears); a double tap opens the event's bottom sheet —
// or, on empty YEAR-view space, drills into the tapped month. Otherwise the two-finger
// pinch is the way between zoom levels (year ⇄ month ⇄ week, like the Mac's trackpad
// pinch — the breadcrumb also zooms back out).

import CalendarEngine
import CalendarGeometry
import CalendarRender
import SwiftUI

/// Read every rectangle in the same safe-area coordinate space. The system
/// reports margins as part of the region frame, including during folding.
struct MobileCalendarWindow {
    let size: CGSize
    let insets: TouchLayout
    var hasDivision = false
    var systemSide: TouchWorkspace.Side?
    var division: CGRect?
    var cutouts: [CGRect] = []

    init(_ proxy: GeometryProxy) {
        size = proxy.size
        insets = TouchLayout(safeTop: proxy.safeAreaInsets.top, safeBottom: proxy.safeAreaInsets.bottom)
        #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                let regions = proxy.reservedRegions(kind: .division, options: .includeInactive)
                hasDivision = !regions.isEmpty
                division = regions.first(where: \.isActive)?.frame
                cutouts = proxy.reservedRegions(kind: .occlusion).map(\.frame)
                // On the cover, iOS can place the entire status area next to
                // the safe rectangle. Its camera no longer intersects the
                // canvas. Keep the actions just inside that system edge.
                let safe = proxy.safeAreaInsets
                if safe.top == 0, min(safe.leading, safe.trailing) == 0,
                   max(safe.leading, safe.trailing) >= 44 {
                    systemSide = safe.leading > safe.trailing ? .leading : .trailing
                }
            }
        #endif
    }
}

private extension View {
    /// Leading coordinates match GeometryProxy's mirrored layout behavior.
    func calendarFrame(_ rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height)
            .padding(.leading, rect.minX)
            .padding(.top, rect.minY)
    }
}

struct PhoneCalendarView: View {
    let engine: CalendarEngine
    let bench: PhoneBenchRunner
    let window: MobileCalendarWindow
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicType
    @ScaledMetric(relativeTo: .body) private var toolbarSymbolSize: CGFloat = 17
    @State private var canvasViewport: Viewport?
    // Keep each editor attached to the presenting sheet or window throughout a resize.
    // Removing the drawer view that owned its presentation would discard the live draft.
    @State private var dockedNote: MobileScopeNote?
    @State private var sheetNote: MobileScopeNote?
    @Environment(\.colorScheme) private var scheme
    @AppStorage("cc.fpsHUD") private var hudPref = false // same key as the Mac's Developer toggle
    @State private var sheetItem: SheetItem?
    @State private var inspectorItem: SheetItem?
    @State private var savedTarget: (calendar: String, id: String)?
    @State private var draft: CalendarEntryDraft?
    @State private var showSearch = false
    @State private var showCalendars = false
    @State private var searchTarget: String?
    @State private var showDash = false
    @State private var dashTab: DashTab = .todo // survives open/close (like the Mac's tab memory)
    /// A drawer row asked for navigation: run it AFTER the sheet dismisses (navigating behind
    /// a still-open sheet would be invisible; the reveal's fly-to needs the canvas front).
    private enum PendingNav {
        case reveal(String) // fly to an item + select it
        case note(String) // jump to a note's home scope (daily ISO / "week:…" / "month:…")
    }

    @State private var pendingNav: PendingNav?
    /// While the event sheet is up, the calendar canvas lifts by this much so the selected
    /// event sits highlighted in the sheet-free TOP part of the screen (the medium detent
    /// covers the bottom half). Animated in on open, back to 0 on dismiss.
    @State private var canvasLift: CGFloat = 0

    private struct SheetItem: Identifiable {
        let id: String
    }

    private var workspace: TouchWorkspace {
        TouchWorkspace(size: window.size, compactHeight: verticalSizeClass == .compact,
                       hasDivision: window.hasDivision, activeDivision: window.division,
                       occlusions: window.cutouts, showPanel: (showDash && sheetNote == nil) || inspectorItem != nil,
                       keepingInspector: inspectorItem != nil, systemSide: window.systemSide)
    }

    private var touch: TouchLayout {
        workspace.canvasInsets(window: window.insets)
    }

    private var effectiveLift: CGFloat {
        workspace.hasPermanentPanel ? 0 : canvasLift
    }

    var body: some View {
        let theme = Theme(dark: scheme == .dark)
        let layout = workspace
        ZStack(alignment: .topLeading) {
            // A stable parent keeps the scroll position, presented sheets and
            // nested note editors alive while the two surfaces move.
            VStack(spacing: 0) {
                if layout.topBreadcrumb {
                    breadcrumb(expanded: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                calendarPane(theme: theme)
            }
            .frame(width: layout.calendar.width, height: layout.calendar.height)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("calendar.viewport")
            .padding(.leading, layout.calendar.minX)
            .padding(.top, layout.calendar.minY)

            if let item = inspectorItem {
                // Keep the very same inspector when folding to a compact display.
                // A different presentation host here would tear down an active edit.
                let rect = layout.accessory ?? compactInspector(in: layout.calendar)
                PhoneEventSheet(engine: engine, boxId: item.id, theme: theme, onSaved: rememberSaved,
                                closeInline: closeInspector)
                    .id(item.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: layout.accessory == nil ? 22 : 0))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("calendar.inspector")
                    .calendarFrame(rect)
            } else if let panel = layout.accessory, sheetNote == nil {
                dashboard(theme: theme, docked: true)
                    .frame(width: panel.width, height: panel.height)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("dashboard.dock")
                    .background(.regularMaterial)
                    .overlay(alignment: layout.arrangement == .tabletop ? .top : .leading) {
                        if layout.arrangement == .tabletop {
                            Divider().frame(height: 1)
                        } else {
                            Divider().frame(width: 1)
                        }
                    }
                    .padding(.leading, panel.minX)
                    .padding(.top, panel.minY)
            }
            if let rail = layout.actions {
                actionBar(vertical: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 8)
                    .calendarFrame(rail)
            }
        }
        .frame(width: layout.bounds.width, height: layout.bounds.height, alignment: .topLeading)
        .background(theme.bg.ignoresSafeArea())
        .sheet(item: $sheetItem, onDismiss: finishDetails) { item in
            PhoneEventSheet(engine: engine, boxId: item.id, theme: theme, onSaved: rememberSaved)
        }
        .sheet(isPresented: dashboardSheet, onDismiss: {
            guard let nav = pendingNav else { return }
            pendingNav = nil
            navigateDashboard(nav)
        }) {
            dashboard(theme: theme, docked: false)
                .sheet(item: $sheetNote) { MobileNoteEditor(engine: engine, note: $0) }
                // At accessibility sizes the full-height sheet leaves room for the
                // active panel below the wrapped dashboard heading and tabs.
                .safeAreaInset(edge: .top, spacing: 0) {
                    if dynamicType.isAccessibilitySize {
                        HStack {
                            Spacer()
                            Button { showDash = false } label: { icon("xmark") }
                                .buttonStyle(.plain)
                                .glassEffect(.regular, in: .circle)
                                .accessibilityIdentifier("dashboard.close")
                                .accessibilityLabel("Close dashboard")
                                .keyboardShortcut(.cancelAction)
                        }
                        .padding(.top, 12)
                        .padding(.horizontal, 18)
                    }
                }
                .presentationDetents(dynamicType.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $dockedNote) { MobileNoteEditor(engine: engine, note: $0) }
        .sheet(item: $draft) { entry in
            MobileEntryEditor(engine: engine, entry: entry) { id in
                engine.revealAndSelect(id: id)
            }
        }
        .sheet(isPresented: $showCalendars) { MobileCalendars(engine: engine) }
        .sheet(isPresented: $showSearch, onDismiss: {
            if let searchTarget {
                engine.revealAndSelect(id: searchTarget)
                presentEvent(searchTarget)
                self.searchTarget = nil
            }
        }) {
            MobileSearch(engine: engine, theme: theme, open: { searchTarget = $0 })
        }
        .environment(\.calendarHasDivision, window.hasDivision)
        .environment(\.calendarTabletopHeight, layout.arrangement == .tabletop ? layout.accessory?.height : nil)
    }

    private func compactInspector(in rect: CGRect) -> CGRect {
        let h = min(rect.height, max(172, rect.height * 0.55))
        return CGRect(x: rect.minX, y: rect.maxY - h, width: rect.width, height: h)
    }

    private func presentEvent(_ id: String) {
        let item = SheetItem(id: id)
        if sheetItem == nil, workspace.canInspectInline || inspectorItem != nil {
            inspectorItem = item
        } else {
            sheetItem = item
        }
    }

    private func rememberSaved(_ id: String) {
        savedTarget = (engine.activeCalendarId, id)
    }

    private func closeInspector() {
        inspectorItem = nil
        finishDetails()
    }

    private func finishDetails() {
        // A saved occurrence may have moved to a different day or year.
        if let savedTarget, savedTarget.calendar == engine.activeCalendarId,
           engine.itemExists(sourceId(of: savedTarget.id)) {
            engine.revealAndSelect(id: savedTarget.id)
        } else {
            engine.select(nil)
        }
        savedTarget = nil
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            canvasLift = 0
        }
    }

    // A note opened from the compact dashboard keeps its presenting sheet until editing
    // finishes. Conversely, when a docked window narrows behind an active editor, wait for
    // the editor to close before presenting a dashboard sheet in the same window.
    private var canPresentDashboardSheet: Bool {
        !workspace.canDockDashboard && inspectorItem == nil && dockedNote == nil && draft == nil && sheetItem == nil &&
            !showCalendars && !showSearch
    }

    private var dashboardSheet: Binding<Bool> {
        Binding(get: { sheetNote != nil || (showDash && canPresentDashboardSheet) },
                set: {
                    if sheetNote == nil, canPresentDashboardSheet {
                        showDash = $0
                    }
                })
    }

    private func dashboard(theme: Theme, docked: Bool) -> some View {
        func activate(_ nav: PendingNav) {
            if docked {
                navigateDashboard(nav)
            } else {
                pendingNav = nav
                showDash = false
            }
        }
        return PhoneDashboardDrawer(engine: engine, theme: theme, tab: $dashTab,
                                    onReveal: { activate(.reveal($0)) },
                                    onJumpNote: { activate(.note($0)) })
            .environment(\.dashboardNoteEditor, docked ? $dockedNote : $sheetNote)
    }

    private func navigateDashboard(_ nav: PendingNav) {
        switch nav {
        case let .reveal(id): engine.revealAndSelect(id: id)
        case let .note(key): jumpToNoteHome(key)
        }
    }

    private func calendarPane(theme: Theme) -> some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geo in
                let target = Viewport(w: geo.size.width - Layout.padLeft - Layout.padRight,
                                      h: geo.size.height, touch: touch)
                Group {
                    if let vp = canvasViewport {
                        surface(vp: vp, theme: theme)
                    } else {
                        Color.clear
                    }
                }
                .onChange(of: target, initial: true) { _, vp in
                    guard vp.w > Layout.labelW, vp.h > 1, vp != canvasViewport else { return }
                    // Restore scroll anchors before mounting the new drivers. Keep the same
                    // calendar and editor throughout rotation or a Stage Manager resize.
                    let initial = canvasViewport == nil
                    engine.setTouchViewport(vp)
                    canvasViewport = vp
                    guard initial else { return }
                    // Land on today: month row vertically centered, today's day column
                    // horizontally centered in its quarter (goToCurrent seeds yearQX).
                    engine.goToCurrent("year")
                    // Prewarm the first zoom-in's caches while the year view idles: the
                    // per-event anchor-label timezone pass + the focus/neighbor months'
                    // packing otherwise land inside the FIRST zoom's opening frames.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        EventsOverlay.prewarmTimedCaches(
                            events: engine.viewEvents(), year: engine.year,
                            months: [max(0, engine.focus - 1), engine.focus, min(11, engine.focus + 1)],
                            editGen: engine.displayGen, mainTz: engine.mainTz
                        )
                    }
                    // CC_DEMO=bench-* (MagnifiCalPhoneBench scheme): run the scripted scene now
                    // that the viewport is set and the initial navigation has landed.
                    bench.startIfDemo(engine: engine, size: geo.size)
                    // First drawer open shouldn't pay the todo parse — warm the feeds at idle.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        engine.prewarmFeeds(today: NativeDashPanel.todayIso())
                    }
                }
            }
            .clipped()
            .overlay(alignment: .top) {
                // Let the grid run under the status bar, keeping the time and indicators legible.
                if touch.safeTop > 0 {
                    LinearGradient(colors: [theme.bg, theme.bg.opacity(0.94), theme.bg.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: touch.safeTop + 16)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea(.container, edges: workspace.topBreadcrumb ? [] : [.top, .bottom])
            // The toolbar capsules stay INSIDE the safe area (above the home indicator).
            if workspace.actions == nil { bottomBar }
        }
        // A finger can land on the toolbar's 44 pt targets while the other is
        // on the grid. Observe both contacts here, keeping taps on their own views.
        .simultaneousGesture(pinch)
        // Fires on fingers-up AND system cancellation (the @GestureState reset covers
        // both) — close the engine's pinch so z always gets its settle-to-level tween.
        .onChange(of: pinchActive) { _, active in
            if !active, pinchPrev != nil {
                pinchPrev = nil
                engine.onMagnify(delta: 0, at: .zero, began: false, ended: true)
            }
        }
        // Live frame-rate readout (CC_FPS_HUD=1 or Settings ▸ MagnifiCal ▸ Frame Rate HUD). Top-leading —
        // the bottom belongs to the glass toolbar. Thresholds scale with the display's budget.
        .overlay(alignment: .topLeading) {
            if PhoneBenchRunner.hudEnabled || hudPref {
                FPSHUDView(stats: { bench.hudStats() }, budgetMs: bench.budgetMs)
                    .padding(.top, 40) // clear the Dynamic Island
            }
        }
    }

    private func surface(vp: Viewport, theme: Theme) -> some View {
        // Reading `awake` here re-evaluates the body the instant the engine wakes (any
        // navigation/animation), and drops to a single static frame when idle — same
        // idle-CPU pattern as the Mac's calendarSurface.
        let awake = engine.renderClock.awake
        return ZStack(alignment: .topLeading) {
            PhoneDriverLayer(engine: engine, vp: vp, frozen: pinchActive)
                .id(vp) // only the native scroll drivers capture page sizes at mount
            TimelineView(.animation(paused: !awake)) { tl in
                // One evaluation = one rendered frame — the bench/HUD frame feed
                // (cheap no-op unless a scene records or the HUD is on).
                let _ = bench.benchTick(tl.date)
                calendarScene(engine.sceneInput(at: tl.date, viewport: vp), vp: vp, theme: theme)
            }
            .allowsHitTesting(false) // presentational; touch goes to the drivers below
        }
        // Sheet-reveal lift: the canvas (drivers included, so touch stays aligned)
        // slides up to put the selected event in the sheet-free top region.
        .offset(y: -effectiveLift)
        .simultaneousGesture(taps)
    }

    /// Navigate to a note's home scope — the phone's jumpToNoteKey: "week:<sunday>" →
    /// that week, "month:<YYYY-MM>" → that month, bare ISO → that day. The drawer reopens
    /// naturally from the toolbar; auto-reopen-on-NOTE-tab is a polish candidate.
    private func jumpToNoteHome(_ key: String) {
        func parts(_ s: Substring) -> [Int] {
            s.split(separator: "-").compactMap { Int($0) }
        }
        if key.hasPrefix("week:") {
            let p = parts(key.dropFirst(5))
            if p.count == 3 {
                engine.jumpToWeek(p[0], p[1] - 1, p[2])
            }
        } else if key.hasPrefix("month:") {
            let p = parts(key.dropFirst(6))
            if p.count == 2 {
                engine.jumpToMonth(p[0], p[1] - 1)
            }
        } else {
            let p = parts(key[...])
            if p.count == 3 {
                engine.jumpToDay(p[0], p[1] - 1, p[2])
            }
        }
    }

    // ── Gestures ─────────────────────────────────────────────────────────────────────

    /// Taps, double-first (the exclusive pairing makes SwiftUI hold a single tap just long
    /// enough to rule out a second one):
    ///   • DOUBLE tap an event → select it AND open its bottom sheet (the Mac's double-click-
    ///     opens-drawer, translated).
    ///   • DOUBLE tap empty space → drill one level in: year → the tapped month, month → the
    ///     week window centered on the tapped day, week → the tapped day's daily view.
    ///   • SINGLE tap an event → just select it (highlight, no sheet).
    ///   • SINGLE tap empty space → clear the selection.
    private var taps: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { v in
                let p = geomPoint(v.location)
                if let id = engine.itemId(at: p) {
                    engine.select(id)
                    presentEvent(id)
                    // Lift the canvas so the event sits centered in the sheet-free top part
                    // (the medium detent covers the bottom half; aim its middle at ~22%).
                    if sheetItem != nil, let r = engine.selectedBoxRect() {
                        let h = engine.viewport.h
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                            canvasLift = min(max(r.midY - h * 0.22, 0), h * 0.6)
                        }
                    }
                } else if !engine.isDayLevel {
                    engine.navigate(at: p)
                } else if case let .timeline(y, m, d, hour) = engine.emptySpot(at: p) {
                    draft = engine.newEntry(on: YMD(y, m, d), hour: min(23.75, max(0, hour)))
                }
            }
            .exclusively(before: SpatialTapGesture()
                .onEnded { v in
                    let id = engine.itemId(at: geomPoint(v.location))
                    if inspectorItem != nil || workspace.hasPermanentPanel {
                        inspectorItem = id.map { SheetItem(id: $0) }
                    }
                    engine.select(id)
                })
    }

    /// Two-finger pinch = semantic zoom (year ⇄ month ⇄ week ⇄ day), the Mac trackpad pinch's
    /// touch twin: per-event magnification deltas feed the engine's REAL pinch path
    /// (`onMagnify`) — captureFocus anchors the target and seeds the zoom-out carries — and
    /// fingers-up snaps to the nearest level.
    /// `pinchPrev` turns SwiftUI's cumulative magnification into the per-event deltas the
    /// engine accumulates; the @GestureState reset (fires on END and CANCEL alike) closes the
    /// engine gesture, so a cancelled pinch can't strand z mid-zoom without its settle tween.
    @GestureState private var pinchActive = false
    @State private var pinchPrev: CGFloat?

    /// Finger-spread RATIO that crosses one zoom level: growing the spread 3× zooms exactly one
    /// level in; shrinking to a third zooms one out. Fed through `engine.pinchDelta`, which takes
    /// the LOG of the ratio — symmetric for in/out, unlike the raw linear deltas (doubling adds
    /// +1.0 but halving only −0.5, which made zoom-in feel twitchier than zoom-out could ever
    /// be). Fingers-up snaps past half a level, so the commit point is √3 ≈ 1.7× of travel.
    /// Lower = a level needs less travel; this is THE touch-sensitivity knob.
    private static let pinchLevelSpread: CGFloat = 3.0

    private var pinch: some Gesture {
        MagnifyGesture()
            .updating($pinchActive) { _, s, _ in s = true }
            .onChanged { v in
                // The pane starts below the status bar. The grid extends under it.
                let p = geomPoint(CGPoint(x: v.startLocation.x, y: v.startLocation.y + touch.safeTop))
                if pinchPrev == nil {
                    engine.onMagnify(delta: 0, at: p, began: true, ended: false)
                    pinchPrev = 1
                }
                engine.onMagnify(delta: engine.pinchDelta(ratio: v.magnification / (pinchPrev ?? 1),
                                                          spreadPerLevel: Self.pinchLevelSpread),
                                 at: p, began: false, ended: false)
                pinchPrev = v.magnification
            }
    }

    /// View-space → geometry-space (the render layers draw offset by padLeft; the sheet-reveal
    /// lift shifts the canvas up, so gesture y compensates by +canvasLift).
    private func geomPoint(_ loc: CGPoint) -> CGPoint {
        CGPoint(x: loc.x - Layout.padLeft, y: loc.y + effectiveLift)
    }

    // ── Chrome ───────────────────────────────────────────────────────────────────────

    /// Keep the familiar breadcrumb whenever it fits. A single back step
    /// replaces it on narrow screens, preserving the full touch targets.
    private func breadcrumb(expanded: Bool) -> some View {
        let _ = engine.chrome.contentRevision
        let previous = engine.chrome.level == 3 ? "Week" : engine.chrome.level == 2 ? "Month" : "Year"
        return ViewThatFits(in: .horizontal) {
            if expanded {
                Breadcrumb(engine: engine, labels: .full).fixedSize()
                Breadcrumb(engine: engine, labels: .numericDay).fixedSize()
            }
            Breadcrumb(engine: engine).fixedSize()
            Button {
                switch engine.chrome.level {
                case 3: engine.zoomToWeek()
                case 2: engine.zoomToMonth()
                default: engine.zoomToYear()
                }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label(previous, systemImage: "chevron.backward")
                        .font((dynamicType.isAccessibilitySize ? Font.footnote : .subheadline).weight(.medium))
                        .padding(.horizontal, 14).fixedSize()
                    icon("chevron.backward")
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("calendar.back")
            .accessibilityLabel("Back to \(previous)")
            .accessibilityShowsLargeContentViewer { Label(previous, systemImage: "chevron.backward") }
        }
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
        .buttonStyle(.plain)
    }

    private func toggleDashboard() {
        if inspectorItem != nil {
            closeInspector()
            showDash = !workspace.hasPermanentPanel
        } else if workspace.hasPermanentPanel {
            dashTab = dashTab == .todo ? .note : .todo
        } else {
            showDash.toggle()
        }
    }

    private func actionBar(vertical: Bool) -> some View {
        let stack = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return stack {
            Button { engine.goToToday() } label: { icon("calendar") }
                .accessibilityLabel("Today")
                .accessibilityShowsLargeContentViewer { Label("Today", systemImage: "calendar") }
                .accessibilityIdentifier("today")
                .keyboardShortcut("t", modifiers: .command)
            Button(action: toggleDashboard) { icon("checklist") }
                .accessibilityLabel("Dashboard")
                .accessibilityShowsLargeContentViewer { Label("Dashboard", systemImage: "checklist") }
                .accessibilityIdentifier("dashboard")
                .keyboardShortcut("j", modifiers: .command)
            Menu {
                Button("Find or go to date", systemImage: "magnifyingglass") { showSearch = true }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Calendars and sync", systemImage: "calendar.badge.clock") { showCalendars = true }
                Menu("Go to current", systemImage: "clock") {
                    ForEach(["Day", "Week", "Month", "Year"], id: \.self) { level in
                        Button(level) { engine.goToCurrent(level) }
                    }
                }
                Section {
                    Button("Undo", systemImage: "arrow.uturn.backward") {
                        engine.undo()
                        engine.flushPendingEdits()
                    }
                    .disabled(!engine.canUndo)
                    .keyboardShortcut("z", modifiers: .command)
                    Button("Redo", systemImage: "arrow.uturn.forward") {
                        engine.redo()
                        engine.flushPendingEdits()
                    }
                    .disabled(!engine.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                }
            } label: { icon("ellipsis") }
                .accessibilityLabel("More actions")
                .accessibilityShowsLargeContentViewer { Label("More actions", systemImage: "ellipsis") }
                .accessibilityIdentifier("calendar-more")
            Button { draft = engine.newEntry() } label: {
                icon("plus").foregroundStyle(Theme.accent)
            }
            .accessibilityLabel("New event")
            .accessibilityShowsLargeContentViewer { Label("New event", systemImage: "plus") }
            .accessibilityIdentifier("new-event")
            .keyboardShortcut("n", modifiers: .command)
        }
        .fixedSize()
        .glassEffect(.regular, in: .capsule)
        .buttonStyle(.plain)
    }

    private var bottomBar: some View {
        HStack(spacing: 6) {
            if !workspace.topBreadcrumb {
                breadcrumb(expanded: false)
            }
            Spacer(minLength: 0)
            actionBar(vertical: false)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }

    private func icon(_ name: String) -> some View {
        // Leave breathing room inside the same 44 pt touch target.
        Image(systemName: name).font(.system(size: min(26, toolbarSymbolSize), weight: .medium))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    // ── Scene ────────────────────────────────────────────────────────────────────────

    /// The Mac's calendarScene, reduced to the read-only layers (no marquee, no keyboard cursor
    /// rings, no drawer lift/blur, no dashboard driver).
    private func calendarScene(_ input: SceneInput, vp: Viewport, theme: Theme) -> some View {
        ZStack {
            // 1. scene below events — grid, washes, today, day labels
            Canvas { ctx, _ in
                var c = ctx
                c.translateBy(x: Layout.padLeft, y: 0)
                // CC_PROF=1: same keys as the Mac (CalendarView) so layers_ms and the
                // Instruments Points-of-Interest lanes read identically across platforms.
                RenderProf.measure("drawBelow", "1_drawBelow") {
                    SceneRenderer.drawBelow(input: input, in: &c, theme: theme)
                }
            }
            // 2. events (bands + timed) — perfMode on the phone: flat tinted fills instead of
            // Liquid Glass (a year of glass stickers is too costly on mobile GPU budgets).
            EventsOverlay(input: input, events: engine.viewEvents(), bands: engine.viewBands(),
                          bandBadges: engine.viewBandBadges(), eventBadges: engine.viewEventBadges(),
                          selected: engine.selectedId, hovered: nil,
                          drawerOpen: sheetItem != nil || inspectorItem != nil, editingId: nil,
                          perfMode: true,
                          editGen: engine.displayGen,
                          theme: theme)
                .offset(x: Layout.padLeft)
            // 3. deadlines: moment line + dots in the Canvas, labels as glass pills above it
            Canvas { ctx, _ in
                var c = ctx
                c.translateBy(x: Layout.padLeft, y: 0)
                RenderProf.measure("drawMid", "3_drawMid") {
                    SceneRenderer.drawMid(input: input, deadlines: engine.viewDeadlines(),
                                          selected: engine.selectedId, in: &c, theme: theme)
                }
            }
            DeadlinesOverlay(input: input, deadlines: engine.viewDeadlines(),
                             sides: engine.deadlineSides(),
                             selected: engine.selectedId, hovered: nil,
                             drawerOpen: false, theme: theme)
                .offset(x: Layout.padLeft)
            // 4. chrome on top of the glass: gutter labels/borders, track names, now-line
            Canvas { ctx, _ in
                var c = ctx
                c.translateBy(x: Layout.padLeft, y: 0)
                RenderProf.measure("drawAbove", "5_drawAbove") {
                    SceneRenderer.drawAbove(input: input, tracks: engine.items.trackNames, in: &c, theme: theme)
                }
            }
        }
        .opacity(input.flipFade) // whole-calendar fade during a year flip
    }
}
