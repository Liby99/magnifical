@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class PinchReversalTests: XCTestCase {
    private let layouts: [Viewport] = [
        Viewport(w: 1440, h: 900),
        Viewport(w: 402, h: 874, touch: TouchLayout(safeTop: 59, safeBottom: 34)),
        Viewport(w: 652, h: 1376, touch: TouchLayout(safeTop: 24, safeBottom: 20)),
        Viewport(w: 834, h: 1210, touch: TouchLayout(safeTop: 24, safeBottom: 20)),
        Viewport(w: 1032, h: 1376, touch: TouchLayout(safeTop: 24, safeBottom: 20)),
    ]

    private func withCalendar(_ body: (CalendarEngine, Viewport) -> Void) {
        let previous = ProcessInfo.processInfo.environment["CC_DEMO_DATADIR"]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let saved = (Layout.labelW, Layout.mnameW, Layout.padLeft)
        setenv("CC_DEMO_DATADIR", dir.path, 1)
        defer {
            (Layout.labelW, Layout.mnameW, Layout.padLeft) = saved
            if let previous {
                setenv("CC_DEMO_DATADIR", previous, 1)
            } else {
                unsetenv("CC_DEMO_DATADIR")
            }
            try? FileManager.default.removeItem(at: dir)
        }

        for vp in layouts {
            (Layout.labelW, Layout.mnameW, Layout.padLeft) = vp.touch == nil ? saved : (44, 44, 0)
            let engine = CalendarEngine()
            engine.hasDailyDashboard = vp.touch == nil
            engine.setViewport(vp)
            engine.year = 2026
            engine.dashPin = 0
            engine.dashPinned = false
            engine.focus = 6
            body(engine, vp)
        }
    }

    private func setAnchors(_ engine: CalendarEngine, _ zoom: CGFloat) {
        let vp = engine.viewport
        engine.z = zoom
        engine.focus = 6
        engine.week = 2
        engine.daily.dom = 13
        engine.scrollY = clamp(yearFrame(6, vp, 0).bandY - vp.h / 3, 0, yearMaxScroll(vp))
        engine.monthQX = yearQuarterMaxX(vp) * 0.1
        engine.yearQX[2] = yearQuarterMaxX(vp) * 0.6
        engine.tlScroll = timelineInfo(engine.snapshotInput()).maxScroll * 0.4
        engine.pushChrome()
    }

    func testRegrippingEitherHalfOfEveryBlendPreservesVisibleAnchorsAndCanReverse() {
        withCalendar { engine, vp in
            for eighth in 1 ... 23 where eighth % 8 != 0 {
                let zoom = CGFloat(eighth) / 8
                setAnchors(engine, zoom)
                // A point over the next month's band in the year view, a later
                // week in month view, and a different day in the week view.
                let p = CGPoint(x: Layout.labelW + 0.75 * (vp.w - Layout.labelW),
                                y: yearFrame(7, vp, engine.scrollY).bandY + 10)
                let before = engine.snapshotInput()
                let context = "zoom \(zoom) at \(vp.w) pt"
                engine.onMagnify(delta: 0, at: p, began: true, ended: false)
                engine.onMagnify(delta: 0, at: p, began: false, ended: false)
                let after = engine.snapshotInput()
                XCTAssertEqual(before.focus, after.focus, context)
                let a = frameFor(before.focus, before), b = frameFor(before.focus, after)
                XCTAssertEqual(a.x0, b.x0, accuracy: 0.001, context)
                XCTAssertEqual(a.bandY, b.bandY, accuracy: 0.001, context)
                XCTAssertEqual(a.dayW, b.dayW, accuracy: 0.001, context)
                XCTAssertEqual(dailyFade(13, before), dailyFade(13, after), accuracy: 0.001, context)
                XCTAssertEqual(timelineInfo(before).scroll, timelineInfo(after).scroll, accuracy: 0.001, context)
                // Reverse the original nearest-level snap and finish in the other view.
                let target = zoom.rounded() == floor(zoom) ? ceil(zoom) : floor(zoom)
                let delta = engine.pinchDelta(ratio: pow(CGFloat(3), (target - zoom) * 0.75), spreadPerLevel: 3)
                engine.onMagnify(delta: delta, at: p, began: false, ended: false)
                XCTAssertEqual(engine.z, zoom + (target - zoom) * 0.75, accuracy: 0.001, context)
                engine.onMagnify(delta: 0, at: p, began: false, ended: true)
                let clock = Date()
                _ = engine.sceneInput(at: clock, viewport: vp)
                _ = engine.sceneInput(at: clock.addingTimeInterval(1), viewport: vp)
                XCTAssertEqual(engine.z, target, accuracy: 0.001, context)
                XCTAssertFalse(engine.isAnimating, context)
            }
        }
    }

    func testFreshPinchesStillPickThePointAndCarryTheCurrentWindowOutward() {
        withCalendar { engine, vp in
            setAnchors(engine, 0)
            let x = Layout.labelW + (vp.w - Layout.labelW) * 0.75
            let p = CGPoint(x: x, y: yearFrame(7, vp, engine.scrollY).bandY + 10)
            engine.onMagnify(delta: 0, at: p, began: true, ended: false)
            XCTAssertEqual(engine.focus, 7)
            XCTAssertEqual(engine.monthQX, engine.yearQX[2])

            setAnchors(engine, 1)
            let month = engine.snapshotInput()
            engine.onMagnify(delta: 0, at: p, began: true, ended: false)
            XCTAssertEqual(engine.yearQX[2], month.monthQX)
            XCTAssertEqual(engine.scrollY, clamp(engine.centerScroll(for: 6), 0, yearMaxScroll(vp)))
            if yearQuarterMaxX(vp) > 0.5 {
                let slot = (month.monthQX + (vp.w - Layout.labelW) / 2) / yearDayW(vp)
                let expected = (slot + CGFloat(firstDOW(2026, 6)) - vp.weekDaysVisible / 2).rounded()
                XCTAssertEqual(engine.week * 7, expected, accuracy: 0.001)
            } else {
                XCTAssertEqual(engine.week, CGFloat(weekAtPointInMonth(x, month) ?? -1))
            }

            setAnchors(engine, 2)
            let week = engine.snapshotInput()
            engine.onMagnify(delta: 0, at: p, began: true, ended: false)
            XCTAssertEqual(engine.daily.dom, dayAtPointInWeek(x, week)?.day)
            XCTAssertEqual(engine.week, week.week)
            let day = week.week * 7 + vp.weekDaysVisible / 2 - CGFloat(firstDOW(2026, 6))
            let offset = clamp(day * yearDayW(vp) - (vp.w - Layout.labelW) / 2, 0, yearQuarterMaxX(vp))
            XCTAssertEqual(engine.monthQX, offset, accuracy: 0.001)
            XCTAssertEqual(engine.yearQX[2], offset, accuracy: 0.001)
        }
    }

    func testMacPanelCanSeedHiddenTargetsWithoutMovingVisibleOnes() {
        withCalendar { engine, vp in
            guard vp.touch == nil else { return }
            engine.mainTz = "UTC"
            engine.now = DeadlineTZ.instant(2026, 6, 15, 12)
            engine.dashPin = 1
            engine.dashPinned = true
            let point = CGPoint(x: vp.w - 10, y: vp.h / 2)

            setAnchors(engine, 0.75)
            engine.week = 0
            let yearY = engine.scrollY
            engine.onMagnify(delta: 0, at: point, began: true, ended: false, fromPanel: true)
            XCTAssertEqual(engine.week, engine.weekFor(dom: 15))
            XCTAssertEqual(engine.scrollY, yearY)

            setAnchors(engine, 1.25)
            engine.week = 2.25
            engine.onMagnify(delta: 0, at: point, began: true, ended: false, fromPanel: true)
            XCTAssertEqual(engine.week, 2.25)

            setAnchors(engine, 1.75)
            engine.onMagnify(delta: 0, at: point, began: true, ended: false, fromPanel: true)
            XCTAssertEqual(engine.daily.dom, 15)

            setAnchors(engine, 2.25)
            engine.onMagnify(delta: 0, at: point, began: true, ended: false, fromPanel: true)
            XCTAssertEqual(engine.daily.dom, 13)
            XCTAssertEqual(engine.week, 2)
        }
    }
}
