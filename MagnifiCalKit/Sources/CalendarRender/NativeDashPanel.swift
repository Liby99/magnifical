// The NATIVE dashboard TODO panel — SwiftUI rendering of the TodoFeed sections at every scope
// (day/week/month): deadlines-in-range, open todos with subtrees, the top-10 completed cap
// with a PROJ-style chevron. THE dashboard since phase 4a retired the webview to legacy/.
//
// The panel is mounted inside the calendar's per-frame TimelineView and positioned by the SAME
// dashScopePanels geometry the Canvas header draws with, so it rides the pin slide and the zoom
// carousels natively — no ticks, no IPC, and the content list is a LazyVStack (on-demand rows by
// construction). Data comes straight from engine.todoFeed (parsed once per edit, cached per gen).

import CalendarEngine
import CalendarGeometry
import SwiftUI

#if os(macOS)
    /// The pointing-hand cursor on hover, set DIRECTLY via NSCursor — SwiftUI's pointerStyle was
    /// silently ineffective under the app's window-spanning input-catcher tracking areas. Works
    /// because the catcher yields the cursor over the native panel (CalendarInputLayer.mouseMoved).
    private struct HandCursor: ViewModifier {
        func body(content: Content) -> some View {
            content.onHover { inside in
                if inside {
                    NSCursor.pointingHand.set()
                } else {
                    NSCursor.arrow.set()
                }
            }
        }
    }

    public extension View {
        func handCursor() -> some View {
            modifier(HandCursor())
        }
    }
#else
    public extension View {
        /// Pointer affordance — a no-op on touch platforms (there is no cursor to shape).
        func handCursor() -> some View {
            self
        }
    }
#endif

/// Per-OS menu chrome: .borderlessButton is the macOS look; iOS has no such style (the default
/// Menu presentation is already borderless there).
private extension View {
    @ViewBuilder func dashMenuStyle() -> some View {
        #if os(macOS)
            menuStyle(.borderlessButton)
        #else
            self
        #endif
    }
}

public enum NativeDash {
    // The native dashboard is THE dashboard: the WKWebView fallback (and its
    // cc.nativeDashOff / CC_NATIVE_DASH_OFF kill switches) was retired to legacy/ in
    // phase 4a, 2026-08-02.

    /// Trackpad-pinch tap suppression: the panel overlay's MagnifyGesture is SIMULTANEOUS with
    /// the row buttons' click recognizers, and lifting off a pinch (notably with tap-to-click)
    /// can land as a click on whatever row the cursor hovers — zooming then "clicked" a todo
    /// and flew to its definition. The pinch handlers stamp this clock; row activations
    /// (open/jump/toggle) are ignored while a pinch is in flight or just ended.
    @MainActor public static var lastPinch: Date = .distantPast
    @MainActor public static var tapsSuppressed: Bool {
        Date().timeIntervalSince(lastPinch) < 0.35
    }

    /// Recently-shown panels PARKED MOUNTED (most-recent last, capped): a panel leaving the
    /// carousel keeps its view alive at opacity 0 instead of unmounting, so swiping back to it
    /// carousels REAL content with no rebuild — the mount cost (row view creation + text
    /// layout, the real-store flamegraph's remaining block) is paid once per key, not per
    /// visit. Content is NEVER gated: every mounted panel renders fully (no blank slots).
    @MainActor public static var parkedPanels: [DashBodyPanel] = []
    @MainActor public static var lastLiveIds: Set<String> = [] // change-gate for the per-frame bookkeeping
    /// Panels pre-built while the dashboard is RETRACTED (or at year) — these warm ALL tabs
    /// (the first-⌘J case). Mid-tour neighbor pre-builds stay single-tab: their mounts land
    /// inside fast swipe sequences, where a triple build regressed the tours.
    @MainActor public static var warmIds: Set<String> = []
    /// Settled-panel dwell tracking: the CURRENT panel warms its unvisited tabs only after a
    /// SUSTAINED rest (0.5s) — warming on any momentary settle re-created the swipe-tour
    /// regression (mounts landing inside the next gesture).
    @MainActor public static var settledSince: (id: String, at: Date)?

    /// Hosts that need a read-only dashboard can disable checkbox toggles,
    /// row-menu writes and quick-add without disabling navigation.
    @MainActor public static var readOnly = false

    /// CC_DASH_DIAG=1: keep the >50ms main-thread tripwires (diagTime) armed.
    public static let diag = ProcessInfo.processInfo.environment["CC_DASH_DIAG"] != nil

    /// Time a suspect on the main thread; prints only when it exceeds 50ms (diag builds).
    public static func diagTime<T>(_ label: String, _ work: () -> T) -> T {
        guard diag else { return work() }
        let t0 = Date()
        let out = work()
        let ms = -t0.timeIntervalSinceNow * 1000
        if ms > 50 {
            print(String(format: "[dash-diag] %@ took %.0fms", label, ms))
        }
        return out
    }

    @MainActor public static func parkPanels(_ live: [DashBodyPanel]) {
        for p in live {
            parkedPanels.removeAll { $0.panelId == p.panelId }
            parkedPanels.append(p)
        }
        if parkedPanels.count > 4 {
            parkedPanels.removeFirst(parkedPanels.count - 4)
        }
    }

    /// The settled panel's ADJACENT keys (month ±1, week ±7d, day ±1d) — pre-mounted parked
    /// (op 0) while at rest, ONE per frame eval, so the first swipe toward a neighbor finds
    /// its panel already built instead of paying the mount on a gesture frame.
    public static func neighborPanels(of p: DashBodyPanel) -> [DashBodyPanel] {
        func with(_ key: String) -> DashBodyPanel {
            DashBodyPanel(scope: p.scope, key: key, x: p.x, w: p.w, dx: 0, dy: p.dy, op: 0)
        }
        switch p.scope {
        case "month":
            let c = p.key.split(separator: "-").compactMap { Int($0) }
            guard c.count == 2 else { return [] }
            func mk(_ y: Int, _ m: Int) -> String {
                let (yy, mm) = m < 1 ? (y - 1, 12) : m > 12 ? (y + 1, 1) : (y, m)
                return String(format: "%04d-%02d", yy, mm)
            }
            return [with(mk(c[0], c[1] + 1)), with(mk(c[0], c[1] - 1))]
        case "week":
            return [with(TodoIndex.addDuration(p.key, 7, "d")),
                    with(TodoIndex.addDuration(p.key, -7, "d"))]
        case "day":
            return [with(TodoIndex.addDuration(p.key, 1, "d")),
                    with(TodoIndex.addDuration(p.key, -1, "d"))]
        default:
            return []
        }
    }

    /// Keep nav-row registry entries only for panels still in the view tree (parked + live).
    @MainActor public static func trimNavRows(_ nav: NativeDashNavModel, liveIds: Set<String>) {
        let keep = liveIds.union(parkedPanels.map(\.panelId))
        nav.rowsByPanel = nav.rowsByPanel.filter { keep.contains($0.key) }
    }
}

public struct NativeDashPanel: View {
    let engine: CalendarEngine
    let scope: String // "week" | "month"
    let key: String // week: the Sunday's ISO; month: "YYYY-MM"
    let theme: Theme
    var settings: DashTodoSettings? // layering prefs (⚙) — nil falls back to scope defaults
    var nav: NativeDashNavModel? // keyboard row cursor (⌘B focus / arrows / Space / Enter)
    var onOpen: (String, Int?, String?) -> Void // event row → drawer (id, note line, occurrence key)
    var onJump: (String, Int?) -> Void = { _, _ in } // note todo row → fly to its note (storage key)
    /// Row-menu / Delete-key: publish (item text, source label, confirm action) up to the
    /// window-level dialog host — the confirm's blur must cover the WHOLE window, not just
    /// this panel. The source label ("event “X”" / "the daily note on …") is nil for batches.
    var onDeleteRequest: (String, String?, @escaping () -> Void) -> Void = { _, _, _ in }
    /// Row right-click → publish the callout request UP to the window root, which presents the
    /// popover from stable content. Never present it from this panel: the carousel's per-frame
    /// .position/.offset re-anchored the NSPopover every tick (AttributeGraph cycle — slow menu,
    /// and a live-lock when Delete's full-window blur hit the dismissing popover's ancestors).
    var onRowMenu: (TodoRowMenuRequest) -> Void = { _ in }

    /// Deadline-row reveal override (the iPhone drawer dismisses itself before flying the
    /// canvas; nil — the Mac — keeps the direct engine.revealAndSelect).
    var onReveal: ((String) -> Void)?

    /// Explicit init mirroring the old memberwise defaults (public — the module boundary
    /// dropped the free memberwise init when the panel moved to CalendarRender).
    public init(engine: CalendarEngine, scope: String, key: String, theme: Theme,
                settings: DashTodoSettings? = nil, nav: NativeDashNavModel? = nil,
                onOpen: @escaping (String, Int?, String?) -> Void,
                onJump: @escaping (String, Int?) -> Void = { _, _ in },
                onDeleteRequest: @escaping (String, String?, @escaping () -> Void) -> Void = { _, _, _ in },
                onRowMenu: @escaping (TodoRowMenuRequest) -> Void = { _ in },
                onReveal: ((String) -> Void)? = nil) {
        self.engine = engine
        self.scope = scope
        self.key = key
        self.theme = theme
        self.settings = settings
        self.nav = nav
        self.onOpen = onOpen
        self.onJump = onJump
        self.onDeleteRequest = onDeleteRequest
        self.onRowMenu = onRowMenu
        self.onReveal = onReveal
    }

    @State private var doneOpen: Set<String> = [] // per-view completed expansion (session-scoped)
    private static let doneShow = 10

    @State private var rowFrames = TodoRowFrameStore() // rows report their frames here
    @State private var editingRow: String? // anchor of the row swapped for the inline editor
    @State private var editingPreselect: String? // editor opens with this PREFIX selected (⇧Enter placeholder)
    @State private var creating: (row: String, origin: String)? // in-flight ⇧/⌘Enter creation (Esc removes row)

    /// The panel root's named coordinate space — row frames and the right-click layer's local
    /// points share it, so scrolled positions stay correct by construction.
    static let rowSpaceName = "dashTodoPanel"

    /// STAY-IN-PLACE (the web's selfEditAt rule): the visible list STRUCTURE (sections, order)
    /// freezes at each full render; a checkbox toggle updates the row's visuals in place via the
    /// live lookup but does NOT re-sort — the row migrates to/from Completed only on a real
    /// re-render (panel re-key, prefs change, or an EXTERNAL data change). `stamp` marks the data
    /// generation the frozen structure has adopted; toggle() adopts its own write's stamp so only
    /// changes we didn't make trigger a refreeze.
    private struct Frozen {
        var basis: String // key|prefs signature
        var stamp: String // engine.todoDataStamp the structure was built from / has adopted
        var sections: [TodoSection]
        var kids: [String: [ParsedTodo]]
    }

    @State private var frozen: Frozen?
    @State private var deadlineRange = NativeDashPanel.dayDeadlineRange // day deadline window

    public var body: some View {
        // OBSERVABLE dependency on note content (NoteEditGen): external note writes at REST
        // (quick-add, row-menu edits, another panel's toggle) repaint through Observation —
        // wake()'s ticks can be ZERO on an idle ProMotion display (see NativeProjPanel).
        let _ = engine.noteEdits.gen
        let today = Self.todayIso()
        let (start, end) = range
        let word = scope == "week" ? "this week" : "this month"
        let prefs = effectivePrefs
        let todos = engine.todoFeed(today: today)
        let (sections, kids) = frozenStructure(todos: todos, start: start, end: end,
                                               word: word, prefs: prefs)
        let live = Dictionary(todos.map { (Self.anchor($0), $0) }, uniquingKeysWith: { a, _ in a })

        // Register the VISIBLE rows (display order, fold-aware) for the keyboard cursor — off
        // the render pass, and only from the settled panel.
        let displayRows: [ParsedTodo] = sections.flatMap { sec -> [ParsedTodo] in
            let capped = sec.done && sec.items.count > Self.doneShow
                && !doneOpen.contains(sec.key)
            let roots = capped ? Array(sec.items.prefix(Self.doneShow)) : sec.items
            return flatten(visibleTree(roots: roots, kids: kids))
                .map { live[Self.anchor($0.todo)] ?? $0.todo }
        }
        let _ = {
            if let nav {
                let pid = scope + "|" + key
                DispatchQueue.main.async { nav.rowsByPanel[pid] = displayRows }
            }
        }()
        // Enter-to-edit handshake: adopt a pending edit request when this panel owns the row.
        // Only the LIVE panel adopts (a daily todo shows in the week AND month panels — without
        // the activePanel gate both would mount an editor); the re-check inside the hop makes
        // adoption single-consumer even if two panels raced past the guard.
        let _ = {
            guard let nav, let req = nav.editRequest,
                  nav.activePanel.isEmpty || nav.activePanel == scope + "|" + key,
                  displayRows.contains(where: { Self.anchor($0) == req.anchor }) else { return }
            DispatchQueue.main.async {
                guard nav.editRequest == req else { return }
                nav.editRequest = nil
                editingRow = req.anchor
            }
        }()
        // Delete-key handshake, same single-consumer shape: the live panel owning the selected
        // rows raises the window-level confirm dialog.
        let _ = {
            guard let nav, let req = nav.deleteRequest,
                  nav.activePanel.isEmpty || nav.activePanel == scope + "|" + key,
                  displayRows.contains(where: { req.anchors.contains(Self.anchor($0)) }) else { return }
            DispatchQueue.main.async {
                guard nav.deleteRequest == req else { return }
                nav.deleteRequest = nil
                requestDeleteSelected(req.anchors)
            }
        }()
        // ⇧Enter handshake: add a sub-item under the selected row, then edit it in place.
        let _ = {
            guard let nav, let req = nav.subItemRequest,
                  nav.activePanel.isEmpty || nav.activePanel == scope + "|" + key,
                  displayRows.contains(where: { Self.anchor($0) == req.anchor }) else { return }
            DispatchQueue.main.async {
                guard nav.subItemRequest == req else { return }
                nav.subItemRequest = nil
                addSubItem(anchor: req.anchor, sibling: req.sibling)
            }
        }()
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if prefs.deadlines {
                        deadlineSection(start: start, end: end, today: today)
                    }
                    ForEach(sections, id: \.key) { s in
                        section(s, kids: kids, live: live, today: today, proxy: proxy)
                    }
                    if sections.isEmpty {
                        Text(
                            "Nothing on the list — you’re clear. Add “- [ ] …” items to an event’s note or this scope’s notepad."
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(theme.text.opacity(0.5))
                        .padding(.top, 6)
                    }
                }
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .onChange(of: nav?.cursor ?? -1) { _, c in
                guard let nav, nav.active, displayRows.indices.contains(c) else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(Self.anchor(displayRows[c]), anchor: .center)
                }
            }
            // A row entered edit mode (incl. the ⇧/⌘Enter placeholder, which may land far
            // below a long subtree) → glide it into view. The hop lets the freshly-refrozen
            // structure mount the new row first, so scrollTo has a real target.
            .onChange(of: editingRow) { _, r in
                guard let r else { return }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo(r, anchor: .center)
                    }
                }
            }
        }
        .coordinateSpace(name: Self.rowSpaceName)
        #if os(macOS)
            // ONE AppKit right-click layer per panel (the ChartMouseLayer pattern): rows are
            // VARIABLE-HEIGHT (subtrees — no grid math), so the layer resolves the clicked row
            // from the frames the rows themselves report into rowFrames, and consumes the event.
            // Non-row right-clicks fall through to the .contextMenu below. iOS compiles this
            // out because the row menu uses pointer events.
            .background(DashRightClickLayer(frames: rowFrames, onHit: { todo, windowPoint in
                // Re-resolve through `live` so the callout reflects the current parse of the line.
                let t = live[Self.anchor(todo)] ?? todo
                onRowMenu(TodoRowMenuRequest(todo: t, done: t.done, pinTag: "pinned",
                                             windowPoint: windowPoint, actions: rowMenuActions()))
            }, onAway: {
                if let nav, !nav.selected.isEmpty {
                    nav.selected.removeAll()
                }
            }))
        #endif
            // Right-click anywhere OUTSIDE a row = the cog's layering menu (single-sourced from
            // DashTodoCatalog, writing through DashTodoSettings — same as the webview's popup).
            .contextMenu { prefsMenu }
    }

    // ── Row-menu writes (the right-click callout's actions) ──────────────────────────────────

    /// One-line token rewrite through toggleTodo's exact source routing + the serve-stale
    /// refresh (NativeProjPanel.rewrite's pattern). `adopt` keeps the frozen structure — our
    /// own write, no reshuffle; Delete passes false so the refreeze drops the row.
    private func rewrite(_ t: ParsedTodo, adopt: Bool, _ transform: (String, Int) -> String?) {
        Self.rewriteTodoLine(engine, t, transform)
        engine.wake() // repaint now — the paused render clock won't (see NativeProjPanel)
        if adopt {
            frozen?.stamp = engine.todoDataStamp
        }
    }

    /// The row callout's write actions — assignment-style construction (EventMenuActions'
    /// pattern; never grow a many-argument call here). Check/Uncheck reuses the checkbox's
    /// toggle path; Go to Definition the row's open path (drawer / fly-to-note).
    private func rowMenuActions() -> TodoRowMenuActions {
        var a = TodoRowMenuActions()
        a.toggle = { t in toggle(t) }
        // Edit: swap the row's text for the inline markdown line editor (macOS right-click
        // only). Editing implies SELECTED — the row
        // keeps its wash/bar during the edit and stays selected after the commit.
        a.edit = { t in
            editingRow = Self.anchor(t)
            nav?.selected = [Self.anchor(t)]
            engine.deselectAll() // exclusive selection systems (see the select closure)
        }
        a.openTodo = { t in openRow(t) }
        a.setColor = { t, c in rewrite(t, adopt: true) { TodoIndex.setColorToken($0, line: $1, color: c) } }
        // Pin/Unpin do NOT adopt: the movement into/out of the Pinned section IS the feedback
        // — let the refreeze reshuffle immediately (unlike a checkbox, where stay-in-place wins).
        a.pin = { t in rewrite(t, adopt: false) { TodoIndex.addTag($0, line: $1, tag: "pinned") } }
        a.unpin = { t in rewrite(t, adopt: false) { TodoIndex.removeTag($0, line: $1, tag: "pinned") } }
        a.setPriority = { t, n in rewrite(t, adopt: true) { TodoIndex.setPriority($0, line: $1, level: n) } }
        a.clearPriority = { t in rewrite(t, adopt: true) { TodoIndex.removePriority($0, line: $1) } }
        // #proj-hide only affects the PROJECT panel — this list keeps the row, so adopt.
        a.hide = { t in rewrite(t, adopt: true) { TodoIndex.addTag($0, line: $1, tag: "proj-hide") } }
        a.delete = { t in // window-level confirm dialog first; the closure is the yes-path
            onDeleteRequest(t.text, Self.sourceLabel(t)) {
                engine.undoableEdit {
                    rewrite(t, adopt: false) { TodoIndex.removeTodoLine($0, line: $1) }
                }
            }
        }
        return a
    }

    /// Human name of a todo's SOURCE for the delete confirm ("from …"): the owning event, or
    /// which daily/weekly/monthly note the line lives in.
    public static func sourceLabel(_ t: ParsedTodo) -> String {
        if t.source == "event" {
            return "event “\(t.eventTitle.isEmpty ? "(untitled)" : t.eventTitle)”"
        }
        let d = t.dailyDate ?? ""
        if d.hasPrefix("week:") {
            return "the weekly note of the week of \(d.dropFirst(5))"
        }
        if d.hasPrefix("month:") {
            return "the monthly note of \(d.dropFirst(6))"
        }
        return "the daily note on \(d)"
    }

    /// ⇧Enter (child) / ⌘Enter (sibling): insert a placeholder row DIRECTLY under the selected
    /// one — a child one indent deeper (above existing sub-items) or a sibling at the same
    /// level — select it, and open its inline editor with the placeholder fully selected:
    /// typing replaces it, plain Enter keeps it, Esc CANCELS the creation entirely. The undo
    /// GROUP opened here closes when the editor ends: a commit lands insert + text as one ⌘Z
    /// step; a cancel restores the pre-insert state, so the group commits to nothing.
    private func addSubItem(anchor originAnchor: String, sibling: Bool) {
        let placeholder = "work on..."
        guard let origin = engine.todoFeed(today: Self.todayIso())
            .first(where: { Self.anchor($0) == originAnchor }) else { return }
        engine.openUndoGroup()
        let stamp = Self.todayIso() + "T" + Self.clockNow()
        // A child lands at origin.line + 1; a sibling lands BELOW the origin's whole subtree —
        // capture the real insertion line from the note the transform actually saw.
        var newLine = origin.line + 1
        let inserted = Self.rewriteTodoLine(engine, origin) { note, ln in
            if sibling {
                newLine = TodoIndex.subtreeEnd(note, line: ln) + 1
                return TodoIndex.insertSiblingTodo(note, line: ln, text: placeholder, stamp: stamp)
            }
            return TodoIndex.insertSubTodo(note, line: ln, text: placeholder)
        }
        guard inserted else {
            engine.closeUndoGroup()
            return
        }
        // A folded parent must open to show its new child (a sibling shows regardless).
        let row = "\(TodoFeed.scopeKey(origin))\0\(newLine)"
        if !sibling {
            nav?.collapsedSubs.remove(originAnchor)
        }
        nav?.selected = [row]
        editingRow = row
        editingPreselect = placeholder
        creating = (row: row, origin: originAnchor)
        engine.wake()
    }

    /// Delete-key path: confirm-then-remove the selected rows' source lines as ONE undo entry.
    /// A single row names its source in the dialog; several confirm as a count.
    private func requestDeleteSelected(_ anchors: Set<String>) {
        let todos = engine.todoFeed(today: Self.todayIso()).filter { anchors.contains(Self.anchor($0)) }
        guard !todos.isEmpty else { return }
        let text = todos.count == 1 ? todos[0].text : "\(todos.count) selected to-dos"
        let source = todos.count == 1 ? Self.sourceLabel(todos[0]) : nil
        onDeleteRequest(text, source) {
            engine.undoableEdit {
                // DESCENDING line order: removing a line renumbers everything below it, so
                // same-note deletions must go bottom-up to keep the remaining anchors true.
                for t in todos.sorted(by: { $0.line > $1.line }) {
                    Self.rewriteTodoLine(engine, t) { TodoIndex.removeTodoLine($0, line: $1) }
                }
            }
            nav?.selected.removeAll()
            engine.wake()
        }
    }

    /// A todo's soft-link identity (note scope + line) — stable across a toggle, unlike tieKey
    /// (whose raw-line component changes when `[ ]` flips or a done: stamp lands).
    public static func anchor(_ t: ParsedTodo) -> String {
        "\(TodoFeed.scopeKey(t))\0\(t.line)"
    }

    /// One visible row of the fold-aware tree walk.
    struct RowItem {
        let todo: ParsedTodo
        let foldable: Bool
        let folded: Bool
        let hidden: Int // subtree rows hidden under a folded parent
    }

    /// The fold-aware subtree: rendered RECURSIVELY (TodoSubtree) so each parent's children live
    /// in one zero-spacing wrapper that draws a CONTINUOUS guide border.
    /// A CLASS on purpose (flamegraph-driven, same story as TodoSubtree.Ctx): as a struct, every
    /// subtree view stored its WHOLE descendant tree by value, and the AttributeGraph's row diff
    /// compared each ParsedTodo elementwise down the tree — parent × descendants work on the
    /// real store. As a reference the graph compares one pointer per node.
    final class RowNode {
        let item: RowItem
        let children: [RowNode]

        init(item: RowItem, children: [RowNode]) {
            self.item = item
            self.children = children
        }
    }

    private var collapsedSet: Set<String> {
        nav?.collapsedSubs ?? []
    }

    /// Click on a subtree's guide line: fold that parent and smoothly center its row.
    private func foldAndCenter(_ t: ParsedTodo, proxy: ScrollViewProxy?) {
        guard let nav else { return }
        let a = Self.anchor(t)
        withAnimation(.easeInOut(duration: 0.2)) { _ = nav.collapsedSubs.insert(a) }
        engine.wake()
        withAnimation(.easeInOut(duration: 0.3)) { proxy?.scrollTo(a, anchor: .center) }
    }

    private func toggleFold(_ t: ParsedTodo) {
        guard let nav else { return }
        let a = Self.anchor(t)
        withAnimation(.easeInOut(duration: 0.17)) {
            if nav.collapsedSubs.contains(a) {
                nav.collapsedSubs.remove(a)
            } else {
                nav.collapsedSubs.insert(a)
            }
        }
        engine.wake()
    }

    /// Build each root's fold-aware subtree (folded parents keep no children).
    private func visibleTree(roots: [ParsedTodo],
                             kids: [String: [ParsedTodo]]) -> [RowNode] {
        func node(_ t: ParsedTodo) -> RowNode {
            let children = kids["\(TodoFeed.scopeKey(t))\0\(t.line)"] ?? []
            let folded = !children.isEmpty && collapsedSet.contains(Self.anchor(t))
            let item = RowItem(todo: t, foldable: !children.isEmpty, folded: folded,
                               hidden: folded ? TodoFeed.subtree(t, kids).count - 1 : 0)
            return RowNode(item: item, children: folded ? [] : children.map(node))
        }
        return roots.map(node)
    }

    private func flatten(_ nodes: [RowNode]) -> [RowItem] {
        nodes.flatMap { [$0.item] + flatten($0.children) }
    }

    /// The frozen list structure, refreshed only at FULL-RENDER boundaries: first render, panel
    /// re-key / prefs change, or a data change we didn't make ourselves.
    private func frozenStructure(todos: [ParsedTodo], start: String, end: String, word: String,
                                 prefs: TodoFeedPrefs) -> ([TodoSection], [String: [ParsedTodo]]) {
        let basis = "\(scope)|\(key)|\(prefs.deadlines)|\(prefs.sections.sorted())|\(prefs.sources.sorted())"
        let stamp = engine.todoDataStamp
        if let f = frozen, f.basis == basis, f.stamp == stamp {
            return (f.sections, f.kids)
        }
        let sections = NativeDash.diagTime("frozenStructure(\(scope)|\(key))") {
            scope == "day"
                ? TodoFeed.sectionsForDay(todos, viewIso: key, today: Self.todayIso(), prefs: prefs)
                : TodoFeed.rangeSections(todos, start: start, end: end, word: word, prefs: prefs)
        }
        let kids = TodoFeed.childrenIndex(todos)
        // @State writes inside body are deferred; hop off the render pass.
        let f = Frozen(basis: basis, stamp: stamp, sections: sections, kids: kids)
        DispatchQueue.main.async { frozen = f }
        return (sections, kids)
    }

    private var dashScope: DashTodoScope {
        scope == "day" ? .day : scope == "week" ? .week : .month
    }

    /// The user's layering prefs for this scope (⚙ / right-click), falling back to defaults.
    private var effectivePrefs: TodoFeedPrefs {
        guard let settings else {
            return scope == "day" ? .day : scope == "week" ? .week : .month
        }
        let p = settings[dashScope]
        return TodoFeedPrefs(deadlines: p.deadlines,
                             sections: Array(p.sections), sources: Array(p.sources))
    }

    @ViewBuilder private var prefsMenu: some View {
        if let settings {
            Toggle("Display Deadlines", isOn: Binding(
                get: { settings[dashScope].deadlines },
                set: { on in settings[dashScope].deadlines = on; engine.wake() }
            ))
            Menu("Show Collections") {
                ForEach(DashTodoCatalog.sections(for: dashScope), id: \.key) { entry in
                    Toggle(entry.label, isOn: Binding(
                        get: { settings[dashScope].sections.contains(entry.key) },
                        set: { on in
                            if on {
                                settings[dashScope].sections.insert(entry.key)
                            } else {
                                settings[dashScope].sections.remove(entry.key)
                            }
                            engine.wake()
                        }
                    ))
                }
            }
            Menu("Collect from…") {
                ForEach(DashTodoCatalog.sources, id: \.key) { entry in
                    Toggle(entry.label, isOn: Binding(
                        get: { settings[dashScope].sources.contains(entry.key) },
                        set: { on in
                            if on {
                                settings[dashScope].sources.insert(entry.key)
                            } else {
                                settings[dashScope].sources.remove(entry.key)
                            }
                            engine.wake()
                        }
                    ))
                }
            }
        }
    }

    private var range: (String, String) {
        switch scope {
        case "day": (key, key)
        case "week": (key, TodoIndex.addDuration(key, 6, "d"))
        default: ("\(key)-01", CalendarEngine.monthEndIso(key))
        }
    }

    public static func todayIso() -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }

    // ── Sections ─────────────────────────────────────────────────────────────────────────────

    @ViewBuilder
    private func section(_ s: TodoSection, kids: [String: [ParsedTodo]],
                         live: [String: ParsedTodo], today: String,
                         proxy: ScrollViewProxy? = nil) -> some View {
        let capped = s.done && s.items.count > Self.doneShow
        let open = !capped || doneOpen.contains(s.key)
        let roots = open ? s.items : Array(s.items.prefix(Self.doneShow))
        let tree = visibleTree(roots: roots, kids: kids)
        let ctx = TodoSubtree.Ctx(
            today: today,
            ownNoteKey: scope == "day" ? key : scope == "week" ? "week:\(key)" : "month:\(key)",
            theme: theme, live: live, nav: nav, frames: rowFrames,
            toggle: { self.toggle($0) },
            open: { self.openRow($0) },
            fold: { self.toggleFold($0) },
            foldAndCenter: { t in self.foldAndCenter(t, proxy: proxy) },
            editing: editingRow,
            editingPreselect: editingPreselect,
            endEdit: { t, rest in
                let isCreation = creating != nil && creating?.row == editingRow
                if let rest {
                    // ONE calendar-undo entry (⌘Z/⇧⌘Z restore the row's old text once the
                    // editor is closed; while it's open the field's native undo owns ⌘Z).
                    // A creation's still-open undo group closes through this same commit, so
                    // insert + text land as one step. adopt: the frozen structure keeps the
                    // row in place (the checkbox rule) while the live lookup restyles it.
                    engine.undoableEdit {
                        self.rewrite(t, adopt: true) { TodoIndex.replaceTodoRest($0, line: $1, rest: rest) }
                    }
                } else if isCreation {
                    // Esc on a fresh ⇧/⌘Enter row: remove it — the note returns to its
                    // pre-insert text, the open undo group commits to NOTHING, and the
                    // original row takes the selection back. As if nothing happened.
                    Self.rewriteTodoLine(engine, t) { TodoIndex.removeTodoLine($0, line: $1) }
                    engine.closeUndoGroup()
                    nav?.selected = creating.map { [$0.origin] } ?? []
                    engine.wake()
                }
                self.editingRow = nil
                self.editingPreselect = nil
                self.creating = nil
            },
            select: { t, shift in
                guard !NativeDash.tapsSuppressed else { return } // pinch lift-off, not a real click
                nav?.select(Self.anchor(t), shift: shift)
                // The two selection systems are EXCLUSIVE: picking a TODO row drops the
                // calendar's item selection (and a canvas click drops this one), so Enter
                // always speaks to exactly one of them.
                engine.deselectAll()
            }
        )
        VStack(alignment: .leading, spacing: 5) {
            SectionHeader(title: s.title, count: s.items.count,
                          hidden: capped && !open ? s.items.count - Self.doneShow : 0,
                          chevron: capped, open: open, theme: theme) {
                if open {
                    doneOpen.remove(s.key)
                } else {
                    doneOpen.insert(s.key)
                }
            }
            // Recursive subtrees: zero-spacing wrappers own the CONTINUOUS guide borders; each
            // row still renders the LIVE parse of its line in its frozen position.
            // LAZY roots (flamegraph-driven): the outer LazyVStack is lazy per SECTION, so a
            // dense month section built EVERY root subtree at once — the AttributeGraph grew
            // by the whole list and per-frame graph bookkeeping scaled with it. Lazy roots
            // keep layout pixel-identical while only materializing near-viewport subtrees.
            LazyVStack(alignment: .leading, spacing: 5) {
                ForEach(tree.indices, id: \.self) { i in
                    TodoSubtree(node: tree[i], ctx: ctx)
                }
            }
        }
    }

    /// The day scope's deadline window (the web's cc-dd-range dropdown). Session-global like the
    /// webview's module variable — panels re-key per day, so per-panel @State would reset daily.
    @MainActor public static var dayDeadlineRange = "d30"
    public static let dayDeadlineOpts: [(String, String)] = [
        ("week", "This week"), ("month", "This month"), ("d30", "30 days"),
        ("m3", "3 months"), ("m6", "6 months"),
    ]

    /// The last day (inclusive) to show deadlines through (ports deadlineWindowEnd).
    public static func dayDeadlineEnd(_ viewIso: String, range: String) -> String {
        let p = viewIso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3,
              let d0 = utcCalendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
        else { return viewIso }
        switch range {
        case "week": // through Saturday
            return TodoIndex.addDuration(viewIso, 6 - (utcCalendar.component(.weekday, from: d0) - 1), "d")
        case "month":
            return CalendarEngine.monthEndIso(String(viewIso.prefix(7)))
        case "m3", "m6":
            let months = range == "m3" ? 3 : 6
            guard let dt = utcCalendar.date(byAdding: .month, value: months, to: d0) else { return viewIso }
            let c = utcCalendar.dateComponents([.year, .month, .day], from: dt)
            return String(format: "%04d-%02d-%02d", c.year ?? p[0], c.month ?? p[1], c.day ?? p[2])
        default:
            return TodoIndex.addDuration(viewIso, 30, "d")
        }
    }

    @ViewBuilder
    private func deadlineSection(start: String, end: String, today: String) -> some View {
        let day = scope == "day"
        let winEnd = day ? Self.dayDeadlineEnd(key, range: deadlineRange) : end
        let all: [(Deadline, String)] = engine.viewDeadlines()
            .map { d in (d, String(format: "%04d-%02d-%02d", d.year, d.month + 1, d.day)) }
            .filter { $0.1 >= start && $0.1 <= winEnd }
            .sorted { a, b in a.1 != b.1 ? a.1 < b.1 : a.0.hour < b.0.hour }
        let list = day ? Array(all.prefix(10)) : all
        if !list.isEmpty || day {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    SectionHeader(title: day ? "Upcoming Deadlines"
                        : "Deadlines in \(scope == "week" ? "this week" : "this month")",
                        count: list.count, hidden: 0, chevron: false, open: true,
                        theme: theme, onChevron: {})
                    if day { // the web's window dropdown, as a native menu
                        Menu {
                            ForEach(Self.dayDeadlineOpts, id: \.0) { v, label in
                                Button(label) {
                                    deadlineRange = v
                                    Self.dayDeadlineRange = v
                                }
                            }
                        } label: {
                            Text(Self.dayDeadlineOpts.first { $0.0 == deadlineRange }?.1 ?? "30 days")
                                .font(.system(size: 10))
                                .foregroundStyle(theme.textMuted)
                        }
                        .dashMenuStyle()
                        .fixedSize()
                    }
                }
                if list.isEmpty {
                    Text("No deadlines in this window.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.text.opacity(0.45))
                }
                ForEach(list, id: \.0.id) { d, iso in
                    DeadlineRowView(deadline: d, label: "\(Self.relDue(today, iso)) · \(Self.hhmm(d.hour))",
                                    theme: theme) {
                        if let onReveal {
                            onReveal(d.id) // phone: dismiss the drawer, then fly
                        } else {
                            engine.revealAndSelect(id: d.id)
                        }
                    }
                }
            }
        }
    }

    // ── Actions (the same soft-link writes the webview posted back) ──────────────────────────

    /// Flip a todo's checkbox in its source note (done-stamped), through the engine's own write
    /// paths. Shared by the TODO and PROJ panels.
    public static func toggleTodo(_ engine: CalendarEngine, _ t: ParsedTodo) {
        guard !NativeDash.tapsSuppressed else { return } // pinch lift-off, not a real click
        guard !NativeDash.readOnly, !engine.cloudReadOnly else { return }
        let stamp = todayIso() + "T" + clockNow()
        engine.undoableEdit {
            rewriteTodoLine(engine, t, refresh: false) { TodoIndex.toggleTodoLine($0, line: $1, stamp: stamp) }
        }
        engine.todoFeedRefreshNow(today: todayIso())
    }

    /// A row can outlive the text it rendered while a background refresh is in
    /// flight. Reject a different task at the same line and show the current feed.
    @discardableResult
    public static func rewriteTodoLine(_ engine: CalendarEngine, _ t: ParsedTodo, refresh: Bool = true,
                                       _ transform: (String, Int) -> String?) -> Bool {
        guard !NativeDash.readOnly, !engine.cloudReadOnly else { return false }
        defer {
            if refresh { engine.todoFeedRefreshNow(today: todayIso()) }
        }
        let key = t.source == "daily" ? t.dailyDate : nil
        let current: String
        if let key {
            current = engine.dailyNote(key)
        } else {
            guard !t.eventId.isEmpty else { return false }
            current = t.occurrenceKey.map { engine.occNote(t.eventId, $0) } ?? engine.notes(t.eventId)
        }
        let lines = current.components(separatedBy: "\n")
        guard (1 ... lines.count).contains(t.line), lines[t.line - 1] == t.raw,
              let next = transform(current, t.line), next != current,
              ManagedNote.splitNote(next).managed == ManagedNote.splitNote(current).managed else { return false }
        if let key {
            engine.setDailyNote(key, next)
        } else {
            engine.applyTodoNote(eventId: t.eventId, occKey: t.occurrenceKey, value: next)
        }
        return true
    }

    private func toggle(_ t: ParsedTodo) {
        guard !NativeDash.tapsSuppressed else { return } // pinch lift-off, not a real click

        // A checkbox click on a member of a MULTI-selection drives the whole selection to the
        // clicked row's new state (check one → check all; uncheck likewise).
        if let nav, nav.selected.count > 1, nav.selected.contains(Self.anchor(t)) {
            Self.toggleSelected(engine, target: !t.done, anchors: nav.selected)
        } else {
            Self.toggleTodo(engine, t)
        }
        // Our own write: adopt its data stamp so the frozen structure is NOT refrozen — the row
        // stays in place, animating; external changes still refreeze on their own stamps.
        frozen?.stamp = engine.todoDataStamp
    }

    /// Drive EVERY selected row to `target` — resolved from the current feed by anchor — as ONE
    /// calendar-undo entry (a stray multi-check is a single ⌘Z away).
    public static func toggleSelected(_ engine: CalendarEngine, target: Bool, anchors: Set<String>) {
        guard !NativeDash.readOnly, !engine.cloudReadOnly else { return }
        let stamp = todayIso() + "T" + clockNow()
        let todos = engine.todoFeed(today: todayIso()).filter { anchors.contains(anchor($0)) }
        engine.undoableEdit {
            for t in todos {
                rewriteTodoLine(engine, t, refresh: false) {
                    TodoIndex.toggleTodoLine($0, line: $1, checked: target, stamp: stamp)
                }
            }
        }
        engine.todoFeedRefreshNow(today: todayIso())
    }

    private func openRow(_ t: ParsedTodo) {
        guard !NativeDash.tapsSuppressed else { return } // pinch lift-off, not a real click
        // Navigating to the source moves the interaction INTO the calendar/drawer system —
        // the TODO selection ends here (the exclusive-systems rule).
        nav?.selected.removeAll()
        if t.source == "event" {
            // Opens the event drawer landing in the note editor AT this row's source line —
            // in the occurrence note when the todo lives there (the web's data-open flow).
            onOpen(t.eventId, t.line, t.occurrenceKey)
        } else if let key = t.dailyDate {
            onJump(key, t.line) // fly to the note, landing in the editor at this line
        }
    }

    public static func clockNow() -> String {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
        return String(format: "%02d:%02d:%02d", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// The web's finishedLabel: relative done-day + the stamp's wall time when present.
    public static func finishedLabel(_ viewIso: String, _ stamp: String) -> String {
        let rel = relDue(viewIso, String(stamp.prefix(10)))
        guard stamp.count >= 16 else { return rel }
        return "\(rel) · \(stamp.dropFirst(11).prefix(5))"
    }

    /// "today" / "3d over" / "in 3d" / the date — a compact relative-due label.
    public static func relDue(_ today: String, _ iso: String) -> String {
        guard iso.count >= 10 else { return iso }
        let d = String(iso.prefix(10))
        if d == today {
            return "today"
        }
        let days = daysBetween(today, d)
        if days == 1 {
            return "tomorrow"
        }
        if days == -1 {
            return "yesterday"
        }
        return days < 0 ? "\(-days)d ago" : "in \(days)d"
    }

    /// Memoized — Calendar/DateComponents math showed up per-row in the real-store profile
    /// (relDue runs for every row render); the same few (today, due) pairs repeat constantly.
    @MainActor private static var daysCache: [String: Int] = [:]
    @MainActor public static func daysBetween(_ a: String, _ b: String) -> Int {
        let key = a + "|" + b
        if let hit = daysCache[key] {
            return hit
        }
        func date(_ s: String) -> Date? {
            let p = s.split(separator: "-").compactMap { Int($0) }
            guard p.count == 3 else { return nil }
            return utcCalendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
        }
        guard let da = date(a), let db = date(b) else { return 0 }
        let d = utcCalendar.dateComponents([.day], from: da, to: db).day ?? 0
        if daysCache.count > Layout.measureCacheCap {
            daysCache.removeAll()
        }
        daysCache[key] = d
        return d
    }

    public static func hhmm(_ hour: CGFloat) -> String {
        let t = Int((hour * 60).rounded())
        return String(format: "%02d:%02d", (t / 60) % 24, t % 60)
    }
}

/// Row frames keyed by anchor, in the panel-root's named coordinate space — a plain class box
/// written from row backgrounds during layout (cheap; no @State, no preference aggregation).
/// The right-click layer resolves the clicked row from it; VARIABLE-HEIGHT rows (subtrees) are
/// free because every row reports its real rect.
final class TodoRowFrameStore {
    /// Rects are the CONTENT cluster (checkbox + text + selection indent), not the full row —
    /// the click-away deselect must treat the empty space right of a row as empty.
    fileprivate var rows: [String: (rect: CGRect, todo: ParsedTodo)] = [:]

    /// Exact content hit — the left-click test (a miss here deselects).
    fileprivate func hit(_ p: CGPoint) -> ParsedTodo? {
        rows.values.first { $0.rect.contains(p) }?.todo
    }

    /// Row-BAND hit (the content's vertical span, rightward to the panel edge) — the
    /// right-click test, so the callout still opens anywhere along the row like before.
    fileprivate func bandHit(_ p: CGPoint) -> ParsedTodo? {
        rows.values.first { p.y >= $0.rect.minY && p.y <= $0.rect.maxY && p.x >= $0.rect.minX }?.todo
    }
}

/// The per-row frame reporter (a row's .background): reads the row's rect in the panel-root
/// space and writes it into the shared store. Layout-driven — the GeometryReader body re-runs
/// as the row moves (scroll included), and unmounting (LazyVStack, folds) clears the entry.
private struct RowFrameReporter: View {
    let anchor: String
    let todo: ParsedTodo
    let frames: TodoRowFrameStore

    var body: some View {
        GeometryReader { g in
            let _ = frames.rows[anchor] = (g.frame(in: .named(NativeDashPanel.rowSpaceName)), todo)
            Color.clear
        }
        .onDisappear { frames.rows[anchor] = nil }
    }
}

#if os(macOS)
    /// ONE background NSView per panel with a LOCAL rightMouseDown monitor (the ChartMouseLayer
    /// pattern — SwiftUI content above eats hit-tests, monitors don't care). The view fills the
    /// panel root, so its flipped local coordinates ARE the named panel space the rows report in;
    /// a click landing inside a reported row rect opens the callout and consumes the event, all
    /// other clicks pass through (the panel's .contextMenu keeps the layering menu).
    private struct DashRightClickLayer: NSViewRepresentable {
        let frames: TodoRowFrameStore
        var onHit: (ParsedTodo, CGPoint) -> Void // (row's todo, click in WINDOW coords)
        var onAway: () -> Void = {} // left click inside the panel that hits NO row → deselect

        func makeNSView(context _: Context) -> Layer {
            let v = Layer()
            apply(to: v)
            return v
        }

        func updateNSView(_ v: Layer, context _: Context) {
            apply(to: v)
        }

        private func apply(to v: Layer) {
            v.frames = frames
            v.onHit = onHit
            v.onAway = onAway
        }

        final class Layer: NSView {
            var frames: TodoRowFrameStore?
            var onHit: ((ParsedTodo, CGPoint) -> Void)?
            var onAway: (() -> Void)?

            override var isFlipped: Bool {
                true
            } // top-left origin, like the SwiftUI space the rows report in

            /// Never the hit-test target: left clicks belong to the SwiftUI rows above.
            override func hitTest(_: NSPoint) -> NSView? {
                nil
            }

            /// Parked/warmed twins of this panel stay mounted at opacity 0 — their monitors must
            /// not steal the live panel's right-clicks.
            private var effectivelyVisible: Bool {
                guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
                var l = layer
                while let cur = l {
                    if cur.opacity < 0.01 {
                        return false
                    }
                    l = cur.superlayer
                }
                return true
            }

            private var rightClickMonitor: Any?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if window == nil {
                    if let m = rightClickMonitor {
                        NSEvent.removeMonitor(m)
                        rightClickMonitor = nil
                    }
                } else if rightClickMonitor == nil {
                    rightClickMonitor = NSEvent
                        .addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) {
                            [weak self] e in
                            guard let self, e.window === self.window, self.effectivelyVisible else { return e }
                            let p = self.convert(e.locationInWindow, from: nil)
                            if e.type == .leftMouseDown {
                                // Click-away: a left click INSIDE the panel that lands on no row
                                // clears the selection. Row clicks (checkbox included — its rect
                                // is part of the row frame) never fire this; clicks outside the
                                // panel are the canvas catcher's business. Always passes through.
                                if self.bounds.contains(p), self.frames?.hit(p) == nil {
                                    self.onAway?()
                                }
                                return e
                            }
                            guard self.bounds.contains(p), let todo = self.frames?.bandHit(p) else { return e }
                            self.onHit?(todo, e.locationInWindow)
                            return nil // consumed — no pass-through context menus underneath
                        }
                }
            }

            deinit {
                if let m = rightClickMonitor {
                    NSEvent.removeMonitor(m)
                }
            }
        }
    }
#endif

/// A section header: uppercase title, count badge, optional "+N more" hint + expansion chevron
/// (the PROJ panel's disclosure language). Shared with NativeProjPanel.
struct SectionHeader: View {
    let title: String
    let count: Int
    let hidden: Int
    let chevron: Bool
    let open: Bool
    let theme: Theme
    var onChevron: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // The same type as the Canvas header's eyebrow ("MONTHLY DASHBOARD" —
            // drawPanelChrome): 10pt, 1.5 tracking, theme.textMuted.
            Text(title.uppercased())
                .font(.system(size: 10))
                .kerning(1.5)
                .foregroundStyle(theme.textMuted)
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(theme.accentGrey.opacity(0.18)))
                .foregroundStyle(theme.text.opacity(0.7))
            if hidden > 0 {
                Text("+\(hidden) more")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.accentGrey)
            }
            if chevron {
                Spacer(minLength: 4)
                Button(action: onChevron) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(theme.accentGrey)
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("Show all / top items")
            }
        }
    }
}

/// One deadline row (the web's .cc-dd-ddl): color dot, title filling the row, and the
/// relative-due + time label RIGHT-ALIGNED at the row's edge; hover washes the row and tints
/// the title; click navigates to the deadline.
private struct DeadlineRowView: View {
    let deadline: Deadline
    let label: String
    let theme: Theme
    var onOpen: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 7) {
                Circle().fill(theme.eventBorder(deadline.color)).frame(width: 8, height: 8)
                Text(deadline.title.isEmpty ? "(untitled)" : deadline.title)
                    .font(.system(size: 12))
                    .foregroundStyle(hovering ? Theme.accent : theme.text)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading) // flex:1 → label right-aligns
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.text.opacity(0.6))
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(hovering ? theme.accentGrey.opacity(0.14) : .clear)
                    .padding(.horizontal, -4)
            )
        }
        .buttonStyle(.plain)
        .handCursor()
        .onHover { hovering = $0 }
    }
}

/// One fold-aware subtree, rendered recursively: the parent row, then its children inside a
/// ZERO-SPACING wrapper indented 18pt — whose leading border is ONE continuous guide line from
/// just below the parent's checkbox down through the last visible descendant (per the user's
/// wrapper-with-left-border design; per-row segments left dashed gaps at the inter-row margins).
/// The line carries a ~10pt hover band: hovering thickens the whole line; clicking folds THIS
/// parent and smoothly centers its row.
private struct TodoSubtree: View {
    /// A CLASS on purpose (flamegraph-driven): as a struct stored in EVERY recursive row view,
    /// SwiftUI's AttributeGraph deep-compared the embedded whole-feed `live` dictionary
    /// (Dictionary== over every ParsedTodo) on each row diff — rows × feed work that produced
    /// the 200-500ms frames on the real store. As a reference the graph compares a pointer.
    /// A fresh instance per panel body eval is fine: the Equatable host gate means the body
    /// only runs when content really changed, so rows should re-render then anyway.
    final class Ctx {
        let today: String
        let ownNoteKey: String
        let theme: Theme
        let live: [String: ParsedTodo]
        let nav: NativeDashNavModel?
        let frames: TodoRowFrameStore // rows report their panel-space frames (right-click)
        let toggle: (ParsedTodo) -> Void
        let open: (ParsedTodo) -> Void
        let fold: (ParsedTodo) -> Void
        let foldAndCenter: (ParsedTodo) -> Void
        let editing: String? // anchor of the row swapped for the inline editor (nil = none)
        let editingPreselect: String? // editor opens with this prefix selected (⇧Enter placeholder)
        let endEdit: (ParsedTodo, String?) -> Void // edited rest to commit, nil = cancel
        let select: (ParsedTodo, Bool) -> Void // row click; Bool = shift held (toggle membership)

        init(today: String, ownNoteKey: String, theme: Theme, live: [String: ParsedTodo],
             nav: NativeDashNavModel?, frames: TodoRowFrameStore,
             toggle: @escaping (ParsedTodo) -> Void, open: @escaping (ParsedTodo) -> Void,
             fold: @escaping (ParsedTodo) -> Void, foldAndCenter: @escaping (ParsedTodo) -> Void,
             editing: String? = nil, editingPreselect: String? = nil,
             endEdit: @escaping (ParsedTodo, String?) -> Void = { _, _ in },
             select: @escaping (ParsedTodo, Bool) -> Void = { _, _ in }) {
            self.today = today; self.ownNoteKey = ownNoteKey; self.theme = theme
            self.live = live; self.nav = nav; self.frames = frames
            self.toggle = toggle; self.open = open; self.fold = fold
            self.foldAndCenter = foldAndCenter
            self.editing = editing; self.editingPreselect = editingPreselect; self.endEdit = endEdit
            self.select = select
        }
    }

    let node: NativeDashPanel.RowNode
    let ctx: Ctx

    @State private var guideHover = false

    var body: some View {
        let t = ctx.live[NativeDashPanel.anchor(node.item.todo)] ?? node.item.todo
        let focused = ctx.nav.map {
            $0.active && $0.currentRow.map(NativeDashPanel.anchor) == NativeDashPanel.anchor(t)
        } ?? false
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
                // Right-click ▸ Edit (or Enter on a single selection) swapped this row's TEXT
                // for the inline line editor — checkbox and the selected dressing stay put.
                if ctx.editing == NativeDashPanel.anchor(t) {
                    TodoEditingRow(todo: t, anchor: NativeDashPanel.anchor(t), theme: ctx.theme,
                                   frames: ctx.frames, preselect: ctx.editingPreselect,
                                   onToggle: { ctx.toggle(t) },
                                   onFinish: { ctx.endEdit(t, $0) })
                        .id(NativeDashPanel.anchor(t))
                } else {
                    plainRow(t, focused: focused)
                }
            #else
                plainRow(t, focused: focused)
            #endif
            if !node.children.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(node.children.indices, id: \.self) { i in
                        TodoSubtree(node: node.children[i], ctx: ctx)
                    }
                }
                .padding(.leading, 18)
            }
        }
        .background(alignment: .topLeading) {
            if !node.children.isEmpty {
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(ctx.theme.accentGrey.opacity(guideHover ? 0.75 : 0.35))
                        .frame(width: guideHover ? 2 : 1)
                        .offset(x: guideHover ? 6.5 : 7)
                    Color.clear
                        .frame(width: 10)
                        .contentShape(Rectangle())
                        .offset(x: 2.5)
                        .handCursor()
                        .onHover { guideHover = $0 }
                        .onTapGesture { ctx.foldAndCenter(node.item.todo) }
                }
                .padding(.top, 25) // start just below the parent's checkbox (5 + 2 + 15 + gap)
                .padding(.bottom, 7) // stop just short of the last child's bottom padding
            }
        }
    }

    /// The normal (non-editing) row. Its frame report (for the right-click layer + click-away
    /// deselect) now lives INSIDE TodoRow, on the content cluster — a full-width report here
    /// made the empty space right of a row count as "on the row" and never deselect.
    private func plainRow(_ t: ParsedTodo, focused: Bool) -> some View {
        TodoRow(todo: t, today: ctx.today, ownNoteKey: ctx.ownNoteKey, theme: ctx.theme,
                focused: focused,
                selected: ctx.nav?.selected.contains(NativeDashPanel.anchor(t)) ?? false,
                anchor: NativeDashPanel.anchor(t), frames: ctx.frames,
                foldable: node.item.foldable, folded: node.item.folded,
                hiddenSubs: node.item.hidden,
                onToggle: { ctx.toggle(t) },
                onOpen: { ctx.open(t) },
                onSelect: { shift in ctx.select(t, shift) },
                onFold: { ctx.fold(t) })
            .id(NativeDashPanel.anchor(t))
    }
}

/// The selected-row dressing shared by TodoRow and the editing row: a content-hugging accent
/// wash with the left accent capsule (the event box's selected-bar language). `active: false`
/// keeps a transparent stand-in so the selection animation has a stable shape to fade.
private struct TodoSelectionWash: View {
    let active: Bool
    var deepened = false // hovered while selected → the wash darkens a step

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Theme.accent.opacity(active ? (deepened ? 0.16 : 0.1) : 0))
            if active {
                Capsule()
                    .fill(Theme.accent.opacity(0.75))
                    .frame(width: 3)
                    .padding(.vertical, 3)
                    .padding(.leading, 3)
            }
        }
        .padding(.vertical, -4) // breathe past the text block, like the hover wash
        .padding(.trailing, -10) // right breathing room, matching the leading indent's weight
    }
}

#if os(macOS)
    /// The row while its text is being edited: the checkbox stays live on the left, the inline
    /// editor takes the text region, and the SELECTED dressing (wash + bar + indent) rides
    /// behind both — editing reads as "selected, with the text swapped for a field". Reports
    /// its frame like a normal row, so a click INTO the editor is a row click (no deselect).
    private struct TodoEditingRow: View {
        let todo: ParsedTodo
        let anchor: String
        let theme: Theme
        let frames: TodoRowFrameStore
        var preselect: String? = nil // opens with this prefix selected (⇧Enter placeholder)
        let onToggle: () -> Void
        let onFinish: (String?) -> Void

        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                DashCheckbox(checked: todo.done, size: 15, action: onToggle)
                    .padding(.top, 9) // centered on the editor box (4 slot + (25 − 15) / 2)
                    .handCursor()
                TodoRowEditor(todo: todo, theme: theme, preselect: preselect, onFinish: onFinish)
            }
            .padding(.leading, 14) // the selected indent — clear of the accent bar, like TodoRow
            .background(TodoSelectionWash(active: true))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RowFrameReporter(anchor: anchor, todo: todo, frames: frames))
        }
    }
#endif

/// One todo row — a faithful port of the webview's .cc-dtodo styling: 15px rounded checkbox,
/// 13px title (prefix + content as inline segments of ONE wrapped text; accent-grey prefix,
/// accent-grey + strike when done), then the 11px meta row — priority bangs (mono-heavy red;
/// levels 4-5 as a white-on-red badge), "↪ follow up …" in teal (red when overdue) OR the
/// relative due (accent-grey; red semibold when overdue), boxed project chips (≤2), and #tags
/// in the ACCENT color (≤3).
private struct TodoRow: View {
    let todo: ParsedTodo
    let today: String
    var ownNoteKey: String = "" // the hosting panel's own scope-note key — its items drop the prefix
    let theme: Theme
    var focused: Bool = false // keyboard cursor here → dashed accent ring
    var selected: Bool = false // clicked-selected → light accent wash over the row
    var anchor: String = "" // soft-link anchor for the frame report (empty = don't report)
    var frames: TodoRowFrameStore? // content-cluster rects (right-click layer + click-away)
    var foldable: Bool = false // has sub-items → trailing disclosure chevron
    var folded: Bool = false
    var hiddenSubs: Int = 0 // rows hidden under this folded parent ("+N sub")
    var onToggle: () -> Void
    var onOpen: () -> Void // navigation (jump to source) — DOUBLE-click on macOS, tap on iOS
    var onSelect: (Bool) -> Void = { _ in } // macOS single click; Bool = shift held
    var onFold: () -> Void = {}

    private static let followupTeal = Color(red: 0x4F / 255.0, green: 0xB0 / 255.0, blue: 0xB0 / 255.0)

    @State private var hovering = false
    @State private var mouseDown = false // one select per press (the drag gesture streams changes)
    // The strike-through DRAWS/RETRACTS left-to-right (the web's character-progressive animation,
    // as a width-mask over a struck copy of the same text). Seeded to the settled state; animates
    // on every done flip.
    @State private var strike: CGFloat = -1 // -1 = unseeded
    @State private var sweeping = false // strike sweep IN FLIGHT → the masked pair is mounted

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            selectionCluster
            if foldable {
                Spacer(minLength: 4)
                Button(action: onFold) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(folded ? 0 : 90))
                        .foregroundStyle(theme.accentGrey)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()
                .help("Fold / unfold sub-items")
            }
        }
        .onChange(of: todo.done, initial: true) { _, done in
            if strike < 0 {
                strike = done ? 1 : 0 // first render: settled, no animation
            } else {
                sweeping = true // mount the masked pair for the sweep, drop it after
                withAnimation(.easeInOut(duration: 0.26)) {
                    strike = done ? 1 : 0
                } completion: {
                    sweeping = false
                }
            }
        }
        .padding(.vertical, 5) // roomier than the web row box, per taste
        .frame(maxWidth: .infinity, alignment: .leading)
        // Keyboard cursor: the dashed accent ring around the whole row (the web's nav ring).
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Theme.accent.opacity(focused ? 0.8 : 0),
                              style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .padding(.horizontal, -4)
        )
        // Indentation is STRUCTURAL now (TodoSubtree nests children in padded wrappers whose
        // borders are the continuous guide lines) — the row itself carries no indent.
    }

    /// Checkbox + text region with the selection dressing hugging THIS cluster (not the full
    /// row): the light accent wash sizes to the content, and a left accent capsule — the event
    /// box's selected-bar language (BandStyle.accentWidthSelected) — marks the picked row. The
    /// selected content indents to sit clear of the bar (bar 3 + insets + the event barTextGap).
    private var selectionCluster: some View {
        HStack(alignment: .top, spacing: 12) {
            DashCheckbox(checked: todo.done, size: 15, action: onToggle)
                .padding(.top, 2) // .cc-dtodo-check margin-top
                .handCursor()
            // macOS: MOUSE-DOWN selects (shift toggles membership) — a tap gesture would sit
            // out the double-click disambiguation window and the wash would lag the click; the
            // zero-distance drag fires the instant the button goes down. Double click (layered
            // on top) navigates to the source, selecting on the way like any macOS list.
            // iOS keeps the plain tap-to-navigate (the read-only drawer has no selection).
            // The PROJ fix carries over: the Text is render-only — it otherwise claims the
            // pointer over a clickable row (arrow cursor); the contentShape carries the
            // clicks and the wrapper's handCursor/onHover own the pointer.
            #if os(macOS)
                rowContent
                    .allowsHitTesting(false)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).onEnded { onOpen() })
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                guard !mouseDown else { return }
                                mouseDown = true
                                onSelect(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
                            }
                            .onEnded { _ in mouseDown = false }
                    )
                    .handCursor()
                    .onHover { hovering = $0 }
            #else
                Button(action: onOpen) {
                    rowContent
                        .allowsHitTesting(false)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .handCursor()
                .onHover { hovering = $0 }
            #endif
        }
        // The selected content steps right to sit clear of the accent bar; the wash (sized to
        // this cluster, all four corners rounded) rides behind. Hovering a selected row DEEPENS
        // the wash (the grey text-region hover is suppressed while selected).
        .padding(.leading, selected ? 14 : 0)
        .background(selectionWash)
        // The CONTENT-hugging frame report (panel-root space, scroll-correct): right-clicks
        // match the whole row band, but the left-click-away deselect needs the true content
        // rect — empty space right of the row must read as empty.
        .background(Group {
            if let frames, !anchor.isEmpty {
                RowFrameReporter(anchor: anchor, todo: todo, frames: frames)
            }
        })
        .animation(.easeOut(duration: 0.12), value: selected)
    }

    /// The selection dressing: content-hugging accent wash + the left accent capsule.
    private var selectionWash: some View {
        TodoSelectionWash(active: selected, deepened: hovering)
    }

    /// The row's text region: pin + title + meta, with the hover wash on the TEXT REGION only
    /// (back to the web's .cc-dtodo-main:hover) — a rounded accent-grey fill bled slightly past
    /// the content so layout never shifts. The title tint rides the same hover state.
    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            // The pin prefix rides OUTSIDE the animated strikethrough text (PROJ's rule).
            // THIS panel's pin tag only — #pinned; #proj-pinned is the PROJ panel's and
            // shows no pin here.
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if TodoFeed.isPinned(todo) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                animatedTitle
            }
            metaRow
        }
        .background(
            RoundedRectangle(cornerRadius: 6)
                // Selected rows suppress the grey text-region hover — their hover feedback is
                // the row wash deepening instead (two stacked washes read as a smudge).
                .fill(hovering && !selected ? theme.accentGrey.opacity(0.14) : .clear)
                .padding(.horizontal, -6).padding(.vertical, -3)
        )
    }

    /// Two copies of the SAME wrapped text with COMPLEMENTARY left/right masks — the struck copy
    /// replaces the plain one as the `strike` front sweeps (layering it on top let the
    /// full-strength base bleed through and killed the dimming). The struck presentation is the
    /// plain text with a PRONOUNCED text-color strike, then ONE opacity over the whole thing.
    /// SETTLED rows (the overwhelming majority) render ONE Text — the masked two-copy pair
    /// exists only while a sweep is actually animating (`sweeping`). Pixel-identical when
    /// settled (mask at 0/full ≡ plain/struck text), and it HALVES each row's standing
    /// view-graph footprint — the real-store profiles showed graph size is the perf currency.
    @ViewBuilder
    private var animatedTitle: some View {
        if !sweeping {
            if strike >= 0.999 {
                title(struck: true).opacity(hovering ? 0.62 : 0.45)
            } else {
                title(struck: false)
            }
        } else {
            sweepingTitle
        }
    }

    private var sweepingTitle: some View {
        ZStack(alignment: .topLeading) {
            title(struck: false)
                .mask(
                    GeometryReader { g in
                        Rectangle()
                            .frame(width: g.size.width * max(0, 1 - strike), alignment: .trailing)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                )
            title(struck: true)
                .opacity(hovering ? 0.62 : 0.45) // the entire struck unit dims as one
                .mask(
                    GeometryReader { g in
                        Rectangle()
                            .frame(width: g.size.width * max(0, strike), alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                )
        }
    }

    private func title(struck: Bool) -> some View {
        titleText(struck: struck)
            .font(.system(size: 13))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The row's single wrapped text: "Event · " prefix (accent-grey) + content, inline segments.
    /// Hover tints the CONTENT (not the prefix) to the accent — done rows to the full text color.
    private func titleText(struck: Bool) -> Text {
        // The struck copy keeps FULL text color with a full-color strike — a pronounced line —
        // and the dimming comes from the single .opacity applied to the whole copy above.
        // Selected rows keep the plain text color on hover (see rowContent's wash rule).
        let contentColor = struck ? theme.text : (hovering && !selected ? Theme.accent : theme.text)
        let content = Text(todo.text)
            .strikethrough(struck, color: theme.text)
            .foregroundStyle(contentColor)
        // The web's prefix rule (rowHTML): EVERY source shows its provenance — event titles and
        // note titles ("Daily note · 2026-07-28", "Weekly note · …") alike — except sub-items,
        // the panel's OWN scope note (its title would be redundant inside its own panel), and
        // today's daily note.
        let ownNote = todo.source == "daily"
            && (todo.dailyDate == ownNoteKey || todo.dailyDate == today)
        guard todo.parentLine == nil, !todo.eventTitle.isEmpty, !ownNote else {
            return content
        }
        let prefix = Text("\(todo.eventTitle) · ").foregroundStyle(theme.accentGrey)
        return Text("\(prefix)\(content)")
    }

    private var metaRow: some View {
        let opd = TodoFeed.opDate(todo)
        let overdue = opd < today
        let red = theme.eventBorder("red")
        return HStack(spacing: 8) {
            if todo.done {
                // The web's done meta: a single "✓ <finished rel · time>" in dark green.
                Text("✓ \(todo.doneDate.map { NativeDashPanel.finishedLabel(today, $0) } ?? "done")")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.eventBorder("darkgreen").opacity(0.5))
            } else if let p = todo.priority {
                let bangs = Text(String(repeating: "!", count: p))
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .kerning(-0.5)
                if p >= 4 { // levels 4-5: white on red badge
                    bangs.foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 4).fill(red))
                } else {
                    bangs.foregroundStyle(red)
                }
            }
            if !todo.done, let f = todo.followup {
                Text("↪ follow up \(NativeDashPanel.relDue(today, f))")
                    .font(.system(size: 11, weight: overdue ? .semibold : .medium))
                    .foregroundStyle(overdue ? red : Self.followupTeal)
            } else if !todo.done {
                Text(NativeDashPanel.relDue(today, opd))
                    .font(.system(size: 11, weight: overdue ? .semibold : .regular))
                    .foregroundStyle(overdue ? red : theme.accentGrey)
            }
            ForEach(todo.done ? [] : todo.projects.prefix(2), id: \.self) { proj in
                // Project pill: a slight ACCENT (red) tint — wash + border — so a project reads
                // as belonging to the app's accent system, distinct from grey #tags.
                Text(proj)
                    .font(.system(size: 10))
                    .foregroundStyle(theme.text.opacity(0.8))
                    .padding(.horizontal, 5).padding(.vertical, 0.5)
                    .background(Capsule().fill(Theme.accent.opacity(0.08)))
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
            }
            ForEach(todo.done ? [] : todo.tags.prefix(3), id: \.self) { tag in
                Text("#\(tag)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.accent.opacity(0.85))
            }
            if folded, hiddenSubs > 0 {
                Text("+\(hiddenSubs) sub")
                    .font(.system(size: 10))
                    .foregroundStyle(theme.text.opacity(0.55))
            }
        }
    }
}
