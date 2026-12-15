import CalendarEngine
import SwiftUI

/// Subscriptions that already existed before cross-device display was available
/// stay on this device until the user enables sharing for this calendar.
struct SubscriptionCopiesSection: View {
    let engine: CalendarEngine
    @State private var remove: ExternalCalendarSnapshot?
    @State private var confirming = false

    var body: some View {
        Section {
            if engine.syncMonitor.cloudEnabled, engine.cloudAccountScope != nil {
                Toggle("Save subscription copies in iCloud", isOn: Binding(
                    get: { engine.shareSubscriptionCopies },
                    set: { enabled in
                        if enabled {
                            confirming = true
                        } else {
                            engine.shareSubscriptionCopies = false
                        }
                    }
                ))
                if engine.shareSubscriptionCopies {
                    Button("Refresh subscriptions") { engine.refreshSubscriptionCopies() }
                }
            }
            ForEach(engine.subscriptionCopies) { copy in
                VStack(alignment: .leading, spacing: 6) {
                    Text(copy.title).fontWeight(.medium)
                    Text(copy.provider == .apple ? "Apple Calendar" : "iCalendar feed")
                    Text("Updated \(copy.receivedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Remove display copy", role: .destructive) { remove = copy }
                        .disabled(engine.cloudAccountScope == nil)
                }
            }
        } header: {
            Text("Apple Calendar and subscribed feeds")
        } footer: {
            Text(
                "This setting applies to “\(engine.activeCalendarName)” on this device. Turning it off stops new uploads. Remove a copy to clear it from synced devices."
            )
        }
        .alert("Save subscriptions in private iCloud?", isPresented: $confirming) {
            Button("Enable") { engine.shareSubscriptionCopies = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Selected Apple calendars and subscribed feeds will share event titles, dates, times, colors and locations with your other devices. Previously removed sources connected here will be restored. Enable this only if these calendars permit copying."
            )
        }
        .alert("Remove this copy?", isPresented: Binding(get: { remove != nil }, set: {
            if !$0 {
                remove = nil
            }
        }), presenting: remove) { copy in
            Button("Remove from synced devices", role: .destructive) {
                engine.onRemoveExternalCalendar?(copy.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { copy in
            Text(
                "“\(copy.title)” will stop syncing through MagnifiCal. The original calendar and this device’s live subscription stay intact."
            )
        }
    }
}
