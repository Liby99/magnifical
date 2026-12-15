import CalendarEngine
import SwiftUI

/// A side-by-side check for two devices. No report is saved, sent or logged.
public struct CalendarComparisonView: View {
    private let engine: CalendarEngine
    @Environment(\.dismiss) private var dismiss
    @State private var report: CalendarComparison?
    @State private var failed = false
    @State private var retry = 0

    public init(engine: CalendarEngine) {
        self.engine = engine
    }

    public var body: some View {
        let revision = [engine.chrome.contentRevision, engine.noteEdits.gen, retry]
        Group {
            #if os(macOS)
                VStack(spacing: 0) {
                    HStack {
                        Label("Compare devices", systemImage: "laptopcomputer.and.iphone")
                            .font(.headline)
                        Spacer()
                        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    }
                    .padding()
                    Divider()
                    contents
                }
                .frame(width: 510, height: 566)
            #else
                contents
                    .navigationTitle("Compare devices")
                    .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .task(id: revision) {
            report = nil
            failed = false
            do {
                let value = try await engine.calendarComparison()
                try Task.checkCancellation()
                report = value
            } catch is CancellationError {
                // A fresh comparison replaces this one on a calendar switch or an inbound edit.
            } catch {
                failed = true
            }
        }
    }

    private var contents: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(engine.activeCalendarName).font(.headline)
                    if let report {
                        Text(report.code).font(.title2.monospaced().weight(.medium))
                            .textSelection(.enabled)
                            .accessibilityLabel("Comparison code")
                            .accessibilityValue(report.code)
                            .accessibilityIdentifier("calendar-comparison-code")
                    } else if failed {
                        Text("Couldn’t compare the saved data.")
                        Button("Try again") { retry += 1 }
                    } else {
                        ProgressView("Checking saved data…")
                    }
                    Text(
                        "Open this calendar on both devices and compare the codes. If they differ, check the groups below."
                    )
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                .padding(.vertical, 4)

                if let issue = engine.syncMonitor.accountMessage ?? engine.syncMonitor.syncIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                } else if !engine.syncMonitor.cloudEnabled {
                    Label("This build uses local storage.", systemImage: "icloud.slash")
                } else if let last = engine.syncMonitor.lastSyncedAt {
                    LabeledContent("Last iCloud fetch") { Text(last, style: .relative) }
                } else {
                    Text("No successful iCloud fetch yet.").foregroundStyle(.secondary)
                }
                if engine.syncMonitor.externalStoreError {
                    Label("A calendar display copy couldn’t be read or saved.", systemImage: "exclamationmark.triangle")
                }
                if engine.syncMonitor.cloudEnabled, engine.pendingUploadCount > 0 {
                    LabeledContent("Awaiting upload", value: String(engine.pendingUploadCount))
                }
                if engine.syncMonitor.cloudEnabled {
                    Button {
                        engine.refreshConnectivity()
                    } label: {
                        HStack {
                            Label("Refresh calendars", systemImage: "arrow.triangle.2.circlepath")
                            if engine.syncMonitor.isSyncing {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(engine.syncMonitor.isSyncing)
                }
            }
            if let report {
                Section {
                    ForEach(report.local) { group in row(group) }
                } header: {
                    Text("MagnifiCal")
                } footer: {
                    Text("Each repeating series counts once. Event details include notes, tags and repeat rules.")
                }
                Section {
                    if report.copies.isEmpty {
                        Text("No saved copies.").foregroundStyle(.secondary)
                    }
                    ForEach(report.copies) { group in row(group) }
                } header: {
                    Text("External calendar copies")
                } footer: {
                    Text(
                        "Codes include saved events and date coverage. Device-only subscriptions, display settings and attachment files are excluded. Matching codes can’t tell you whether a provider has newer events."
                    )
                }
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("calendar-comparison-report")
    }

    private func row(_ group: CalendarComparison.Group) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(group.name, value: group.count.formatted())
            Text(group.code).font(.callout.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled)
            if group.gaps > 0 {
                Label(
                    "Some dates haven’t been fetched. Check Calendar accounts.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("comparison-" + group.id)
    }
}
