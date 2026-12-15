// Calendar forms hold on to their initial values for conflict detection.
// No calendar writes happen until Save.
import CalendarEngine
import CalendarGeometry
import CalendarRender
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var calendarHasDivision = false
    @Entry var calendarTabletopHeight: CGFloat?
}

/// Put editors on the page with the details. Keep one presentation through
/// folding, so SwiftUI can move a live form without reconstructing its draft.
private struct CalendarEditorPlacement: ViewModifier {
    @Environment(\.calendarHasDivision) private var hasDivision
    @Environment(\.calendarTabletopHeight) private var tabletopHeight

    func body(content: Content) -> some View {
        #if compiler(>=6.4)
            if #available(iOS 27.1, *) {
                // The system lifts the active field above the software
                // keyboard. With it closed, the form fits below the fold.
                content.presentationPlacement(hasDivision ? .trailing : .automatic)
                    .presentationDetents([tabletopHeight.map { .height(max(1, $0 - 8)) } ?? .large])
            } else {
                content
            }
        #else
            content
        #endif
    }
}

struct MobileEntryEditor: View {
    let engine: CalendarEngine
    let original: CalendarEntryDraft
    var onSave: (String) -> Void
    @State private var draft: CalendarEntryDraft
    @State private var error: String?
    @State private var discarding = false
    @State private var importing = false
    @State private var choosingZone = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: Bool

    init(engine: CalendarEngine, entry: CalendarEntryDraft, onSave: @escaping (String) -> Void) {
        self.engine = engine
        original = entry
        self.onSave = onSave
        _draft = State(initialValue: entry)
    }

    private var title: String {
        if original.source == nil {
            return "New " + draft.kind.rawValue.lowercased()
        }
        return original.recurrence == nil ? "Edit " + draft.kind.rawValue.lowercased() : "Edit series"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if original.source == nil {
                        Picker("Type", selection: $draft.kind) {
                            ForEach(CalendarEntryDraft.Kind.allCases, id: \.self) { kind in
                                Text(kind.rawValue).tag(kind)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: draft.kind) { _, kind in
                            if kind == .timed,
                               draft.end <= draft.start || draft.end.timeIntervalSince(draft.start) > 86400 {
                                draft.end = draft.start.addingTimeInterval(3600)
                            }
                            if kind == .band {
                                draft.end = draft.start
                            }
                        }
                    }
                    TextField("Title", text: $draft.title, axis: .vertical)
                        .lineLimit(1 ... 4)
                        .font(.headline)
                        .focused($focus)
                        .accessibilityIdentifier("entry-title")
                    colorPicker
                } footer: {
                    if original.recurrence != nil {
                        Text("Changes apply to the whole series. Dates refer to the first occurrence.")
                    }
                }
                when
                if draft.kind != .deadline {
                    repeatSection
                }
                Section("Notes") {
                    MobileNoteField(engine: engine, text: $draft.notes, importing: $importing)
                }
                if let message = draft.validationMessage, !draft.title.isEmpty {
                    Section { Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == original {
                            dismiss()
                        } else {
                            discarding = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft.validationMessage != nil || importing)
                        .accessibilityIdentifier("entry-save")
                }
            }
            .onAppear {
                if original.source == nil, draft.title.isEmpty {
                    focus = true
                }
            }
            .navigationDestination(isPresented: $choosingZone) {
                MobileTimeZonePicker(selection: $draft.zone, wallClock: draft.start)
            }
            .alert("Discard this draft?", isPresented: $discarding) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .alert("Couldn’t save", isPresented: .init(get: { error != nil }, set: {
                if !$0 {
                    error = nil
                }
            })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .interactiveDismissDisabled(draft != original || importing)
        .modifier(CalendarEditorPlacement())
        .environment(\.timeZone, .gmt)
        .environment(\.calendar, CalendarEntryDraft.calendar)
    }

    private var colorPicker: some View {
        HStack(spacing: 0) {
            ForEach(["blue", "green", "yellow", "red", "purple"], id: \.self) { name in
                Button {
                    draft.color = name
                } label: {
                    ZStack {
                        let color = Theme(dark: scheme == .dark).eventBorder(name)
                        Circle().fill(color).frame(width: 24, height: 24)
                        if draft.color == name {
                            Circle().strokeBorder(color, lineWidth: 2).frame(width: 34, height: 34)
                            Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.black.opacity(0.8))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name.capitalized)
                .accessibilityAddTraits(draft.color == name ? .isSelected : [])
            }
        }
    }

    private var when: some View {
        Section {
            let start = Binding(get: { draft.start }, set: { new in
                let duration = max(0, draft.end.timeIntervalSince(draft.start))
                draft.start = new
                draft.end = new.addingTimeInterval(duration)
            })
            if draft.kind == .band {
                DatePicker("First day", selection: start, displayedComponents: .date)
                DatePicker(
                    "Last day",
                    selection: $draft.end,
                    in: CalendarEntryDraft.calendar.startOfDay(for: draft.start)...,
                    displayedComponents: .date
                )
                Picker("Lane", selection: $draft.track) {
                    ForEach(0 ..< 4, id: \.self) { index in
                        let month = CalendarEntryDraft.calendar.component(.month, from: draft.start) - 1
                        let name = engine.items.trackNames[month][index]
                        Text(name.isEmpty ? "Lane \(index + 1)" : name).tag(index)
                    }
                }
            } else {
                DatePicker(draft.kind == .deadline ? "Due" : "Starts", selection: start)
                if draft.kind == .timed {
                    DatePicker("Ends", selection: $draft.end)
                }
                Button {
                    // End title editing before navigation can remember it as the first responder.
                    focus = false
                    choosingZone = true
                } label: {
                    HStack {
                        LabeledContent("Time zone", value: draft.zone.replacingOccurrences(of: "_", with: " "))
                        Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("entry-zone")
            }
        } footer: {
            if draft.kind == .band {
                Text("The last day is included.")
            } else if let preview = calendarTime {
                Text(preview)
                    .accessibilityIdentifier("entry-local-time")
            }
        }
    }

    private var calendarTime: String? {
        let view = engine.mainTz
        guard DeadlineTZ.iana(draft.zone) != DeadlineTZ.iana(view),
              let start = DeadlineTZ.resolvedInstant(draft.start, in: draft.zone) else { return nil }
        let calendar = DeadlineTZ.calendar(view)
        var full = Date.FormatStyle(date: .abbreviated, time: .shortened)
        full.calendar = calendar
        full.timeZone = calendar.timeZone
        var result = start.formatted(full)
        if draft.kind == .timed, let end = DeadlineTZ.resolvedInstant(draft.end, in: draft.zone) {
            var endStyle = Date.FormatStyle(date: calendar.isDate(start, inSameDayAs: end) ? .omitted : .abbreviated,
                                            time: .shortened)
            endStyle.calendar = calendar
            endStyle.timeZone = calendar.timeZone
            result += " – " + end.formatted(endStyle)
        }
        return "On your calendar, \(result) (\(DeadlineTZ.shortLabel(view, at: start)))."
    }

    private var repeatSection: some View {
        Section {
            Picker("Repeat", selection: Binding(get: { draft.recurrence?.kind ?? "none" }, set: { kind in
                let old = draft.recurrence
                draft.recurrence = kind == "none" ? nil : Repeat(kind: kind, n: 1, until: old?.until,
                                                                 days: kind == "weekdays" ? [1, 2, 3, 4, 5] : nil,
                                                                 exdates: old?.exdates)
            })) {
                Text("Never").tag("none")
                Text("Daily").tag("daily")
                Text("Weekly").tag("weekly")
                Text("Selected weekdays").tag("weekdays")
                Text("Yearly").tag("yearly")
            }
            .accessibilityIdentifier("entry-repeat")
            if let rule = draft.recurrence {
                if rule.kind == "weekdays" {
                    ForEach(0 ..< 7, id: \.self) { i in
                        Toggle(
                            WD_LONG[i],
                            isOn: Binding(get: { draft.recurrence?.days?.contains(i) ?? false }, set: { on in
                                var selected = Set(draft.recurrence?.days ?? [])
                                if on {
                                    selected.insert(i)
                                } else {
                                    selected.remove(i)
                                }
                                draft.recurrence?.days = selected.sorted()
                            })
                        )
                    }
                } else if ["weekly", "yearly"].contains(rule.kind) {
                    let count = rule.n ?? 1
                    let unit = rule.kind == "weekly" ? "week" : "year"
                    Stepper("Every \(count) \(unit)\(count == 1 ? "" : "s")", value: Binding(
                        get: { draft.recurrence?.n ?? 1 }, set: { draft.recurrence?.n = $0 }
                    ), in: 1 ... max(52, count))
                }
                Toggle("End repeat", isOn: Binding(get: { draft.recurrence?.until != nil }, set: { value in
                    let until = value ? draft.startISO : nil
                    draft.recurrence?.until = until
                }))
                if rule.until != nil {
                    DatePicker("Repeat through", selection: Binding(get: {
                        let parts = (draft.recurrence?.until ?? "").split(separator: "-").compactMap { Int($0) }
                        return parts.count == 3 ? DeadlineTZ.instant(parts[0], parts[1] - 1, parts[2], 0) : draft.start
                    }, set: { date in
                        let c = CalendarEntryDraft.calendar.dateComponents([.year, .month, .day], from: date)
                        draft.recurrence?.until = String(
                            format: "%04d-%02d-%02d",
                            c.year ?? 0,
                            c.month ?? 1,
                            c.day ?? 1
                        )
                    }), in: CalendarEntryDraft.calendar.startOfDay(for: draft.start)..., displayedComponents: .date)
                }
            }
        }
    }

    private func save() {
        do {
            let id = try engine.saveEntry(draft, original: original)
            dismiss()
            onSave(id)
        } catch { self.error = error.localizedDescription }
    }
}

struct MobileTimeZonePicker: View {
    @Binding var selection: String
    let wallClock: Date?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searching = false
    @State private var choices: [CalendarTimezones.Zone] = []

    private var matches: [CalendarTimezones.Zone] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return choices }
        return choices.filter {
            $0.label.localizedStandardContains(term) || $0.id.localizedStandardContains(term)
        }
    }

    var body: some View {
        let zones = matches
        List {
            Section {
                ForEach(zones) { zone in
                    Button {
                        searching = false
                        selection = zone.id
                        dismiss()
                    } label: {
                        HStack {
                            Text(zone.label).foregroundStyle(.primary)
                            Spacer()
                            if selection == zone.id {
                                Image(systemName: "checkmark")
                            }
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("zone-" + zone.id)
                    .accessibilityAddTraits(selection == zone.id ? .isSelected : [])
                }
            } header: {
                if query.isEmpty {
                    Text(wallClock == nil
                        ? "The calendar shows times in this zone. Saved events keep their original time zones."
                        : "Changing the time zone keeps the dates and clock times you entered.")
                        .textCase(nil)
                }
            }
        }
        .overlay {
            if zones.isEmpty, !choices.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .navigationTitle("Time zone")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "City or time zone")
        .autocorrectionDisabled()
        .task {
            choices = CalendarTimezones.choices(forWallClock: wallClock, including: selection)
        }
    }
}

struct MobileNoteField: View {
    let engine: CalendarEngine
    @Binding var text: String
    @Binding var importing: Bool
    @State private var picker = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .focused($focused)
            .frame(minHeight: 134)
            .font(.body)
            .accessibilityLabel("Notes")
            .accessibilityIdentifier("note-text")
        // Keep the actions on a single line when they fit. In a narrow window or
        // with large text, give each label a row instead of wrapping it mid-word.
        ViewThatFits(in: .horizontal) {
            HStack {
                addTask
                Spacer()
                attachment
            }
            VStack(alignment: .leading, spacing: 8) {
                addTask
                attachment
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .fileImporter(isPresented: $picker, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                importing = true
                Task {
                    defer { importing = false }
                    do {
                        let data = try await Task.detached(priority: .userInitiated) {
                            let access = url.startAccessingSecurityScopedResource()
                            defer {
                                if access {
                                    url.stopAccessingSecurityScopedResource()
                                }
                            }
                            if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                               size > AttachmentStore.maxBytes {
                                throw AttachmentError.tooLarge(bytes: size)
                            }
                            return try Data(contentsOf: url, options: .mappedIfSafe)
                        }.value
                        let token = try engine.attachments.importData(data, suggestedName: url.lastPathComponent)
                        append(token.markdown + "\n")
                    } catch { problem = error.localizedDescription }
                }
            } catch { problem = error.localizedDescription }
        }
        .alert("Couldn’t attach file", isPresented: .init(get: { problem != nil }, set: {
            if !$0 {
                problem = nil
            }
        })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private var addTask: some View {
        Button {
            append("- [ ] ")
            focused = true
        } label: {
            Label("To-do", systemImage: "checklist")
                .fixedSize()
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    private var attachment: some View {
        HStack {
            if importing {
                ProgressView()
            }
            Button { picker = true } label: {
                Label("Attach", systemImage: "paperclip")
                    .fixedSize()
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(importing)
        }
    }

    private func append(_ line: String) {
        text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + line
    }
}

struct MobileScopeNote: Identifiable {
    let draft: CalendarNoteDraft
    let title: String
    var id: String {
        draft.id
    }

    var text: String {
        draft.text
    }
}

struct MobileNoteEditor: View {
    let engine: CalendarEngine
    let note: MobileScopeNote
    @State private var value: String
    @State private var error: String?
    @State private var discarding = false
    @State private var importing = false
    @Environment(\.dismiss) private var dismiss

    init(engine: CalendarEngine, note: MobileScopeNote) {
        self.engine = engine
        self.note = note
        _value = State(initialValue: note.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { MobileNoteField(engine: engine, text: $value, importing: $importing) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(note.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if value == note.text {
                            dismiss()
                        } else {
                            discarding = true
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try engine.saveNote(note.draft, text: value)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                    .disabled(importing)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("note-save")
                }
            }
            .alert("Discard this note?", isPresented: $discarding) {
                Button("Discard changes", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .alert("Couldn’t save note", isPresented: .init(get: { error != nil }, set: {
                if !$0 {
                    error = nil
                }
            })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .interactiveDismissDisabled(value != note.text || importing)
        .modifier(CalendarEditorPlacement())
    }
}
