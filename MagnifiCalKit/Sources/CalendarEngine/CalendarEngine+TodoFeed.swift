// Engine access to the native TODO feed (webview retirement phase 1): builds TodoSources straight
// from the store (display-converted, like the webview's todoContexts did via JSON) and caches the
// fully-parsed index per (editGen, noteGen, today) — no serialization, no IPC. The native
// dashboard panels read THIS; dashboardDataJSON stays only for the webview fallback path.

import CalendarGeometry
import Foundation

extension CalendarEngine {
    /// A stamp that changes whenever the todo feed's inputs change (edits or note edits) —
    /// the native panels use it to tell THEIR OWN toggle's echo apart from external changes
    /// (the stay-in-place rule: a self-toggle must not re-sort the visible list).
    public var todoDataStamp: String {
        "\(caches.editGen)|\(caches.noteGen)"
    }

    /// The store as tokenizer inputs. Timed events + deadlines are anchor→view-tz converted (like
    /// the timeline) so the feed's dates match what's drawn; bands are all-day, no conversion.
    func todoSources() -> [TodoSource] {
        feedInputs(today: "", previous: nil).sources
    }

    private func feedInputs(today: String, previous: TodoFeedCache?) -> TodoFeedInput {
        let zone = DeadlineTZ.concrete(mainTz)
        var result = TodoFeedInput(calendar: registry.activeId, zone: zone, today: today, gen: caches.editGen,
                                   noteGen: caches.noteGen, mutation: itemMutation, notes: items.dailyNotes)
        let count = items.events.count + items.bands.count + items.deadlines.count
        result.sources.reserveCapacity(count)
        result.dates.reserveCapacity(count)
        let prior = previous?.input.zone == zone && previous?.input.calendar == registry.activeId ? previous?
            .input : nil
        /// Avoid reformatting every wall date on each edit. A time, zone, or
        /// duration change invalidates this slot even if the item ID is unchanged.
        func dates(_ key: TodoFeedInput.Dates, _ make: () -> (String, String)) -> (String, String) {
            let i = result.dates.count
            result.dates.append(key)
            if let prior, prior.dates.indices.contains(i), key == prior.dates[i] {
                let source = prior.sources[i]
                return (source.start, source.end)
            }
            return make()
        }
        func wall(_ y: Int, _ m0: Int, _ d: Int, _ hour: CGFloat? = nil) -> String {
            var s = String(format: "%04d-%02d-%02d", y, m0 + 1, d)
            if let hour {
                let t = Int((hour * 60).rounded())
                s += String(format: "T%02d:%02d:00", (t / 60) % 24, t % 60)
            }
            return s
        }
        for event in items.events {
            let rf = items.richById[event.id]
            let key = TodoFeedInput.Dates.timed(event.year, event.month, event.day, event.startHour, event.endHour,
                                                event.anchorTz.map(DeadlineTZ.concrete))
            let (start, end) = dates(key) {
                let e = displayEvent(event)
                return (wall(e.year, e.month, e.day, e.startHour), wall(e.year, e.month, e.day, min(e.endHour, 24)))
            }
            result.sources.append(TodoSource(id: event.id, kind: "timed", title: event.title, color: event.color,
                                             tags: rf?.tags ?? [], start: start, end: end,
                                             notes: rf?.notes, occurrenceNotes: rf?.occurrenceNotes))
        }
        for b in items.bands {
            let rf = items.richById[b.id]
            let (start, end) = dates(.band(b.year, b.month, b.startDay, b.endDay)) {
                let last = bandEndYMD(b)
                return (wall(b.year, b.month, b.startDay), wall(last.year, last.month, last.day))
            }
            result.sources.append(TodoSource(id: b.id, kind: "band", title: b.title, color: b.color,
                                             tags: rf?.tags ?? [], start: start, end: end,
                                             notes: rf?.notes, occurrenceNotes: rf?.occurrenceNotes))
        }
        for original in items.deadlines {
            let rf = items.richById[original.id]
            let d = displayDeadline(original)
            result.deadlines.append(d)
            let (start, end) = dates(.deadline(d.year, d.month, d.day, d.hour, d.anchorTz)) {
                let w = wall(d.year, d.month, d.day, d.hour)
                return (w, w)
            }
            result.sources.append(TodoSource(id: d.id, kind: "deadline", title: d.title, color: d.color,
                                             tags: rf?.tags ?? [], start: start, end: end,
                                             notes: rf?.notes, occurrenceNotes: rf?.occurrenceNotes))
        }
        return result
    }

    /// The full parsed feed — event todos + every daily/weekly/monthly note's todos — cached per
    /// (editGen, noteGen, today). This is what the native panels section per view. A cache miss
    /// must stay OFF the frame path: gen-only staleness (an edit or an import/sync burst) serves
    /// the STALE feed and rebuilds ONCE, coalesced shortly after the burst — sync storms can
    /// bump editGen many times in a row, and each inline rebuild (several× slower in debug)
    /// landed as a dropped frame. Only a cold start (no cache — pre-warmed at launch anyway) or
    /// a day rollover builds inline.
    public func todoFeed(today: String) -> [ParsedTodo] {
        if let c = todoFeedCache, c.today == today {
            if c.gen == caches.editGen, c.noteGen == caches.noteGen {
                return c.todos
            }
            scheduleTodoFeedRefresh(today: today)
            return c.todos
        }
        todoFeedWork?.cancel(); todoFeedWork = nil
        return buildTodoFeed(today: today)
    }

    /// Immediate rebuild for a SELF-EDIT (a checkbox toggle the panel itself just made): the
    /// row's visuals must reflect the write on the very next frame. Reuse unchanged
    /// sources and merge the newly parsed rows before publishing both feeds.
    public func todoFeedRefreshNow(today: String) {
        todoFeedWork?.cancel(); todoFeedWork = nil
        if let prior = todoFeedCache, let write = caches.lastNoteWrite,
           prior.gen == caches.editGen, prior.noteGen &+ 1 == caches.noteGen,
           write.generation == caches.noteGen, prior.input.mutation &+ 1 == itemMutation, prior.today == today,
           prior.input.zone == DeadlineTZ.concrete(mainTz), prior.input.calendar == registry.activeId,
           let next = prior.replacingNote(write.change, in: items) {
            publishFeed(next)
            return
        }
        _ = buildTodoFeed(today: today)
    }

    /// One rebuild, shortly after the last edit of a burst. The build itself runs on a BACKGROUND
    /// queue: the full-database tokenize is ~30ms release / >100ms debug, and running it on main
    /// (as this used to) landed as a visible hitch right after typing stopped or a sync burst
    /// settled. wake() on publish so the settled frame re-reads the fresh caches.
    private func scheduleTodoFeedRefresh(today: String) {
        guard todoFeedWork == nil else { return } // later edits ride the same window
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.todoFeedWork = nil
            self.rebuildFeedsInBackground(today: today)
        }
        todoFeedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// Launch prewarm: build the todo + proj feeds off-thread so the first ⌘B / month entry finds
    /// warm caches instead of paying the cold parse inline, inside its zoom tween.
    public func prewarmFeeds(today: String) {
        guard todoFeedCache == nil else { return }
        rebuildFeedsInBackground(today: today)
    }

    /// SERIAL build queue: overlapping rebuilds (edit bursts racing a slow build) publish in
    /// submission order, so a newer snapshot can never be overwritten by an older one landing late.
    private static let feedBuildQ = DispatchQueue(label: "cc.dash.feedBuild", qos: .userInitiated)

    /// A delayed build must not overwrite a newer synchronous edit, a different
    /// calendar, or a day rollover. Identity guards even an unchanged generation.
    func rebuildFeedsInBackground(today: String) {
        let prior = todoFeedCache
        let input = feedInputs(today: today, previous: prior)
        Self.feedBuildQ.async { [weak self] in
            let next = TodoFeedCache(input: input, previous: prior)
            DispatchQueue.main.async {
                guard let self, self.registry.activeId == input.calendar, self.todoFeedCache === prior else { return }
                guard self.caches.editGen == input.gen, self.caches.noteGen == input.noteGen else {
                    self.scheduleTodoFeedRefresh(today: today)
                    return
                }
                self.publishFeed(next)
                self.wake()
            }
        }
    }

    private func publishFeed(_ next: TodoFeedCache) {
        todoFeedCache = next
        // Rows and project membership must always describe the same edit.
        projFeedCache = (next.gen, next.noteGen, next.today, next.projects)
    }

    @discardableResult
    private func buildTodoFeed(today: String) -> [ParsedTodo] {
        let input = feedInputs(today: today, previous: todoFeedCache)
        let next = TodoFeedCache(input: input, previous: todoFeedCache)
        publishFeed(next)
        return next.todos
    }

    /// The pure full-feed build (event todos + every daily/weekly/monthly note's todos) — a
    /// static over value snapshots, so the background rebuild can run it off the engine.
    /// `nonisolated`: the engine class is @MainActor, but this touches no engine state and runs
    /// on feedBuildQ (the isolation warning was a future Swift-6 error).
    nonisolated static func buildFeedPure(sources: [TodoSource], dailyNotes: [String: String],
                                          today: String) -> [ParsedTodo] {
        var todos = TodoIndex.indexTodos(sources, today: today)
        for (key, text) in dailyNotes.sorted(by: { $0.key < $1.key }) {
            todos.append(contentsOf: parseFeedNote(key: key, text: text, today: today))
        }
        return todos
    }

    nonisolated static func parseFeedNote(key: String, text: String, today: String) -> [ParsedTodo] {
        if key.hasPrefix("week:") {
            let sun = String(key.dropFirst(5))
            return scopeNoteTodos(key: key, anchor: sun, end: TodoIndex.addDuration(sun, 6, "d"),
                                  title: "Weekly note · \(sun)", text: text, today: today)
        }
        if key.hasPrefix("month:") {
            let ym = String(key.dropFirst(6))
            return scopeNoteTodos(key: key, anchor: "\(ym)-01", end: Self.monthEndIso(ym),
                                  title: "Monthly note · \(ym)", text: text, today: today)
        }
        return TodoIndex.parseDailyNoteTodos(date: key, notes: text, today: today)
    }

    /// A scope note's todos join the index like daily-note lines do — parsed against the range
    /// START (relative `due:` tokens resolve inside the range) then re-anchored: the soft-link key
    /// stays the storage key (toggling rewrites the right note), and undated items default their
    /// due to the range END ("finish within the week/month"). Mirrors dashboard.ts scopeNoteTodos.
    private nonisolated static func scopeNoteTodos(key: String, anchor: String, end: String, title: String,
                                                   text: String, today: String) -> [ParsedTodo] {
        TodoIndex.parseDailyNoteTodos(date: anchor, notes: text, today: today).map { t in
            var t = t
            t.dailyDate = key
            t.eventTitle = title
            if t.dueSource != "line" {
                t.due = end
            }
            return t
        }
    }

    /// "YYYY-MM" → its last day's ISO date.
    public nonisolated static func monthEndIso(_ ym: String) -> String {
        let p = ym.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2 else { return ym }
        return String(format: "%04d-%02d-%02d", p[0], p[1], daysInMonth(p[0], p[1] - 1))
    }
}
