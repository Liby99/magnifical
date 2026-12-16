import CalendarEngine
import CalendarGeometry
import CalendarRender
import SwiftUI

/// Search and an accessible date picker complement direct navigation on the canvas.
struct MobileSearch: View {
    let engine: CalendarEngine
    let theme: Theme
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var date = Date()
    @State private var matches: [CalendarEngine.SearchHit] = []
    @State private var total = 0
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("Go to date") {
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                            .environment(\.calendar, DeadlineTZ.calendar(engine.mainTz))
                            .environment(\.timeZone, DeadlineTZ.calendar(engine.mainTz).timeZone)
                        Button("Show day") {
                            let c = DeadlineTZ.calendar(engine.mainTz).dateComponents([.year, .month, .day], from: date)
                            if let y = c.year, let month = c.month, let d = c.day {
                                dismiss()
                                engine.jumpToDay(y, month - 1, d)
                            }
                        }
                        .accessibilityIdentifier("go-to-date")
                    }
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    Section("\(matches.count) of \(total) results") {
                        ForEach(matches) { result in
                            Button { dismiss(); open(result.id) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Circle().fill(theme.eventBorder(result.color))
                                        .frame(width: 12, height: 12).padding(.top, 6)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(result.title.isEmpty ? "Untitled" : result.title)
                                            .font(.body.weight(.medium)).foregroundStyle(.primary)
                                        Text(dateLabel(result)).font(.subheadline).foregroundStyle(.secondary)
                                        if !result.context.isEmpty {
                                            Text(result.context).font(.footnote).foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search-result")
                        }
                    }
                }
            }
            .navigationTitle("Find")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Events, notes, tags or dates")
            .autocorrectionDisabled()
            .onAppear { engine.primeSearch() }
            .task(id: query) {
                guard !query.isEmpty else { loading = false; return }
                let text = query
                loading = true
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                let results = await engine.search(text, limit: 100)
                guard !Task.isCancelled, query == text else { return }
                matches = results.hits
                total = results.total
                loading = false
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }

    private func dateLabel(_ hit: CalendarEngine.SearchHit) -> String {
        let day = "\(MONTH_NAMES[hit.month]) \(hit.day), \(hit.year)"
        guard let hour = hit.hour else { return day + " · All day" }
        let minutes = Int((hour * 60).rounded())
        return day + String(format: " · %02d:%02d", minutes / 60, minutes % 60)
    }
}

struct MobileCalendars: View {
    let engine: CalendarEngine
    @Environment(\.dismiss) private var dismiss
    @State private var status: ICloudStatus?
    @State private var creating = false
    @State private var showProviders = false
    @State private var name = ""
    @AppStorage("cc.fpsHUD") private var frameRate = false

    var body: some View {
        let _ = engine.chrome.contentRevision
        NavigationStack {
            List {
                Section("My calendars") {
                    ForEach(engine.calendarMenuRows()) { row in
                        Button {
                            if !row.active {
                                engine.switchCalendar(to: row.id)
                            }
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(row.name).foregroundStyle(.primary)
                                    Text(row.count == 1 ? "1 local item" : "\(row.count) local items")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if row.active {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        .accessibilityAddTraits(row.active ? .isSelected : [])
                    }
                    Button { creating = true } label: { Label("New calendar", systemImage: "plus") }
                }
                CalendarRecoverySection(engine: engine)
                Section("Calendar accounts") {
                    Button { showProviders = true } label: {
                        Label("Manage calendar accounts", systemImage: "person.crop.circle.badge.plus")
                    }
                    .accessibilityIdentifier("provider-accounts")
                    if engine.syncMonitor.externalStoreError {
                        Label("A display copy couldn’t be read or saved. The previous copy is still in use.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("iCloud") {
                    #if DEBUG
                        Text(DebugBuild.label)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("build.identity")
                    #endif
                    LabeledContent("Account", value: statusLabel)
                    NavigationLink {
                        CalendarComparisonView(engine: engine)
                    } label: {
                        Label("Compare devices", systemImage: "laptopcomputer.and.iphone")
                    }
                    .accessibilityIdentifier("compare-calendars")
                    if let message = engine.syncMonitor.syncIssue {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                    if let date = engine.syncMonitor.lastSyncedAt, engine.syncMonitor.cloudEnabled {
                        LabeledContent("Last successful fetch") { Text(date, style: .relative) }
                    }
                    if engine.syncMonitor.cloudEnabled, engine.pendingUploadCount > 0 {
                        LabeledContent("Awaiting upload", value: "\(engine.pendingUploadCount)")
                    }
                    Button {
                        engine.refreshConnectivity()
                        Task { status = await CalendarEngine.iCloudStatus() }
                    } label: {
                        HStack {
                            Label("Refresh calendars", systemImage: "arrow.triangle.2.circlepath")
                            if engine.syncMonitor.isSyncing {
                                Spacer(); ProgressView()
                            }
                        }
                    }
                    .disabled(!engine.syncMonitor.cloudEnabled || engine.syncMonitor.isSyncing)
                }
                Section("Display") {
                    NavigationLink {
                        MobileTimeZonePicker(selection: Binding(get: { engine.mainTz }, set: engine.setDisplayTimeZone),
                                             wallClock: nil)
                    } label: {
                        LabeledContent("Time zone", value: engine.mainTz == CalendarTimezones.autoId
                            ? "Automatic" : engine.mainTz.replacingOccurrences(of: "_", with: " "))
                    }
                    .accessibilityIdentifier("display-zone")
                    Toggle("Frame rate monitor", isOn: $frameRate)
                }
                InvitationOrganizerSection()
            }
            .navigationTitle("Calendars")
            .sheet(isPresented: $showProviders) { ProviderCalendarsView(engine: engine) }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { status = CalendarEngine.isDemoMode ? .localOnly : await CalendarEngine.iCloudStatus() }
            .alert("New calendar", isPresented: $creating) {
                TextField("Calendar name", text: $name)
                Button("Create") {
                    _ = engine.createCalendar(named: name)
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) { name = "" }
            }
        }
    }

    private var statusLabel: String {
        if let message = engine.syncMonitor.accountMessage { return message }
        return switch status {
        case nil: "Checking…"
        case .localOnly: "Local only"
        case .available: "Available"
        case .noAccount: "Signed out"
        case .restricted: "Restricted"
        case .unavailable: "Unavailable"
        case .unknown: "Unknown"
        }
    }
}
