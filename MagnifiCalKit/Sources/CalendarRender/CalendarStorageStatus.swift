import CalendarEngine
import SwiftUI

/// Keep the editing surface off screen if the underlying file never opened.
/// If storage fills during editing, leave the working calendar and undo stack in place.
public struct CalendarStorageStatus: ViewModifier {
    private let engine: CalendarEngine

    public init(engine: CalendarEngine) {
        self.engine = engine
    }

    public func body(content: Content) -> some View {
        if let issue = engine.syncMonitor.storageIssue, issue == .unreadable {
            ContentUnavailableView {
                Label("Can’t open \(engine.activeCalendarName)", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text(issue.message)
            } actions: {
                Button("Try opening again", action: engine.retryCalendarStorage)
                    .buttonStyle(.borderedProminent)
                let other = engine.allCalendars.filter { $0.id != engine.activeCalendarId }
                if !other.isEmpty {
                    Menu("Open another calendar") {
                        ForEach(other) { calendar in
                            Button(calendar.name) { engine.switchCalendar(to: calendar.id) }
                        }
                    }
                }
            }
        } else {
            content.overlay(alignment: .top) {
                if let issue = engine.syncMonitor.storageIssue, issue == .unsaved {
                    VStack(spacing: 8) {
                        Label("Changes haven’t been saved", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                        Text(issue.message).font(.callout).multilineTextAlignment(.center)
                        Button("Try saving again", action: engine.retryCalendarStorage)
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                    .frame(maxWidth: 440)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding()
                }
            }
            .alert("Calendar list couldn’t be updated", isPresented: Binding(
                get: { engine.syncMonitor.listChangeFailed },
                set: { if !$0 { engine.syncMonitor.dismissListChangeFailure() } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check available storage and try the change again.")
            }
        }
    }
}
