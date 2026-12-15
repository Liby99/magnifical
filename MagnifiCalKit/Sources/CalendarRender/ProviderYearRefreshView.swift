import CalendarEngine
import SwiftUI

/// Preview the entire proposed download. A year the user has already visited
/// is still useful as a way to request a complete retry of a calendar.
struct ProviderYearRefreshView: View {
    let engine: CalendarEngine
    let calendar: ProviderCalendar
    @Environment(\.dismiss) private var dismiss
    @State private var year: Int
    @State private var problem: String?
    @State private var request: Task<Void, Never>?

    init(engine: CalendarEngine, calendar: ProviderCalendar) {
        self.engine = engine
        self.calendar = calendar
        _year = State(initialValue: engine.year)
    }

    private var session: ProviderCalendarSession {
        engine.providerCalendars
    }

    private var options: [Int] {
        // Keep the menu short even for a very distant calendar jump.
        let nearby = (engine.systemYear - 20) ... (engine.systemYear + 20)
        return Set(nearby).union([year, engine.year]).sorted()
    }

    var body: some View {
        let plan = session.planRefresh(calendar, around: year)
        Group {
            #if os(macOS)
                VStack(spacing: 0) {
                    form(plan)
                    Divider()
                    HStack {
                        Text("Refresh by year").font(.headline)
                        Spacer()
                        cancel.keyboardShortcut(.cancelAction)
                        apply(plan).keyboardShortcut(.defaultAction)
                    }
                    .padding(14)
                }
                .frame(width: 460, height: problem == nil && plan != nil ? 260 : 360)
            #else
                NavigationStack {
                    form(plan)
                        .navigationTitle("Refresh by year")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { cancel }
                            ToolbarItem(placement: .confirmationAction) { apply(plan) }
                        }
                }
                .presentationDetents([.medium, .large])
            #endif
        }
        .tint(Theme.accent)
        .onDisappear { request?.cancel() }
    }

    private func form(_ plan: ProviderYearRefresh?) -> some View {
        Form {
            Section {
                Picker("Include year", selection: $year) {
                    ForEach(options, id: \.self) { year in
                        Text(String(year)).tag(year)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: year) { problem = nil }
                if let plan {
                    let first = String(plan.years.lowerBound)
                    let last = String(plan.years.upperBound)
                    LabeledContent("Full refresh", value: "\(first) – \(last)")
                }
            } header: {
                Text(calendar.title)
            } footer: {
                Text("MagnifiCal reads every year in this range, including the years around your selection. " +
                    "Your saved events stay visible until the entire refresh succeeds.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if plan == nil {
                Section {
                    Text("This calendar is no longer connected. Reopen Calendar accounts to check access.")
                }
            }
        }
        .formStyle(.grouped)
        .disabled(session.isBusy)
    }

    private var cancel: some View {
        Button("Cancel") {
            request?.cancel()
            dismiss()
        }
    }

    @ViewBuilder private func apply(_ plan: ProviderYearRefresh?) -> some View {
        if session.isBusy {
            ProgressView().controlSize(.small)
        } else {
            Button("Refresh") {
                guard let plan else { return }
                problem = nil
                request = Task {
                    let success = await session.refresh(plan)
                    guard !Task.isCancelled else { return }
                    request = nil
                    if success {
                        dismiss()
                    } else {
                        problem = session.message ?? "Check your connection and try again."
                    }
                }
            }
            .disabled(plan == nil || request != nil)
        }
    }
}
