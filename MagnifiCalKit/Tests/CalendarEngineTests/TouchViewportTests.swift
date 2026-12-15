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
        for width: CGFloat in [716, 744, 768, 810, 820, 834, 1024, 1133, 1194, 1210, 1366, 1376] {
            let vp = view(width, 850)
            XCTAssertEqual(vp.weekDaysVisible, 7)
            XCTAssertGreaterThanOrEqual(yearDayW(vp), 32)
            if width >= 1040 {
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
