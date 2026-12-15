import CoreGraphics

/// The custom calendar, dashboard and action bar share a single safe-area coordinate
/// space. SwiftUI supplies the region frames in leading-to-trailing order, including
/// system margins. A flat inner display has no gutter, even when the fold is known.
public struct TouchWorkspace: Equatable, Sendable {
    public enum Arrangement: Sendable {
        case standard, cornerCamera, wide, tall, book, tabletop
    }
    public enum Side: Sendable { case leading, trailing }

    public let bounds: CGRect
    public let arrangement: Arrangement
    public let calendar: CGRect
    public let accessory: CGRect?
    public let actions: CGRect?
    public let hasPermanentPanel: Bool
    public let canInspectInline: Bool
    public let canDockDashboard: Bool

    public var topBreadcrumb: Bool {
        arrangement != .standard
    }

    /// The phone's existing bottom bar occupies its own space. On displays
    /// with a side bar that space belongs to the timeline.
    public func canvasInsets(window: TouchLayout) -> TouchLayout {
        guard topBreadcrumb else { return window }
        return TouchLayout(safeTop: 0, safeBottom: 0, toolbarAtBottom: actions == nil)
    }

    public init(size: CGSize, compactHeight: Bool, hasDivision: Bool,
                activeDivision: CGRect?, occlusions: [CGRect], showPanel: Bool, keepingInspector: Bool = false,
                systemSide: Side? = nil) {
        let bounds = CGRect(x: 0, y: 0, width: max(0, size.width), height: max(0, size.height))
        self.bounds = bounds
        let blocks = occlusions.compactMap { Self.overlap($0, bounds: bounds) }
        let split = activeDivision.flatMap { Self.overlap($0, bounds: bounds) }
        // A top corner cutout leaves room for controls down that edge. A
        // centered camera on an ordinary phone must leave its controls alone.
        let camera = blocks.first {
            $0.minY < 52 && $0.height < bounds.height / 2 &&
                ($0.maxX <= bounds.width * 0.33 || $0.minX >= bounds.width * 0.67)
        }
        let kind: Arrangement = if let split {
            split.height >= split.width ? .book : .tabletop
        } else if hasDivision {
            size.width > size.height ? .wide : .tall
        } else if camera != nil || systemSide != nil {
            .cornerCamera
        } else {
            .standard
        }
        arrangement = kind

        // First separate the two halves, before reserving any controls.
        var leading = bounds
        var trailing: CGRect?
        if let split {
            if kind == .book {
                leading.size.width = split.minX
                trailing = CGRect(x: split.maxX, y: 0, width: bounds.width - split.maxX, height: bounds.height)
            } else {
                leading.size.height = split.minY
                trailing = CGRect(x: 0, y: split.maxY, width: bounds.width, height: bounds.height - split.maxY)
            }
            // During window resizes a region can touch just one edge. A sliver
            // can't host a usable view. Leave it blank and use the larger side.
            if let end = trailing, min(leading.width, end.width) < 216 || min(leading.height, end.height) < 156 {
                if end.width * end.height > leading.width * leading.height {
                    leading = end
                }
                trailing = nil
            }
        }
        hasPermanentPanel = trailing != nil

        // The tools follow the trailing page in book mode. Their strip can
        // share its top with the camera if the entire control group fits below.
        var bar: CGRect?
        if kind == .book || kind == .wide || kind == .cornerCamera {
            let host = trailing ?? leading
            let left = kind == .cornerCamera && (camera.map { $0.midX < bounds.midX } ?? (systemSide == .leading))
            let width: CGFloat = 56
            var strip = CGRect(x: left ? host.minX : host.maxX - width, y: host.minY, width: width, height: host.height)
            strip = Self.clearCutouts(strip, blocks)
            if strip.height >= 192, strip.width >= 44, host.width >= width + 216 {
                bar = strip
                var rest = host
                rest.size.width -= width
                if left {
                    rest.origin.x += width
                }
                if trailing == nil {
                    leading = rest
                } else {
                    trailing = rest
                }
            }
        }
        actions = bar
        if kind != .standard {
            leading = Self.clearCutouts(leading, blocks)
            if let end = trailing {
                trailing = Self.clearCutouts(end, blocks)
            }
        }

        // Only the window size decides ordinary iPad docking. A regular-width
        // window is not evidence of a division or of a specific device.
        let dock: CGFloat? = if kind == .standard {
            TouchLayout.dashboardWidth(available: leading.width, compactHeight: compactHeight)
        } else if kind == .wide, leading.width >= 576, leading.height >= 240 {
            clamp((leading.width * 0.40).rounded(), 280, 380)
        } else {
            nil
        }
        canInspectInline = trailing != nil || (kind == .wide && dock != nil)
        canDockDashboard = trailing != nil || dock != nil
        if showPanel, let dock {
            trailing = CGRect(x: leading.maxX - dock, y: leading.minY, width: dock, height: leading.height)
            leading.size.width -= dock
        } else if keepingInspector, trailing == nil, leading.height >= 480 {
            // An existing inspector follows a fold back onto a tall single
            // display. Give it space below the schedule without covering the
            // selection or creating a new sheet that would lose its draft.
            let height = min(368, min(leading.height - 288, (leading.height * 0.42).rounded()))
            trailing = CGRect(x: leading.minX, y: leading.maxY - height, width: leading.width, height: height)
            leading.size.height -= height
        }
        calendar = leading
        accessory = trailing
    }

    private static func overlap(_ rect: CGRect, bounds: CGRect) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return nil }
        let clipped = bounds.intersection(rect)
        return clipped.isEmpty ? nil : clipped
    }

    private static func clearCutouts(_ area: CGRect, _ cutouts: [CGRect]) -> CGRect {
        var result = area
        for block in cutouts {
            guard let hit = overlap(block, bounds: result) else { continue }
            let top = hit.minY - result.minY
            let bottom = result.maxY - hit.maxY
            // Corner cameras consume only the top or bottom of this pane.
            if bottom >= top {
                result.origin.y = hit.maxY
                result.size.height = bottom
            } else {
                result.size.height = top
            }
        }
        return result
    }
}
