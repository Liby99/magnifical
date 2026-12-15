import CalendarEngine
import SwiftUI

/// Restore always gets a new identity. No device republishes a remotely
/// removed calendar until the owner explicitly asks to create a copy.
public struct CalendarRecoverySection: View {
    private let engine: CalendarEngine
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var prompt: Prompt?

    public init(engine: CalendarEngine) {
        self.engine = engine
    }

    private enum Prompt: Identifiable {
        case restore(CalendarRecovery), discard(CalendarRecovery), failure
        var id: String {
            switch self {
            case let .restore(copy): "restore-" + copy.id
            case let .discard(copy): "discard-" + copy.id
            case .failure: "failure"
            }
        }
    }

    public var body: some View {
        if let copies = engine.syncMonitor.calendarRecoveries {
            if !copies.isEmpty {
                Section("Saved on this device") {
                    Text("These calendars were removed on another device before all changes had synced.")
                        .foregroundStyle(.secondary)
                    ForEach(copies) { copy in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(copy.name).fontWeight(.medium)
                            Text(copy.savedAt, format: .dateTime.month().day().year().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                            let actions = textSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading))
                                : AnyLayout(HStackLayout())
                            actions {
                                Button { prompt = .restore(copy) } label: {
                                    Text("Restore…").frame(minHeight: actionHeight)
                                }
                                .accessibilityLabel("Restore \(copy.name)")
                                .accessibilityIdentifier("restore-calendar")
                                .disabled(engine.cloudReadOnly)
                                Button(role: .destructive) { prompt = .discard(copy) } label: {
                                    Text("Discard…").frame(minHeight: actionHeight)
                                }
                                .accessibilityLabel("Discard \(copy.name)")
                                .accessibilityIdentifier("discard-recovery")
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .alert(item: $prompt) { item in
                    switch item {
                    case let .restore(copy):
                        Alert(title: Text("Restore “\(copy.name)”?"),
                              message: Text(
                                  "A new calendar will open with the saved events, notes and display copies. It will sync when iCloud is available."
                              ),
                              primaryButton: .default(Text("Restore as new")) {
                                  perform { try engine.restoreCalendar(copy) }
                              }, secondaryButton: .cancel())
                    case let .discard(copy):
                        Alert(title: Text("Discard “\(copy.name)”?"),
                              message: Text(
                                  "Permanently remove this local copy, including unsynced changes. Other calendars won’t change."
                              ),
                              primaryButton: .destructive(Text("Discard copy")) {
                                  perform { try engine.discardRecovery(copy) }
                              }, secondaryButton: .cancel())
                    case .failure:
                        Alert(title: Text("Couldn’t finish updating this copy"),
                              message: Text("Check available storage and your calendar list before trying again."))
                    }
                }
            }
        } else {
            Section("Saved on this device") {
                Label("Couldn’t read the saved calendar copies. Check this device’s storage.",
                      systemImage: "exclamationmark.triangle")
            }
        }
    }

    private var actionHeight: CGFloat {
        #if os(iOS)
            38
        #else
            20
        #endif
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            // Present after the confirmation dismisses.
            Task { @MainActor in prompt = .failure }
        }
    }
}
