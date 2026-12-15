// Window-local mobile geometry. A dashboard changes the calendar's actual width, even when
// the window and size class stay the same. The renderer, hit testing and scroll drivers must
// all use the same measurements for a given frame.
import CoreGraphics

public struct TouchLayout: Sendable, Hashable {
    public let safeTop: CGFloat
    public let safeBottom: CGFloat
    public let toolbarAtBottom: Bool

    public init(safeTop: CGFloat, safeBottom: CGFloat, toolbarAtBottom: Bool = true) {
        self.safeTop = max(0, safeTop)
        self.safeBottom = max(0, safeBottom)
        self.toolbarAtBottom = toolbarAtBottom
    }

    /// A 380 pt dashboard must leave at least 440 pt for the calendar and controls.
    /// Use the available width after leading/trailing system insets, never the device model.
    public static func dashboardWidth(available: CGFloat, compactHeight: Bool) -> CGFloat? {
        guard !compactHeight, available >= 820 else { return nil }
        return clamp((available * 0.32).rounded(), 380, 420)
    }
}

extension Viewport {
    /// A partial week can pan across the month's own days. A wide calendar also shows
    /// the adjacent dates at the edges of a complete week, matching the Mac.
    public var weekDaysVisible: CGFloat {
        guard touch != nil else { return Layout.weekDaysVisible }
        let grid = w - Layout.labelW
        return grid >= 7 * 96 ? 7 : grid >= 5 * 96 ? 5 : 3
    }

    /// Full-size iPad portrait windows have 980 or 988 pt beside the gutter. A 32 pt
    /// floor would leave 4–12 pt of horizontal overflow. Fit all 31 days there, then
    /// give columns progressively more space as a smaller window starts to scroll.
    public var minimumDayWidth: CGFloat {
        guard touch != nil else { return Layout.yearMinDayW }
        return lerp(45, 31.5, clamp((w - 500) / 400, 0, 1))
    }

    public var yearTop: CGFloat {
        guard let touch else { return Layout.yearTop }
        let margin = lerp(52, 24, clamp((w - 500) / 200, 0, 1))
        return touch.safeTop + lerp(12, margin, clamp((h - 460) / 140, 0, 1))
    }

    public var topPad: CGFloat { touch == nil ? Layout.topPad : yearTop + 30 }

    // The glass toolbar is 44 pt tall, with a 4 pt gap. An extra 22 pt of breathing
    // room lets December's last lane and today's marker scroll entirely into view.
    private var toolbarHeight: CGFloat {
        guard let touch else { return Layout.bottomBarH }
        return touch.safeBottom + (touch.toolbarAtBottom ? 48 : 0)
    }

    public var bottomPad: CGFloat { touch == nil ? Layout.bottomPad : toolbarHeight + 22 }
    public var timelineBottom: CGFloat { h - 8 - toolbarHeight }

    /// On a short landscape window or the upper half of a fold, leave room for
    /// three standard hours when possible. Each lane still fits a 24 pt sticker
    /// and a gap. Keep year rows fixed for the quarter scroll strips.
    public var focusedTrackHeight: CGFloat {
        guard touch != nil else { return Layout.trackH }
        let laneSpace = timelineBottom - topPad - 18 - 3 * 60
        return clamp(laneSpace / 4, 26, Layout.trackH)
    }

    /// Slot 0 is the Sunday at or before the 1st in the engine's week grid.
    /// Both the native strip and the engine use this same interval, including leap years.
    public func weekSlots(year: Int, month: Int) -> Range<Int> {
        if weekDaysVisible >= 7 { return 0 ..< (7 * weeksInMonth(year, month)) }
        let start = firstDOW(year, month)
        return start ..< (start + daysInMonth(year, month))
    }
}
