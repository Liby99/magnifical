import SwiftUI
import WatchCalendarCore

struct WatchCalendarView: View {
    let index: WatchCalendarIndex
    let now: Date
    let reachable: Bool
    @Binding var focus: WatchCalendarFocus
    @Binding var zoom: Double

    var body: some View {
        let scene = WatchCalendarScene(index: index, focus: focus.instant, now: now, reachable: reachable)
        WatchZoomSurface(scene: scene, calendar: index.calendar, focus: $focus, settled: $zoom)
            .ignoresSafeArea()
    }
}

/// Hold intermediate rotation locally. The root observes the settled scale for
/// range requests and wrist-down restoration, never the high-frequency input.
private struct WatchZoomSurface: View {
    let scene: WatchCalendarScene
    let calendar: Calendar
    @Binding var focus: WatchCalendarFocus
    @Binding var settled: Double
    @State private var rotation = 3.0
    @FocusState private var controlsCrown: Bool
    @GestureState private var drag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 16

    private var scale: WatchCalendarScale { WatchCalendarFocus.scale(at: rotation) }

    var body: some View {
        GeometryReader { proxy in
            let frame = WatchCalendarFrame(size: proxy.size, scene: scene,
                                          typeSize: textSize, largeText: typeSize.isAccessibilitySize)
            WatchCalendarCanvas(scene: scene, frame: frame, zoom: reduceMotion ? rotation.rounded() : rotation, drag: drag)
                .contentShape(Rectangle())
                .gesture(gesture(in: frame))
                .focusable(true)
                .focused($controlsCrown)
                .digitalCrownRotation($rotation, from: 0, through: 3, sensitivity: .low,
                                      isContinuous: false, isHapticFeedbackEnabled: false,
                                      onIdle: { settle(rotation) })
                .onAppear { rotation = settled; controlsCrown = true }
                .onChange(of: settled) { _, value in rotation = value }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("MagnifiCal")
                .accessibilityValue(Text(scene.accessibility[scale.rawValue]))
                .accessibilityHint("Adjust to zoom from year to day.")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: settle(rotation.rounded() + 1)
                    case .decrement: settle(rotation.rounded() - 1)
                    @unknown default: break
                    }
                }
                .accessibilityAction(named: "Previous day") { focus.move(-1, by: .day, in: calendar) }
                .accessibilityAction(named: "Next day") { focus.move(1, by: .day, in: calendar) }
                .accessibilityAction(named: "Earlier") { focus.pan(seconds: -3600, in: calendar) }
                .accessibilityAction(named: "Later") { focus.pan(seconds: 3600, in: calendar) }
                .accessibilityAction(named: "Today") { focus = WatchCalendarFocus(now: scene.now) }
        }
    }

    private func settle(_ target: Double) {
        let value = WatchCalendarFocus.bounded(target.rounded())
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { rotation = value }
        settled = value
    }

    private func gesture(in frame: WatchCalendarFrame) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($drag) { event, state, _ in
                let delta = event.translation
                if scale.rawValue >= 2, abs(delta.height) > abs(delta.width) {
                    state = delta.height
                }
            }
            .onEnded { event in
                let dx = event.translation.width, dy = event.translation.height
                if max(abs(dx), abs(dy)) > 10 {
                    if abs(dx) > abs(dy) {
                        focus.move(dx < 0 ? 1 : -1, by: scale.period, in: calendar)
                    } else if scale.rawValue >= 2 {
                        focus.pan(seconds: frame.offset(for: dy, zoom: rotation), in: calendar)
                    } else {
                        focus.move(dy < 0 ? 1 : -1, by: scale == .year ? .month : .weekOfYear, in: calendar)
                    }
                } else {
                    select(event.location, frame: frame)
                }
                controlsCrown = true
            }
    }

    private func select(_ point: CGPoint, frame: WatchCalendarFrame) {
        if point.y < frame.top { settle(rotation.rounded() - 1); return }
        let delta: Int
        switch scale {
        case .year:
            guard let i = scene.year.indices.first(where: { frame.monthRect($0).contains(point) }) else { return }
            delta = i - scene.selectedMonth
        case .month:
            guard let i = scene.month.indices.first(where: { frame.dayRect($0).contains(point) }) else { return }
            delta = i - scene.selectedDay
        case .week:
            guard let i = scene.week.indices.first(where: { frame.laneRect($0, progress: 0).contains(point) }) else { return }
            delta = i - scene.selectedLane
        case .day:
            focus = WatchCalendarFocus(now: scene.now)
            return
        }
        if delta == 0 { settle(rotation.rounded() + 1) }
        else { focus.move(delta, by: scale == .year ? .month : .day, in: calendar) }
    }
}
