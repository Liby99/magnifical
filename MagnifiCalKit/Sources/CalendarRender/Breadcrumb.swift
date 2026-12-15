// Year › Month › Week › Day breadcrumb, progressive by zoom level (matches the web).
// Lives in CalendarRender (not CalendarUI) so the iPhone client can reuse it — it is pure
// SwiftUI over the engine's @Observable chrome, no AppKit. Split from CalendarChromeViews.swift.

import CalendarEngine
import CalendarGeometry
import SwiftUI

/// The Year crumb is a menu that jumps between selectable years.
public struct Breadcrumb: View {
    let engine: CalendarEngine
    private var chrome: CalendarChrome {
        engine.chrome
    }

    #if os(iOS)
        @ScaledMetric(relativeTo: .footnote) private var textSize: CGFloat = 13
        @Environment(\.dynamicTypeSize) private var dynamicType
    #else
        private let textSize: CGFloat = 13
    #endif

    public init(engine: CalendarEngine) {
        self.engine = engine
    }

    public var body: some View {
        let atYear = chrome.level == 0
        // Let each touch target occupy the gap beside its label. Keep the trail's
        // normal width so a docked iPad still has room for the entire date.
        #if os(iOS)
            let gap: CGFloat = dynamicType > .large ? 4 : 0
            let inset: CGFloat = atYear && !dynamicType.isAccessibilitySize ? 18 : 12
        #else
            let gap: CGFloat = 5
            let inset: CGFloat = 18
        #endif
        HStack(spacing: gap) {
            // At the yearly view the "Year" crumb is a native Menu (system dropdown) whose
            // label includes our own caret — so clicking the text OR the caret opens it.
            // Deeper in, it's a plain button that zooms back out to the year.
            if atYear {
                Menu {
                    Picker("Year", selection: Binding(get: { chrome.year }, set: { engine.selectYear($0) })) {
                        ForEach(engine.yearOptions, id: \.self) { y in Text(verbatim: "\(y)").tag(y) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    yearLabel(atYear: true).breadcrumbTarget()
                }
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                #if os(iOS)
                    .accessibilityIdentifier("calendar.year")
                    .accessibilityLabel(Text(verbatim: "Year \(chrome.year)"))
                #endif
            } else {
                Button { engine.zoomToYear() } label: { yearLabel(atYear: false).breadcrumbTarget() }
                    .buttonStyle(.plain)
            }
            if chrome.level >= 1 {
                // Phone (compact gutter): the 3-letter month ("Aug") — the tight trail
                // (2026 › Aug › Wk 4 › 19) must fit the bottom capsule. Desktop keeps "August".
                sep; crumbButton(Layout.isCompactGutter ? MONTH_NAMES[chrome.displayFocus]
                    : MONTH_LONG[chrome.displayFocus],
                    active: chrome.level == 1) { engine.zoomToMonth() }
            }
            if chrome.level >= 2 {
                let wk = Int(chrome.week.rounded()) + 1
                sep; crumbButton(Layout.isCompactGutter ? "Wk \(wk)" : "Week \(wk)",
                                 active: chrome.level == 2) {
                    engine.zoomToWeek()
                }
            }
            if chrome.level >= 3, let r = resolveDate(chrome.year, chrome.displayFocus, chrome.displayDom) {
                // Phone (compact gutter): just the day number ("19") — the weekday lives in the
                // day column's own header, and the tight trail (2026 › Aug › Wk 4 › 19)
                // must fit the bottom capsule. Desktop keeps the full "Monday, 21st".
                sep
                if Layout.isCompactGutter {
                    crumb("\(r.day)", active: true)
                } else {
                    crumb("\(WD_LONG[dayOfWeek(r.year, r.month, r.day)]), \(r.day)\(ordinal(r.day))",
                          active: true)
                }
            }
        }
        .padding(.horizontal, inset)
    }

    private func yearLabel(atYear: Bool) -> some View {
        #if os(iOS)
            let includeLabel = atYear && !dynamicType.isAccessibilitySize
        #else
            let includeLabel = atYear || !Layout.isCompactGutter
        #endif
        return HStack(spacing: 0) {
            // Phone (compact gutter): past the yearly view the level is implied by the trail
            // (2026 › July › …), and the bare number keeps the bottom capsule tight. Desktop
            // keeps "Year 2026" at every level.
            crumb(includeLabel ? "Year \(chrome.year)" : "\(chrome.year)",
                  active: atYear).fixedSize()
            if atYear {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
            }
        }
    }

    private var sep: some View {
        Text("›").font(.system(size: 12)).foregroundStyle(.tertiary)
        #if !os(iOS)
            .padding(.horizontal, 3)
        #endif
    }

    private func crumb(_ text: String, active: Bool) -> some View {
        Text(text)
            .font(.system(size: textSize, weight: active ? .semibold : .regular))
            .foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
    }

    /// A crumb that navigates when clicked (Month / Week). Kept clickable even when it's the active
    /// level — clicking then just re-settles that view.
    private func crumbButton(_ text: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { crumb(text, active: active).breadcrumbTarget() }
            .buttonStyle(.plain)
    }

    private func ordinal(_ n: Int) -> String {
        if (n % 100) / 10 == 1 {
            return "th"
        }
        switch n % 10 { case 1: return "st"; case 2: return "nd"; case 3: return "rd"; default: return "th" }
    }
}

private extension View {
    @ViewBuilder
    func breadcrumbTarget() -> some View {
        #if os(iOS)
            frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        #else
            self
        #endif
    }
}
