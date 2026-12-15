import SwiftUI
import WatchCalendarCore

/// Drawing and hit testing use identical cells at each semantic stop.
struct WatchCalendarFrame {
    let size: CGSize
    let top: CGFloat
    let bottom: CGFloat
    let edge: CGFloat
    let gutter: CGFloat
    let font: CGFloat
    let rows: Int
    let leading: Int
    let selected: Int
    let compact: Bool
    let largeText: Bool
    let hasBand: Bool

    init(size: CGSize, scene: WatchCalendarScene, typeSize: CGFloat, largeText: Bool) {
        self.size = size
        compact = size.width < 180
        self.largeText = largeText
        font = min(max(14, typeSize), 24)
        top = compact ? 34 : 42
        bottom = size.height - (compact ? 23 : 27)
        edge = compact ? 8 : 12
        gutter = compact ? 31 : 39
        rows = max(scene.rowCount, 1)
        leading = scene.leading
        selected = scene.selectedLane
        hasBand = scene.hasBand
    }

    var content: CGRect {
        CGRect(x: edge, y: top, width: size.width - 2 * edge, height: bottom - top)
    }

    func monthRect(_ i: Int) -> CGRect {
        let w = content.width / 3, h = content.height / 4
        return CGRect(x: edge + CGFloat(i % 3) * w, y: top + CGFloat(i / 3) * h, width: w, height: h)
    }

    func dayRect(_ i: Int) -> CGRect {
        let n = leading + i, w = content.width / 7, h = (content.height - 14) / CGFloat(rows)
        return CGRect(x: edge + CGFloat(n % 7) * w, y: top + 14 + CGFloat(n / 7) * h, width: w, height: h)
    }

    func laneRect(_ i: Int, progress p: CGFloat) -> CGRect {
        let full = size.width - edge - gutter, lane = full / 7
        let shift = CGFloat(i <= selected ? -selected : 6 - selected) * lane * p
        return CGRect(x: gutter + CGFloat(i) * lane + shift, y: top,
                      width: i == selected ? lane + (full - lane) * p : lane, height: content.height)
    }

    func timelineTop(_ progress: CGFloat) -> CGFloat {
        top + 8 + (1 - progress) * (compact ? 20 : 25) + (hasBand ? 7 : 0)
    }

    func duration(_ progress: CGFloat) -> Double {
        let units = Double(compact ? 5 : 6) - Double(progress)
        return largeText ? 3 : units
    }

    func offset(for drag: CGFloat, zoom: Double) -> TimeInterval {
        let p = CGFloat(min(1, max(0, zoom - 2)))
        return -Double(drag / max(1, bottom - timelineTop(p))) * duration(p) * 3600
    }
}

private extension Color {
    static let watchRose = Color(red: 1, green: 0.34, blue: 0.5)
    static let watchMuted = Color(white: 0.69)
    static let watchAmber = Color(red: 1, green: 0.87, blue: 0.53)
    static func watchSlot(_ slot: Int) -> Color {
        guard slot > 0 else { return Color(white: 0.25) }
        let rgb = WatchCalendarPalette.rgb(for: slot)
        return Color(red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct WatchCalendarCanvas: View, Animatable {
    let scene: WatchCalendarScene
    let frame: WatchCalendarFrame
    var zoom: Double
    let drag: CGFloat

    nonisolated var animatableData: Double {
        get { zoom }
        set { zoom = newValue }
    }

    var body: some View {
        Canvas(opaque: true) { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let level = WatchCalendarFocus.scale(at: zoom).rawValue
            let z = CGFloat(WatchCalendarFocus.bounded(zoom))
            // Reserve the top right for the system clock on every watch.
            let header = CGRect(x: frame.edge + 7, y: frame.compact ? 1 : 4,
                                width: size.width * 0.55, height: frame.top - 4)
            let longDate = scene.headers[level].count > 11
            let titleSize: CGFloat = frame.compact ? (longDate ? 12 : 14) : (longDate ? 15 : 17)
            label(&context, scene.headers[level], in: header, size: min(frame.font, titleSize),
                  color: .watchRose, weight: .bold, leading: true)
            if z < 1 { year(context, progress: z) }
            if z > 0, z < 2 { month(context, zoom: z) }
            if z > 1 { timeline(context, zoom: z) }
            let footer = scene.footers[level]
            if !footer.isEmpty {
                let rect = CGRect(x: frame.edge, y: frame.bottom + 1, width: frame.content.width,
                                  height: size.height - frame.bottom - 4)
                label(&context, footer, in: rect, size: frame.compact ? 11 : 13, color: .watchAmber)
            }
        }
    }

    private func year(_ context: GraphicsContext, progress: CGFloat) {
        for (i, month) in scene.year.enumerated() {
            var c = context
            let selected = i == scene.selectedMonth
            c.opacity = max(0, 1 - Double(progress) * (selected ? 1 : 2.4))
            var r = frame.monthRect(i).insetBy(dx: 2, dy: 2)
            if selected {
                r = interpolate(r, frame.content, progress)
                c.stroke(Path(roundedRect: r, cornerRadius: 10), with: .color(.watchRose), lineWidth: 1.5)
            }
            rounded(&c, r, selected ? Color.watchRose.opacity(0.2) : Color(white: 0.11), radius: 10)
            if month.incomplete { hatch(&c, r) }
            c.opacity *= max(0, 1 - Double(progress) * 3)
            let title = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * 0.7)
            label(&c, month.title, in: title, size: min(frame.font, frame.compact ? 13 : 16),
                  color: selected ? .watchRose : .white, weight: .semibold)
            let width = (r.width - 12) / 5
            for (j, activity) in month.activity.enumerated() {
                let bar = CGRect(x: r.minX + 6 + CGFloat(j) * width, y: r.minY + r.height * 0.73,
                                 width: width - 1, height: 3)
                rounded(&c, bar, .watchSlot(activity), radius: 1.5)
            }
        }
    }

    private func month(_ context: GraphicsContext, zoom: CGFloat) {
        var c = context
        let t = max(0, zoom - 1)
        if zoom < 1 {
            let source = frame.monthRect(scene.selectedMonth)
            let scale = 0.33 + zoom * 0.67
            c.translateBy(x: source.midX * (1 - scale), y: source.midY * (1 - scale))
            c.scaleBy(x: scale, y: scale)
            c.opacity = max(0, Double(zoom - 0.18) / 0.82)
        }
        let selected = frame.dayRect(scene.selectedDay)
        var band = c
        band.opacity *= Double(1 - t)
        rounded(&band, CGRect(x: frame.edge, y: selected.minY, width: frame.content.width, height: selected.height),
                Color(white: 0.11), radius: 12)
        for (i, symbol) in scene.weekdays.enumerated() {
            let w = frame.content.width / 7
            let r = CGRect(x: frame.edge + CGFloat(i) * w, y: frame.top, width: w, height: 13)
            label(&band, symbol, in: r, size: 11, color: .watchMuted)
        }
        for (i, day) in scene.month.enumerated() {
            var cell = c
            var r = frame.dayRect(i)
            let inWeek = (i + scene.leading) / 7 == scene.selectedRow
            if inWeek {
                let lane = frame.laneRect((i + scene.leading) % 7, progress: 0)
                let target = CGRect(x: lane.minX, y: frame.top + 9, width: lane.width, height: frame.compact ? 16 : 20)
                r = interpolate(r, target, t)
            }
            cell.opacity *= max(0, 1 - Double(t) * (inWeek ? 1 : 2.5))
            if day.incomplete { hatch(&cell, r) }
            let isSelected = i == scene.selectedDay
            if isSelected {
                let radius = min(r.width, r.height) * 0.47
                rounded(&cell, CGRect(x: r.midX - radius, y: r.midY - radius, width: radius * 2,
                                      height: radius * 2), .watchRose, radius: radius)
            } else if day.activity > 0 {
                rounded(&cell, CGRect(x: r.midX - 3, y: r.maxY - 3, width: 6, height: 2),
                        .watchSlot(day.activity), radius: 1)
            }
            label(&cell, String(day.number), in: r, size: min(frame.font, frame.compact ? 12 : 15),
                  color: isSelected ? .black : .white, weight: isSelected ? .bold : .medium)
        }
    }

    private func timeline(_ context: GraphicsContext, zoom: CGFloat) {
        var c = context
        let p = max(0, zoom - 2)
        c.opacity = min(1, Double(zoom - 1))
        let top = frame.timelineTop(p), height = frame.bottom - top
        let offset = frame.offset(for: drag, zoom: Double(zoom))
        // On the smallest Day surface, favor the next appointments. Vary
        // continuously during zoom so a touch pan never snaps the hour back.
        let past = frame.compact ? 0.3 - 0.225 * Double(p) : 0.3
        func window(_ lane: WatchCalendarScene.Lane) -> DateInterval {
            WatchCalendarFocus.visibleHours(on: lane.interval, focus: lane.focus.addingTimeInterval(offset),
                                            count: frame.duration(p), elapsedFraction: past)
        }
        func position(_ date: Date, in interval: DateInterval) -> CGFloat {
            top + height * CGFloat(date.timeIntervalSince(interval.start) / max(1, interval.duration))
        }
        let reference = window(scene.week[scene.selectedLane])
        for (time, title) in scene.hours where time >= reference.start && time <= reference.end {
            let y = position(time, in: reference)
            let r = CGRect(x: 1, y: y - 8, width: frame.gutter - 6, height: 16)
            label(&c, title, in: r, size: frame.compact ? 11 : 13, color: .watchMuted)
            rounded(&c, CGRect(x: frame.gutter, y: y, width: frame.size.width - frame.edge - frame.gutter,
                               height: 0.7), Color(white: 0.24), radius: 0)
        }
        c.clip(to: Path(CGRect(x: frame.gutter, y: frame.top - 1,
                               width: frame.size.width - frame.gutter - frame.edge, height: frame.content.height + 2)))
        for (i, lane) in scene.week.enumerated() {
            var column = c
            let r = frame.laneRect(i, progress: p)
            let selected = i == scene.selectedLane
            if !selected { column.opacity *= Double(1 - p) }
            let grid = CGRect(x: r.minX, y: top, width: r.width, height: height)
            let interval = window(lane)
            if p < 1 {
                var labels = column
                labels.opacity *= Double(max(0, 1 - p * 1.7))
                label(&labels, scene.weekdays[i], in: CGRect(x: r.minX, y: frame.top - 2, width: r.width, height: 12),
                      size: 11, color: .watchMuted)
                let n = CGRect(x: r.minX, y: frame.top + 9, width: r.width, height: frame.compact ? 16 : 20)
                if selected {
                    let radius = min(n.width, n.height) / 2
                    rounded(&labels, CGRect(x: n.midX - radius, y: n.midY - radius, width: 2 * radius,
                                            height: 2 * radius), .watchRose, radius: radius)
                    rounded(&labels, grid, .watchRose.opacity(0.17), radius: 6)
                }
                label(&labels, String(lane.number), in: n, size: frame.compact ? 11 : 13,
                      color: selected ? .black : .white, weight: .semibold)
            }
            if let slot = lane.allDay {
                rounded(&column, CGRect(x: r.minX + 2, y: top - 6, width: r.width - 4, height: 4),
                        .watchSlot(slot), radius: 2)
            }
            if lane.incomplete { hatch(&column, grid) }
            column.clip(to: Path(grid))
            for slice in lane.timed where slice.end > interval.start && slice.start < interval.end {
                let y = position(slice.start, in: interval)
                let end = position(slice.end, in: interval)
                let count = min(slice.laneCount, max(1, Int(r.width / 6)))
                let laneWidth = r.width / CGFloat(count)
                let x = r.minX + CGFloat(min(slice.lane, count - 1)) * laneWidth
                let box = CGRect(x: x + 1.5, y: y, width: laneWidth - 3, height: max(2, end - y))
                let color = Color.watchSlot(slice.event.color)
                rounded(&column, box, .black, radius: 7)
                rounded(&column, box, color.opacity(selected ? 1 - Double(p) * 0.8 : 1), radius: 7)
                if selected && p > 0.72 {
                    var content = column
                    content.opacity *= min(1, Double(p - 0.72) / 0.28)
                    let strip = CGRect(x: box.minX + 3, y: box.minY + 3, width: 2.5, height: box.height - 6)
                    if strip.height > 0 { rounded(&content, strip, color, radius: 1.25) }
                    let font = frame.compact && !frame.largeText ? min(frame.font, 14) : frame.font
                    let visible = box.intersection(grid)
                    if visible.width > 44 && visible.height >= font + 1 {
                        let textBox = visible.insetBy(dx: 9, dy: 0)
                        label(&content, slice.event.title, in: textBox, size: font, color: color,
                              weight: .semibold, leading: true)
                    }
                }
            }
            if lane.showsNow && scene.now >= interval.start && scene.now < interval.end {
                let y = position(scene.now, in: interval)
                let width = r.width * (1 - p) + 9 * p
                rounded(&column, CGRect(x: r.minX, y: y - 1, width: width, height: 2), .watchRose, radius: 1)
                rounded(&column, CGRect(x: r.minX, y: y - 2.5, width: 5, height: 5), .watchRose, radius: 2.5)
            }
        }
    }

    private func rounded(_ c: inout GraphicsContext, _ r: CGRect, _ color: Color, radius: CGFloat) {
        guard r.width > 0 && r.height > 0 else { return }
        c.fill(Path(roundedRect: r, cornerRadius: min(radius, min(r.width, r.height) / 2)), with: .color(color))
    }

    private func hatch(_ c: inout GraphicsContext, _ r: CGRect) {
        var hatch = c
        hatch.clip(to: Path(roundedRect: r, cornerRadius: 5))
        var path = Path()
        for x in stride(from: r.minX - r.height, through: r.maxX, by: 6) {
            path.move(to: CGPoint(x: x, y: r.maxY))
            path.addLine(to: CGPoint(x: x + r.height, y: r.minY))
        }
        hatch.stroke(path, with: .color(.watchAmber.opacity(0.38)), lineWidth: 0.8)
    }

    private func label(_ c: inout GraphicsContext, _ value: String, in r: CGRect, size: CGFloat,
                       color: Color, weight: Font.Weight = .medium, leading: Bool = false) {
        var textContext = c
        textContext.clip(to: Path(r))
        let text = Text(verbatim: value).font(.system(size: size, weight: weight)).foregroundColor(color)
        textContext.draw(text, at: CGPoint(x: leading ? r.minX : r.midX, y: r.midY),
                         anchor: leading ? .leading : .center)
    }

    private func interpolate(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }
}
