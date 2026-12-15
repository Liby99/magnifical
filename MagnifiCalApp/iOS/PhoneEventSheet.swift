// A selected occurrence displays its own date. Editing a series uses the base
// record and deletion offers the same occurrence scopes as the Mac.
import CalendarEngine
import CalendarGeometry
import CalendarRender
import SwiftUI

struct PhoneEventSheet: View {
    let engine: CalendarEngine
    let boxId: String
    let theme: Theme
    let onSaved: (String) -> Void
    var closeInline: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var editing: CalendarEntryDraft?
    @State private var removing: CalendarEntryDraft?
    @State private var problem: String?
    @State private var hasSaved = false
    @State private var providerEditor = false
    @State private var inviting = false
    @State private var occurrenceOnly = false
    @State private var editingNote: MobileScopeNote?

    var body: some View {
        let _ = engine.noteEdits.gen
        let _ = engine.chrome.contentRevision
        let local = engine.entryDraft(for: boxId)
        let d = details(local: local)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // ── Header: color dot, kind, title ──
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle().fill(theme.eventBorder(d.color)).frame(width: 10, height: 10)
                        Text(d.kind.uppercased())
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .kerning(0.8)
                        Spacer()
                        if let local {
                            Button(local.recurrence == nil ? "Edit" : "Edit series") { editing = local }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("entry-edit")
                        }
                        if d.canEditOriginal {
                            Button("Edit original") { providerEditor = true }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("edit-original")
                        }
                        Button("Done", systemImage: "checkmark") { closeDetails() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("entry-done")
                    }
                    Text(d.title.isEmpty ? "(untitled)" : d.title)
                        .font(.title3.weight(.semibold))
                        .textSelection(.enabled)
                }

                // ── When / repeat / provenance rows ──
                VStack(alignment: .leading, spacing: 6) {
                    row(icon: "calendar", d.when)
                    if let t = d.time {
                        row(icon: "clock", t)
                    }
                    if let a = d.anchorLabel {
                        row(icon: "globe", a)
                            .accessibilityIdentifier("event-source-clock")
                    }
                    if let r = d.repeatText {
                        row(icon: "repeat", r)
                    }
                    if let location = d.location, !location.isEmpty {
                        row(icon: "mappin.and.ellipse", location)
                            .accessibilityIdentifier("entry-location")
                    }
                    if let p = d.provenance {
                        row(icon: d.provenanceIcon, p)
                    }
                    if d.displayCopy, !d.canEditOriginal {
                        HStack(spacing: 12) {
                            row(icon: "lock", "View only")
                                .accessibilityIdentifier("entry-view-only")
                            if engine.isProviderEvent(boxId) {
                                Button("Check access") { providerEditor = true }
                                    .frame(minHeight: 44)
                                    .accessibilityIdentifier("entry-check-access")
                            }
                        }
                    }
                }
                .textSelection(.enabled)

                // ── Tags ──
                if !d.tags.isEmpty {
                    FlowChips(tags: d.tags, fill: theme.eventFill(d.color))
                }

                // ── Notes: native, selectable markdown ──
                if let local {
                    let repeating = local.recurrence != nil
                    if let draft = engine.itemNoteDraft(for: boxId, occurrence: repeating && occurrenceOnly) {
                        if repeating {
                            Divider()
                            Picker("Note scope", selection: $occurrenceOnly) {
                                Text("Series notes").tag(false)
                                Text("This occurrence").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("note-scope")
                            Button {
                                editingNote = MobileScopeNote(draft: draft, title: occurrenceOnly
                                    ? "Occurrence note" : "Series notes")
                            } label: {
                                Label(
                                    draft.text.isEmpty ? "Write a note" : "Edit note",
                                    systemImage: "square.and.pencil"
                                )
                                .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("edit-item-note")
                        } else if !draft.text.isEmpty {
                            Divider()
                        }
                        if !draft.text.isEmpty {
                            PhoneMarkdown(note: draft, engine: engine, accent: theme.eventBorder(d.color), theme: theme)
                        }
                    }
                } else if !d.notes.isEmpty {
                    Divider()
                    PhoneMarkdown(text: ManagedNote.flattenManaged(d.notes), accent: theme.eventBorder(d.color),
                                  theme: theme, attachments: engine.attachments)
                }
                if let local {
                    Divider()
                    Button { inviting = true } label: {
                        Label("Invite guests", systemImage: "envelope")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("invite-guests")
                    Button(role: .destructive) { removing = local } label: {
                        Label("Delete", systemImage: "trash")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("entry-delete")
                    .confirmationDialog("Delete “" + d.title + "”?", isPresented: .init(
                        get: { removing != nil }, set: {
                            if !$0 {
                                removing = nil
                            }
                        }
                    ), titleVisibility: .visible, presenting: removing) { entry in
                        let target = engine.deleteTarget(for: boxId)
                        if target.recurring {
                            Button("Only this occurrence", role: .destructive) {
                                remove(entry) { engine.deleteOccurrence(target.id, target.occKey) }
                            }
                            if !target.atBase {
                                Button("This and future occurrences", role: .destructive) {
                                    remove(entry) { engine.deleteFuture(target.id, target.occKey) }
                                }
                            }
                        }
                        Button(target.recurring ? "Delete entire series" : "Delete event", role: .destructive) {
                            remove(entry) { engine.remove(target.id) }
                        }
                        Button("Cancel", role: .cancel) {}
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $editingNote) { note in
            MobileNoteEditor(engine: engine, note: note)
        }
        .sheet(isPresented: $inviting) {
            InvitationComposer(engine: engine, boxID: boxId)
        }
        .sheet(isPresented: $providerEditor, onDismiss: {
            if hasSaved || !engine.itemExists(sourceId(of: boxId)) {
                closeDetails()
            }
        }) {
            ProviderEventEditor(engine: engine, boxID: sourceId(of: boxId), onSaved: saved)
        }
        .sheet(item: $editing, onDismiss: {
            if hasSaved {
                closeDetails()
            }
        }) { original in
            MobileEntryEditor(engine: engine, entry: original, onSave: saved)
        }
        .alert("Couldn’t delete", isPresented: .init(get: { problem != nil }, set: {
            if !$0 {
                problem = nil
            }
        })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
        .presentationDetents([.medium, .large]) // large: long notes get the full screen
        .presentationDragIndicator(.visible)
        // Keep the (lifted) calendar behind the medium sheet live — the selected event stays
        // visible and highlighted up top, and taps there still work.
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }

    private func closeDetails() {
        if let closeInline {
            closeInline()
        } else {
            dismiss()
        }
    }

    private func saved(_ id: String) {
        hasSaved = true
        onSaved(id)
    }

    private func remove(_ entry: CalendarEntryDraft, action: () -> Void) {
        guard engine.entryDraft(for: boxId) == entry else {
            problem = "The item changed. Reopen it to review the latest version."
            return
        }
        engine.undoableEdit(action)
        engine.flushPendingEdits()
        closeDetails()
    }

    private func row(icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // ── Data ─────────────────────────────────────────────────────────────────────────

    private struct Details {
        var kind = "Event"
        var title = ""
        var when = ""
        var time: String?
        var anchorLabel: String?
        var repeatText: String?
        var provenance: String?
        var location: String?
        var displayCopy = false
        var canEditOriginal = false
        var provenanceIcon = "square.and.arrow.down"
        var color = "red"
        var notes = ""
        var tags: [String] = []
    }

    private func details(local: CalendarEntryDraft?) -> Details {
        var d = Details()
        let src = sourceId(of: boxId)
        d.notes = engine.notes(src)
        d.tags = engine.richTags(src)
        d.repeatText = engine.repeatRule(src).map(describeRepeat)
        if let e = engine.viewEvents().first(where: { $0.id == boxId }) {
            d.kind = "Event"
            d.title = e.title; d.color = e.color
            d.when = fullDate(e.year, e.month, e.day)
            d.time = fmtHourRange(e.startHour, e.endHour)
            d.anchorLabel = sourceClock(local, displayed: YMD(e.year, e.month, e.day))
                ?? anchorRangeLabel(e, mainTz: engine.mainTz)
        } else if let b = engine.viewBands().first(where: { $0.id == boxId }) {
            let range = engine.bandOccurrenceRange(boxId)
            let start = range?.start ?? YMD(b.year, b.month, b.startDay)
            let end = range?.end ?? engine.bandEndYMD(b)
            d.kind = start == end ? "All-day" : "Multi-day"
            d.title = b.title; d.color = b.color
            d.when = fullDate(start.year, start.month, start.day)
            if start != end {
                d.when += " – " + fullDate(end.year, end.month, end.day)
            }
        } else if let dl = engine.viewDeadlines().first(where: { $0.id == boxId }) {
            d.kind = "Deadline"
            d.title = dl.title; d.color = dl.color
            d.when = fullDate(dl.year, dl.month, dl.day)
            let minutes = Int((dl.hour * 60).rounded())
            d.time = String(format: "due %02d:%02d", minutes / 60, minutes % 60)
            d.anchorLabel = sourceClock(local, displayed: YMD(dl.year, dl.month, dl.day))
        }
        if let copy = engine.externalEvent(for: src) {
            let event = copy.event
            d.displayCopy = true
            d.title = event.title
            d.color = event.color
            d.location = event.location
            d.provenance = copy.calendar.title
            if engine.isProviderEvent(src) {
                if let provider = engine.importedProvenance(src)?.label, provider != copy.calendar.title {
                    d.provenance = provider + " · " + copy.calendar.title
                }
                d.canEditOriginal = engine.providerCalendars.canEditEvent(boxID: src)
            }

            // Use the complete occurrence, even if the selected segment starts in January.
            var clock = DeadlineTZ.calendar(engine.mainTz)
            if event.allDay {
                clock.timeZone = .gmt
            }
            func day(_ date: Date) -> String {
                let c = clock.dateComponents([.year, .month, .day], from: date)
                guard let y = c.year, let m = c.month, let day = c.day else { return "" }
                return fullDate(y, m - 1, day)
            }
            let last = event.allDay ? event.end.addingTimeInterval(-1) : event.end
            let oneDay = clock.isDate(event.start, inSameDayAs: last)
            d.kind = event.allDay ? (oneDay ? "All-day" : "Multi-day") : "Event"
            d.when = day(event.start)
            if !oneDay {
                d.when += " – " + day(last)
            }
            if !event.allDay {
                func time(_ date: Date) -> String {
                    String(
                        format: "%02d:%02d",
                        clock.component(.hour, from: date),
                        clock.component(.minute, from: date)
                    )
                }
                d.time = time(event.start) + " – " + time(event.end)
            }
            return d
        }
        // Provenance from the display badges (imported / AI-created / recurrence ghost).
        let badges = engine.viewEventBadges()[boxId] ?? engine.viewBandBadges()[boxId] ?? []
        if badges.contains(.imported) {
            d.provenance = engine.importedProvenance(boxId)?.label ?? "External calendar"
            d.provenanceIcon = "square.and.arrow.down"
        } else if badges.contains(.ai) {
            d.provenance = "Created by the AI assistant"
            d.provenanceIcon = "sparkles"
        }
        return d
    }

    /// A Tokyo morning can be yesterday evening on the displayed calendar. Use the actual
    /// source fields so the repeated hour in a fall-back transition stays unambiguous.
    private func sourceClock(_ draft: CalendarEntryDraft?, displayed: YMD) -> String? {
        guard let draft, DeadlineTZ.iana(draft.zone) != DeadlineTZ.iana(engine.mainTz),
              let day = engine.occurrenceStart(of: boxId) else { return nil }
        let cal = CalendarEntryDraft.calendar
        let base = DeadlineTZ.instant(day.year, day.month, day.day, 0)
        let start = base.addingTimeInterval(draft.start.timeIntervalSince(cal.startOfDay(for: draft.start)))
        func label(_ date: Date, includeDay: Bool) -> String {
            let style = Date.FormatStyle(date: includeDay ? .abbreviated : .omitted, time: .shortened,
                                         calendar: cal, timeZone: .gmt)
            return date.formatted(style)
        }
        var text = label(start, includeDay: day != displayed)
        if draft.kind == .timed {
            let end = start.addingTimeInterval(draft.end.timeIntervalSince(draft.start))
            text += " – " + label(end, includeDay: !cal.isDate(start, inSameDayAs: end))
        }
        return text + " · " + draft.zone.replacingOccurrences(of: "_", with: " ")
    }

    private func fullDate(_ y: Int, _ m: Int, _ day: Int) -> String {
        let instant = DeadlineTZ.instant(y, m, day, 0)
        var style = Date.FormatStyle().year().month(.wide).day().weekday(.wide)
        style.timeZone = .gmt
        return instant.formatted(style)
    }

    /// Human description of a Repeat rule ("Repeats weekly until Sep 30, 2026").
    private func describeRepeat(_ r: Repeat) -> String {
        let n = r.n ?? 1
        var s: String
        switch r.kind {
        case "daily": s = n == 1 ? "Repeats daily" : "Repeats every \(n) days"
        case "weekly": s = n == 1 ? "Repeats weekly" : "Repeats every \(n) weeks"
        case "weekdays":
            let names = (r.days ?? []).filter { WD_LONG.indices.contains($0) }.sorted()
                .map { String(WD_LONG[$0].prefix(3)) }
            s = names.isEmpty ? "Repeats on weekdays" : "Repeats \(names.joined(separator: ", "))"
        case "yearly": s = n == 1 ? "Repeats yearly" : "Repeats every \(n) years"
        default: s = "Repeats \(r.kind)"
        }
        if let u = r.until, let pretty = prettyISO(u) {
            s += " until \(pretty)"
        }
        return s
    }

    /// "2026-09-30" → "Sep 30, 2026".
    private func prettyISO(_ iso: String) -> String? {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1 ... 12).contains(parts[1]) else { return nil }
        return "\(MONTH_LONG[parts[1] - 1].prefix(3)) \(parts[2]), \(parts[0])"
    }
}

/// Tag chips in a simple wrapping row.
private struct FlowChips: View {
    let tags: [String]
    let fill: Color

    var body: some View {
        // A plain HStack wraps poorly, but tag counts are small; a grid keeps rows tidy.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), alignment: .leading)],
                  alignment: .leading, spacing: 6) {
            ForEach(tags, id: \.self) { t in
                Text("#\(t)")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(fill))
                    .textSelection(.enabled)
            }
        }
    }
}
