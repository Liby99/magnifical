import SwiftUI
import WatchCalendarCore

@main
struct MagnifiCalWatchApp: App {
    var body: some Scene {
        WindowGroup {
            WatchCalendarRoot()
                .preferredColorScheme(.dark)
        }
    }
}

private struct WatchCalendarRoot: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.redactionReasons) private var redaction
    @StateObject private var receiver = WatchCalendarReceiver()
    @State private var focus = WatchCalendarFocus(now: Date())
    @State private var zoom = 3.0

    #if DEBUG
    init() {
        if let fixture = WatchCalendarFixture.active {
            _zoom = State(initialValue: fixture.zoom)
            _focus = State(initialValue: WatchCalendarFocus(now: fixture.fixedDate ?? Date()))
        }
    }
    #endif

    private func calendarNow(_ date: Date) -> Date {
        #if DEBUG
        if let fixed = WatchCalendarFixture.active?.fixedDate { return fixed }
        #endif
        return date
    }

    private var visible: Bool { phase == .active && !dimmed && redaction.isEmpty }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // Remove schedule geometry and accessibility nodes on wrist-down.
            if visible {
                if let index = receiver.index {
                    TimelineView(.everyMinute) { tick in
                        let instant = calendarNow(tick.date)
                        if !index.isExpired(at: instant) {
                            WatchCalendarView(index: index, now: instant, reachable: receiver.reachable,
                                              focus: $focus, zoom: $zoom)
                                .privacySensitive()
                                .onChange(of: instant, initial: true) { _, now in focus.update(now: now) }
                                .onChange(of: index.calendar.watchDateKey(focus.instant), initial: true) { _, _ in
                                    receiver.requestIfNeeded(focusedAt: focus.instant, details: zoom >= 1.5)
                                }
                                .onChange(of: zoom >= 1.5) { _, details in
                                    receiver.requestIfNeeded(focusedAt: focus.instant, details: details)
                                }
                        } else {
                            Color.clear.onAppear { receiver.discardExpired(at: instant) }
                        }
                    }
                } else {
                    Text("Open MagnifiCal on iPhone")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
        .onChange(of: visible, initial: true) { _, active in
            guard active else { return }
            focus.update(now: calendarNow(Date()))
            receiver.activate(focusedAt: focus.instant)
        }
        .onChange(of: receiver.index?.snapshot.scopeID) { old, new in
            guard let old, old != new else { return }
            focus = WatchCalendarFocus(now: Date())
            zoom = 3
        }
    }
}
