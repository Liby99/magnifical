@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class TouchViewportTests: XCTestCase {
    private var savedLabelWidth: CGFloat = 0
    private let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUp() {
        super.setUp()
        savedLabelWidth = Layout.labelW
        Layout.labelW = 44
        setenv("CC_DEMO_DATADIR", store.path, 1)
    }

    override func tearDown() {
        Layout.labelW = savedLabelWidth
        unsetenv("CC_DEMO_DATADIR")
        try? FileManager.default.removeItem(at: store)
        super.tearDown()
    }

    private func view(_ w: CGFloat, _ h: CGFloat, top: CGFloat = 24, bottom: CGFloat = 20) -> Viewport {
        Viewport(w: w, h: h, touch: TouchLayout(safeTop: top, safeBottom: bottom))
    }

    func testColumnsAndDashboardRespondToAvailableWidth() throws {
        for width: CGFloat in [320, 375, 390, 402, 440, 490, 523] {
            let vp = view(width, 800)
            XCTAssertEqual(vp.weekDaysVisible, 3)
            XCTAssertGreaterThanOrEqual(yearDayW(vp), 44)
        }
        for width: CGFloat in [524, 580, 660, 715] {
            XCTAssertEqual(view(width, 850).weekDaysVisible, 5)
        }
        for width: CGFloat in [716, 744, 768, 810, 820, 834, 1024, 1032, 1133, 1194, 1210, 1366, 1376] {
            let vp = view(width, 850)
            XCTAssertEqual(vp.weekDaysVisible, 7)
            XCTAssertGreaterThanOrEqual(yearDayW(vp), 31.5)
            if width >= 1024 {
                XCTAssertEqual(yearQuarterMaxX(vp), 0, accuracy: 0.001)
            }
            if width < 820 {
                XCTAssertNil(TouchLayout.dashboardWidth(available: width, compactHeight: false))
            } else {
                let dock = try XCTUnwrap(TouchLayout.dashboardWidth(available: width, compactHeight: false))
                XCTAssertGreaterThanOrEqual(width - dock, 440)
                XCTAssertTrue((380 ... 420).contains(dock))
            }
            XCTAssertNil(TouchLayout.dashboardWidth(available: width, compactHeight: true))
        }
    }

    func testInsetsBelongToEachSceneAndDoNotChangeDesktopDefaults() {
        let e = CalendarEngine()
        let phone = view(390, 844, top: 59, bottom: 34)
        let tablet = view(1194, 834)
        let desktop = Viewport(w: 1194, h: 834)
        e.setTouchViewport(phone)
        let old = e.snapshotInput()
        e.setTouchViewport(tablet)
        XCTAssertEqual(yearFrame(0, old.vp, 0).bandY, 59 + 52 + Layout.qHeaderH)
        XCTAssertEqual(timelineInfo(old).tlBottom, 844 - 8 - 82)
        XCTAssertEqual(timelineInfo(e.snapshotInput()).tlBottom, 834 - 8 - 68)
        XCTAssertEqual(desktop.topPad, Layout.topPad)
        XCTAssertEqual(desktop.yearTop, Layout.yearTop)
        XCTAssertEqual(desktop.bottomPad, Layout.bottomPad)
        XCTAssertEqual(desktop.weekDaysVisible, Layout.weekDaysVisible)
        XCTAssertEqual(desktop.timelineBottom, Layout.tlBottomY(desktop.h))
        XCTAssertEqual(yearDayW(phone), monthDayW(phone, pin: 0, frac: 0))
    }

    func testShorteningTheTimelineKeepsTheSelectionUnlessTheUserScrolledAway() {
        let engine = CalendarEngine()
        let tall = view(669, 820), short = view(669, 310, top: 0, bottom: 0)
        engine.mainTz = "UTC"
        engine.setTouchViewport(tall)
        engine.year = 2026
        engine.focus = 11
        engine.daily.dom = 15
        engine.z = 3
        engine.pushChrome()
        let id = engine.createTimedEvent(year: 2026, month: 11, day: 15, startHour: 9, endHour: 10,
                                         title: "Harbor", color: "blue", anchorTz: "UTC")
        engine.select(id)
        let info = timelineInfo(engine.snapshotInput())
        engine.tlScroll = 8.5 * info.hourH
        engine.setTouchViewport(short)
        let folded = timelineInfo(engine.snapshotInput())
        XCTAssertLessThanOrEqual(folded.scroll, 9 * folded.hourH)
        XCTAssertGreaterThanOrEqual(folded.scroll + folded.viewH, 10 * folded.hourH)
        XCTAssertEqual(engine.selectedId, id)

        engine.setTouchViewport(tall)
        engine.tlScroll = 14 * info.hourH
        let before = timelineInfo(engine.snapshotInput())
        engine.setTouchViewport(short)
        let after = timelineInfo(engine.snapshotInput())
        XCTAssertEqual((after.scroll + after.viewH / 2) / after.hourH,
                       (before.scroll + before.viewH / 2) / before.hourH, accuracy: 0.01)
    }

    func testFoldingCancelsUnreleasedBoundaryPullsAtEveryZoom() {
        let cover = view(382, 678), book = view(455, 628)
        for level in 0 ... 3 {
            let engine = CalendarEngine()
            engine.setTouchViewport(cover)
            engine.year = 2026
            engine.focus = 0
            engine.week = engine.weekBounds.min
            engine.daily.dom = 1
            engine.z = CGFloat(level)
            engine.pushChrome()
            switch level {
            case 0:
                engine.setYearScroll(0)
                engine.beginYearScrollGesture()
                engine.setYearScroll(-160)
                XCTAssertTrue(engine.scroll.yearPull?.armed == true)
            case 1:
                engine.beginMonthGesture()
                engine.setMonthProgress(-160, pageH: cover.h)
                XCTAssertTrue(engine.scroll.monthPull?.armed == true)
            case 2:
                engine.beginWeekGesture()
                engine.setWeekProgress(-160, dayW: 100)
                XCTAssertTrue(engine.weekFlipArmed)
            default:
                engine.beginDayGesture()
                engine.setDayProgress(-160)
                XCTAssertTrue(engine.dayFlipArmed)
            }
            engine.setTouchViewport(book)
            XCTAssertFalse(engine.scroll.liveScrolling)
            XCTAssertNil(engine.scroll.yearPull)
            XCTAssertNil(engine.scroll.monthPull)
            XCTAssertNil(engine.scroll.weekPull)
            XCTAssertNil(engine.scroll.dayPull)
            XCTAssertEqual(engine.anim.monthFlipShift, 0)
            // A retiring ScrollView may report an extra end-of-drag after the resize.
            engine.endYearScrollGesture()
            engine.endMonthGesture()
            XCTAssertFalse(engine.endWeekGesture())
            XCTAssertFalse(engine.endDayGesture())
            XCTAssertFalse(engine.isFlipping || engine.isMonthFlipping || engine.isWeekFlipping || engine.isDayFlipping)
            XCTAssertEqual(engine.year, 2026)
            XCTAssertEqual(engine.focus, 0)
            XCTAssertEqual(engine.daily.dom, 1)
        }
    }

    func testReprojectQuarterMonthAndYearScrollDuringResize() {
        let e = CalendarEngine()
        let a = view(486, 940), b = view(820, 720), wide = view(1210, 834)
        e.setTouchViewport(a)
        let x = 15.5 * yearDayW(a) - (a.w - Layout.labelW) / 2
        e.yearQX = [-10, x, yearQuarterMaxX(a) + 3, 0]
        e.monthQX = x
        e.scrollY = 670
        e.setTouchViewport(b)
        XCTAssertEqual(e.yearQX[0], 0)
        XCTAssertEqual(e.yearQX[2], yearQuarterMaxX(b))
        XCTAssertEqual(e.monthQX, e.yearQX[1])
        XCTAssertEqual((e.monthQX + (b.w - Layout.labelW) / 2) / yearDayW(b), 15.5, accuracy: 0.001)
        XCTAssertEqual(e.scrollY - b.yearTop + b.h / 2, 670 - a.yearTop + a.h / 2, accuracy: 0.001)
        e.scrollY = yearMaxScroll(b)
        e.setTouchViewport(wide)
        XCTAssertEqual(e.scrollY, yearMaxScroll(wide))
        XCTAssertEqual(e.monthQX, 0, accuracy: 0.001)
        XCTAssertTrue(e.yearQX.allSatisfy { abs($0) < 0.001 })
        e.setTouchViewport(view(0, 0))
        XCTAssertEqual(e.viewport, wide)
    }

    func testRotationThroughFullWidthRestoresEachStripAndHonorsLaterPans() {
        let e = CalendarEngine()
        let compact = view(440, 1010), full = view(1024, 1366)
        e.setTouchViewport(compact)
        let before: [CGFloat] = [0, 198, 806, yearQuarterMaxX(compact)]
        e.yearQX = before
        e.monthQX = 740
        for vp in [view(720, 1010), full, view(820, 1010), compact] {
            e.setTouchViewport(vp)
        }
        for q in before.indices {
            XCTAssertEqual(e.yearQX[q], before[q], accuracy: 0.01)
        }
        XCTAssertEqual(e.monthQX, 740, accuracy: 0.01)
        e.setMonthHScroll(260)
        e.setYearQuarterScroll(1, 302)
        e.setTouchViewport(full)
        e.setTouchViewport(compact)
        XCTAssertEqual(e.monthQX, 260, accuracy: 0.01)
        XCTAssertEqual(e.yearQX[1], 302, accuracy: 0.01)
    }

    func testWideMonthRemembersTappedColumnWhenDashboardOpens() {
        let e = CalendarEngine()
        let compact = view(440, 1010), full = view(1032, 1376)
        e.setTouchViewport(full)
        e.focus = 5
        e.carryQuarterIntoMonth(5, at: Layout.labelW + 24.5 * yearDayW(full))
        e.carryMonthIntoQuarter()
        e.setTouchViewport(compact)
        let target = 24.5 * yearDayW(compact) - (compact.w - Layout.labelW) / 2
        XCTAssertEqual(e.monthQX, target, accuracy: 0.01)
        XCTAssertEqual(e.yearQX[1], target, accuracy: 0.01)
    }

    func testInsetsStayContinuousDuringFreeformResize() {
        for width in 490 ... 710 {
            let a = view(CGFloat(width), 620)
            let b = view(CGFloat(width + 1), 620)
            XCTAssertLessThan(abs(a.yearTop - b.yearTop), 1)
        }
        for height in 440 ... 630 {
            let a = view(440, CGFloat(height))
            let b = view(440, CGFloat(height + 1))
            XCTAssertLessThan(abs(a.topPad - b.topPad), 1)
        }
    }

    func testOffscreenDayCannotAnchorPartialWeekZoom() {
        let engine = CalendarEngine()
        engine.year = 2026
        for width: CGFloat in [375, 600, 834] {
            let viewport = view(width, 800)
            engine.setTouchViewport(viewport)
            engine.focus = 6
            let first = 12
            let width = Int(viewport.weekDaysVisible)
            engine.week = CGFloat(first - 1 + firstDOW(engine.year, engine.focus)) / 7
            XCTAssertFalse(engine.weekContains(6, first - 1))
            XCTAssertTrue(engine.weekContains(6, first))
            XCTAssertTrue(engine.weekContains(6, first + width - 1))
            XCTAssertFalse(engine.weekContains(6, first + width))
            engine.week += 0.5 / 7
            XCTAssertTrue(engine.weekContains(6, first))
            XCTAssertTrue(engine.weekContains(6, first + width))
            XCTAssertFalse(engine.weekContains(6, first + width + 1))
        }
    }

    func testTodayNavigationAndArtworkUseTheCalendarsTimeZone() {
        let engine = CalendarEngine()
        engine.setTouchViewport(view(375, 800))
        engine.now = DeadlineTZ.instant(2025, 11, 31, 14.25)
        engine.mainTz = "Pacific/Kiritimati"
        engine.year = 2026
        engine.focus = 4
        engine.daily.dom = 30
        engine.z = 0
        engine.goToCurrent("year")
        engine.pushChrome()
        XCTAssertEqual(engine.focus, 0)
        XCTAssertEqual(engine.daily.dom, 1)
        XCTAssertEqual(engine.newEntry().startISO, "2026-01-01")
        var scene = engine.snapshotInput()
        scene.scrollY = 0
        let dates = buildScene(scene).items.filter { $0.kind == .dayLabel && $0.today }
        XCTAssertTrue(dates.contains { $0.text == "1" })
        engine.week = engine.weekFor(dom: 1)
        XCTAssertTrue(engine.weekContainsToday())
        engine.mainTz = "America/Los_Angeles"
        XCTAssertFalse(engine.weekContainsToday())
    }

    func testTodayFromDecemberYearEdgeCentresCurrentHourEvenWithoutVisibleTimeline() throws {
        for width: CGFloat in [375, 620, 880] {
            let engine = CalendarEngine()
            engine.mainTz = "UTC"
            engine.now = DeadlineTZ.instant(2026, 11, 18, 15.25)
            engine.year = 2026
            engine.focus = 11
            engine.z = 0
            engine.setTouchViewport(view(width, 670))
            engine.scrollY = yearMaxScroll(engine.viewport)
            XCTAssertEqual(timelineInfo(engine.snapshotInput()).viewH, 0)
            engine.goToCurrent("day")
            XCTAssertEqual(engine.chrome.level, 3)
            XCTAssertTrue(engine.weekContainsToday())
            XCTAssertEqual(try XCTUnwrap(engine.anim.zoomAnchorHour), 15.25, accuracy: 0.01)
            engine.z = 3
            engine.applyZoomAnchor(at: 3)
            let timeline = timelineInfo(engine.snapshotInput())
            XCTAssertEqual((timeline.scroll + timeline.viewH / 2) / timeline.hourH, 15.25, accuracy: 0.01)
        }
    }

    func testCurrentDateUsesDestinationYearAndResetsHorizontalMonthScroll() throws {
        let narrow = view(440, 820)
        for width: CGFloat in [440, 600, 834] {
            let e = CalendarEngine()
            e.setTouchViewport(view(width, 820))
            e.year = 2026
            e.z = 3
            e.now = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2028, month: 2, day: 29, hour: 12)))
            e.goToCurrent("week")
            let target = CGFloat(firstDOW(2028, 1) + 28) + 0.5
            XCTAssertTrue(e.week * 7 < target && target < e.week * 7 + e.viewport.weekDaysVisible)
            XCTAssertEqual(e.chrome.level, 2)
            e.setTouchViewport(narrow)
            e.monthQX = 0
            e.goToCurrent("month")
            XCTAssertEqual(e.chrome.level, 1)
            XCTAssertEqual(e.monthQX, yearQuarterMaxX(narrow), accuracy: 0.01)
        }
    }

    func testDriverAndWeekBoundsAgreeAcrossAllMonthShapes() {
        let e = CalendarEngine()
        for y in 2024 ... 2031 {
            e.year = y
            for m in 0 ..< 12 {
                e.focus = m
                for width: CGFloat in [390, 600, 834] {
                    let vp = view(width, 920)
                    e.setTouchViewport(vp)
                    let slots = vp.weekSlots(year: y, month: m)
                    XCTAssertEqual(e.weekBounds.min * 7, CGFloat(slots.lowerBound), accuracy: 0.001)
                    XCTAssertEqual(e.weekBounds.max * 7 + vp.weekDaysVisible,
                                   CGFloat(slots.upperBound), accuracy: 0.001)
                    if vp.weekDaysVisible < 7 {
                        XCTAssertEqual(slots.lowerBound, firstDOW(y, m))
                        XCTAssertEqual(slots.count, daysInMonth(y, m))
                    } else {
                        XCTAssertEqual(slots.count, 7 * weeksInMonth(y, m))
                    }
                    for d in 1 ... daysInMonth(y, m) {
                        let start = e.weekFor(dom: d) * 7
                        let dayCenter = CGFloat(firstDOW(y, m) + d) - 0.5
                        XCTAssertTrue(dayCenter > start && dayCenter < start + vp.weekDaysVisible)
                    }
                }
            }
        }
    }

    func testDayAndWeekRemainAnchoredWithNewDrivers() {
        let e = CalendarEngine()
        e.hasDailyDashboard = false
        let wide = view(1194, 834), narrow = view(440, 1010)
        e.setTouchViewport(wide)
        e.demoGoToWeek(month: 7, week: 2)
        e.tlScroll = 200
        let before = timelineInfo(e.snapshotInput())
        e.setTouchViewport(narrow)
        let after = timelineInfo(e.snapshotInput())
        XCTAssertEqual((before.scroll + before.viewH / 2) / before.hourH,
                       (after.scroll + after.viewH / 2) / after.hourH, accuracy: 0.001)
        XCTAssertEqual(e.week * 7 + narrow.weekDaysVisible / 2, 17.5, accuracy: 0.001)
        XCTAssertEqual(e.chrome.level, 2)
        e.z = 3
        e.daily.dom = 31
        e.pushChrome()
        e.setTouchViewport(wide)
        XCTAssertEqual(e.daily.frac, 1)
        XCTAssertEqual(e.week, e.weekFor(dom: 31))
        e.setTouchViewport(narrow)
        XCTAssertEqual(e.week, e.weekBounds.max, accuracy: 0.001)
        XCTAssertEqual(e.chrome.dailyDom, 31)
        XCTAssertEqual(e.chrome.level, 3)
        XCTAssertEqual(e.focus, 7)
    }
}
