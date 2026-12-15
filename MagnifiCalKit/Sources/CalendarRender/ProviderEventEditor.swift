import CalendarEngine
import CalendarGeometry
import SwiftUI

/// The native provider editor works with a detached draft and commits only on
/// explicit Save. Local annotations and provider event fields remain separate.
public struct ProviderEventEditor: View {
    private let engine: CalendarEngine
    private let boxID: String?
    private let onSaved: ((String) -> Void)?
    private var session: ProviderCalendarSession {
        engine.providerCalendars
    }

    @Environment(\.dismiss) private var dismiss
    @State private var edit: ProviderEventEdit?
    @State private var issue: String?
    @State private var confirmDeletion = false
    @State private var showAccounts = false
    @State private var saving = false
    @State private var savedWarning: String?

    public init(engine: CalendarEngine, boxID: String, onSaved: ((String) -> Void)? = nil) {
        self.engine = engine
        self.boxID = boxID
        self.onSaved = onSaved
    }

    init(engine: CalendarEngine, edit: ProviderEventEdit) {
        self.engine = engine
        boxID = nil
        onSaved = nil
        _edit = State(initialValue: edit)
    }

    public var body: some View {
        Group {
            #if os(macOS)
                VStack(spacing: 0) {
                    content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    HStack {
                        Text(title).font(.headline)
                        Spacer()
                        cancelButton.keyboardShortcut(.cancelAction)
                        saveButton.keyboardShortcut(.defaultAction)
                    }
                    .padding(14)
                }
                .frame(width: 475, height: 510)
            #else
                NavigationStack {
                    content
                        .navigationTitle(title)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { cancelButton }
                            ToolbarItem(placement: .confirmationAction) { saveButton }
                        }
                }
            #endif
        }
        .tint(Theme.accent)
        .interactiveDismissDisabled(saving)
        .task { await load() }
        .onChange(of: session.contextID) { old, _ in
            if old != nil {
                dismiss()
            }
        }
        .onChange(of: session.isBusy) { _, busy in
            if !busy, !saving, edit == nil, let boxID,
               let ready = try? session.editEvent(boxID: boxID) {
                issue = nil
                edit = ready
            }
        }
        .sheet(isPresented: $showAccounts, onDismiss: { Task { await load() } }) {
            ProviderCalendarsView(engine: engine)
        }
        .alert("Delete this event?", isPresented: $confirmDeletion, presenting: edit) { edit in
            Button("Delete", role: .destructive) { save(edit, deleting: true) }
            Button("Cancel", role: .cancel) {}
        } message: { edit in
            Text("This deletes \(edit.draft.isOccurrence ? "only this occurrence" : "the original event") " +
                "from “\(edit.calendar.title)” in \(edit.provider.title). This can’t be undone in MagnifiCal.")
        }
        .alert("Change saved", isPresented: Binding(get: { savedWarning != nil }, set: { _ in })) {
            Button("Done") { dismiss() }
        } message: { Text(savedWarning ?? "") }
    }

    private var title: String {
        boxID == nil ? "New event" : (edit == nil ? "Calendar event" : "Edit original")
    }

    private var cancelButton: some View {
        Button(edit == nil ? "Done" : "Cancel") { dismiss() }.disabled(saving)
    }

    @ViewBuilder private var saveButton: some View {
        if let edit {
            if saving {
                ProgressView().controlSize(.small)
            } else {
                Button("Save") { save(edit) }
                    .disabled(session.isBusy || edit.draft.validationMessage != nil || savedWarning != nil)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let binding = Binding($edit) {
            form(binding)
        } else if let issue {
            Form {
                Section {
                    Label("View only", systemImage: "calendar.badge.exclamationmark").font(.headline)
                    Text(session.unavailableReason ?? issue).fixedSize(horizontal: false, vertical: true)
                    Button("Calendar accounts") { showAccounts = true }
                        .buttonStyle(.bordered)
                }
            }
            .formStyle(.grouped)
        } else {
            ProgressView("Checking access…")
        }
    }

    private func form(_ edit: Binding<ProviderEventEdit>) -> some View {
        let value = edit.wrappedValue
        let zone = DeadlineTZ.calendar(engine.mainTz).timeZone
        return Form {
            Section {
                TextField("Title", text: edit.draft.title)
                TextField("Location", text: edit.draft.location)
                    .disabled(!value.draft.canEditLocation)
                if !value.draft.canEditLocation {
                    Text("Use Outlook to change room details, saved addresses or multiple locations.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("\(value.provider.title) · \(value.calendar.title)")
            } footer: {
                Text(value.accountLabel)
            }
            ProviderDateFields(draft: edit.draft, zone: zone)
            if value.draft.isOccurrence {
                Section { Label("Changes apply only to this occurrence.", systemImage: "repeat") }
            }
            if let warning = value.draft.validationMessage ?? issue {
                Section { Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
            }
            if !value.isNew {
                Section {
                    Button(
                        value.draft.isOccurrence ? "Delete occurrence" : "Delete original event",
                        role: .destructive
                    ) {
                        confirmDeletion = true
                    }
                    .disabled(session.isBusy)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(saving || savedWarning != nil)
    }

    private func load() async {
        guard let boxID, edit == nil else { return }
        issue = nil
        if session.accounts.isEmpty && !session.isBusy {
            await session.refresh()
        }
        do { edit = try session.editEvent(boxID: boxID) }
        catch { issue = error.localizedDescription }
    }

    private func save(_ edit: ProviderEventEdit, deleting: Bool = false) {
        guard !saving else { return }
        saving = true
        issue = nil
        Task {
            defer { saving = false }
            do {
                let savedID = try await session.commit(edit, deleting: deleting)
                if let warning = session.message {
                    savedWarning = warning
                } else {
                    if let savedID {
                        onSaved?(savedID)
                    }
                    dismiss()
                }
            } catch is CancellationError {
                issue = "The active calendar changed. Reopen the event to continue."
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct ProviderDateFields: View {
    @Binding var draft: ProviderEventDraft
    let zone: TimeZone

    var body: some View {
        Section {
            Toggle("All-day", isOn: Binding(get: { draft.allDay }, set: { draft.setAllDay($0, zone: zone) }))
            DatePicker("Starts", selection: start, displayedComponents: fields)
            DatePicker(draft.allDay ? "Through" : "Ends", selection: end, displayedComponents: fields)
        } footer: {
            if !draft.allDay {
                Text(zone.identifier.replacingOccurrences(of: "_", with: " "))
            }
        }
        .environment(\.timeZone, draft.allDay ? .gmt : zone)
        .environment(\.calendar, Calendar(identifier: .gregorian))
    }

    private var fields: DatePickerComponents {
        draft.allDay ? [.date] : [.date, .hourAndMinute]
    }

    private var start: Binding<Date> {
        Binding(get: { draft.start }, set: { value in
            let newStart = draft.allDay ? CalendarEntryDraft.calendar.startOfDay(for: value) : value
            let duration = draft.end.timeIntervalSince(draft.start)
            draft.start = newStart
            draft.end = newStart.addingTimeInterval(duration)
        })
    }

    /// The user picks an inclusive last day. REST requests use an exclusive end.
    private var end: Binding<Date> {
        Binding(get: { draft.allDay ? draft.end.addingTimeInterval(-86400) : draft.end }, set: { value in
            draft.end = draft.allDay ? CalendarEntryDraft.calendar.startOfDay(for: value)
                .addingTimeInterval(86400) : value
        })
    }
}
