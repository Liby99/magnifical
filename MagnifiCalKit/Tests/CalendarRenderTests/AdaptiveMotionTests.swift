import CalendarEngine
import CalendarGeometry
import CalendarRender
import XCTest

/// Deterministic geometry probes. Run the same sweeps in the phone calendar, the
/// calendar beside a docked dashboard, and full-width iPad Pro windows.
@MainActor
final class AdaptiveMotionTests: XCTestCase {
    private func eachWindow(_ body: (Viewport) throws -> Void) rethrows {
        let saved = (Layout.labelW, Layout.mnameW)
        defer { (Layout.labelW, Layout.mnameW) = saved }
        Layout.labelW = 44
        Layout.mnameW = 44
        let tablet = TouchLayout(safeTop: 24, safeBottom: 20)
        let phone = TouchLayout(safeTop: 59, safeBottom: 34)
        for viewport in [Viewport(w: 402, h: 874, touch: phone),
                         Viewport(w: 454, h: 1210, touch: tablet), Viewport(w: 652, h: 1376, touch: tablet),
                         Viewport(w: 834, h: 1210, touch: tablet), Viewport(w: 1032, h: 1376, touch: tablet),
                         Viewport(w: 1376, h: 1032, touch: tablet)] {
            try body(viewport)
        }
    }

    /// July 15, 2026 falls in the middle of its week. Keep this event at the
    /// centre for all zooms on every width with horizontal travel.
    private func input(_ vp: Viewport) -> SceneInput {
        let shift = clamp(14.5 * yearDayW(vp) - (vp.w - Layout.labelW) / 2, 0, yearQuarterMaxX(vp))
        let week = (14.5 + CGFloat(firstDOW(2026, 6)) - vp.weekDaysVisible / 2) / 7
        let y = clamp(yearFrame(6, vp, 0).bandY + Layout.monthH / 2 - vp.h / 2, 0, yearMaxScroll(vp))
        return SceneInput(z: 0, focus: 6, week: week, vp: vp, scrollY: y, tlScroll: 0,
                          now: Date(timeIntervalSince1970: 1_784_107_800), year: 2026,
                          daily: DailyState(dom: 15, frac: 1), yearQX: [0, 0, shift, 0], monthQX: shift)
    }

    func testYearToDayAndReverseNeverDropTheSelectedEventAtAZoomSeam() throws {
        let event = TimedEvent(id: "midday", year: 2026, month: 6, day: 15,
                               startHour: 11.5, endHour: 12.5, title: "Lunch", color: "blue")
        try eachWindow { vp in
            var g = input(vp)
            var last: CGRect?
            let grid = vp.w - Layout.labelW
            // Include the exact seams in both directions as well as midpoints.
            for step in Array(0 ... 180) + Array((0 ..< 180).reversed()) {
                g.z = CGFloat(step) / 60
                g.tlScroll = timelineInfo(g).maxScroll / 2
                let frame = frameFor(g.focus, g)
                let tl = timelineInfo(g)
                XCTAssertEqual(frame.opacity, 1)
                XCTAssertEqual(frame.dayW, tl.colW, accuracy: 0.001)
                XCTAssertEqual(frame.x0, tl.x0, accuracy: 0.001)
                XCTAssertEqual(dailyFade(event.day, g), 1)
                if g.z < 1 {
                    XCTAssertEqual(frame.dayW, yearDayW(vp), accuracy: 0.001)
                    XCTAssertEqual(frame.x0, Layout.labelW - g.monthQX, accuracy: 0.001)
                    last = nil
                    continue
                }
                XCTAssertEqual(frame.bandY, vp.topPad, accuracy: 0.001)
                let r = try XCTUnwrap(eventRect(event, g.year, g.focus, tl, vp))
                XCTAssertGreaterThanOrEqual(r.minX, Layout.labelW)
                XCTAssertLessThanOrEqual(r.maxX, vp.w)
                XCTAssertEqual(r.midY + tl.tlTop - tl.scroll, (tl.tlTop + tl.tlBottom) / 2, accuracy: 0.001)
                if let last {
                    // At a 1/60 zoom increment, a quadratic ease has a maximum slope of 2.
                    XCTAssertLessThanOrEqual(abs(last.width - r.width), 2 * grid / 60 + 0.001)
                    XCTAssertLessThanOrEqual(abs(last.midX - r.midX), 2 * yearDayW(vp) / 60 + 0.001)
                }
                if step == 120 {
                    XCTAssertEqual(tl.colW * vp.weekDaysVisible, grid, accuracy: 0.001)
                }
                if step == 180 {
                    XCTAssertEqual(tl.colW, grid, accuracy: 0.001)
                }
                last = r
            }
        }
    }

    func testBothDirectionsPreserveTheMonthStripAndCrossFadeThroughTheTurn() {
        eachWindow { vp in
            var g = input(vp)
            g.z = 1
            let rest = frameFor(g.focus, g)
            for direction in [-1, 1] {
                for step in 0 ... 60 {
                    let p = CGFloat(step) / 60
                    let anim = PageAnim(dir: direction, p: p)
                    let outgoing = frameFor(g.focus, g, anim: anim)
                    let incoming = frameFor(g.focus + direction, g, anim: anim)
                    for frame in [incoming, outgoing] {
                        XCTAssertEqual(frame.dayW, rest.dayW, accuracy: 0.001)
                        XCTAssertEqual(frame.x0, rest.x0, accuracy: 0.001)
                    }
                    let reveal = outgoingDetailReveal(p) + incomingDetailReveal(p)
                    XCTAssertGreaterThan(reveal, 0, "Both event layers are blank")
                    let destination = direction > 0 ? -Layout.monthH - 40 : vp.h + 40
                    let origin = direction > 0 ? vp.h + 40 : -Layout.monthH - 40
                    XCTAssertEqual(outgoing.bandY, rest.bandY + p * (destination - rest.bandY), accuracy: 0.001)
                    XCTAssertEqual(incoming.bandY, origin + p * (rest.bandY - origin), accuracy: 0.001)
                }
            }
        }
    }

    func testWeekPanAndDayFadeMeetAtTheSameRestingColumn() {
        eachWindow { vp in
            let original = input(vp)
            let grid = vp.w - Layout.labelW
            for direction in [-1, 1] {
                for step in 0 ... 60 {
                    let p = CGFloat(step) / 60
                    var g = original
                    g.z = 2
                    g.week += CGFloat(direction) * p
                    let week = timelineInfo(g)
                    let centre = week.x0 + 14.5 * week.colW
                    let delta = CGFloat(direction) * p * 7 * grid / vp.weekDaysVisible
                    XCTAssertEqual(centre, Layout.labelW + grid / 2 - delta, accuracy: 0.001)
                    g.z = 3
                    g.daily.anim = PageAnim(dir: direction, p: p)
                    let day = timelineInfo(g)
                    let x = day.x0 + CGFloat(g.daily.dom - 1) * day.colW
                    XCTAssertEqual(x, Layout.labelW - CGFloat(direction) * p * grid, accuracy: 0.001)
                    XCTAssertEqual(dailyFade(15, g), 1 - p, accuracy: 0.001)
                    XCTAssertEqual(dailyFade(15 + direction, g), p, accuracy: 0.001)
                    if step == 60 {
                        g.daily.dom += direction
                        g.daily.anim = nil
                        XCTAssertEqual(timelineInfo(g).x0, day.x0, accuracy: 0.001)
                        XCTAssertEqual(dailyFade(15 + direction, g), 1)
                    }
                }
            }
        }
    }
}
