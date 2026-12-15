// The edge "now" tag is a CLICK TARGET: hovering it reports hover.overNowTag (mild tag
// styling) + the pointing-hand cursor, and clicking glides the timeline so the current time
// lands CENTERED. Real pointer path: nowEdgeTagRects → onHover/cursorHint/onPointerDown.

@testable import CalendarEngine
import CalendarGeometry
import XCTest

@MainActor
final class NowEdgeClickTests: XCTestCase {
    override func setUp() {
        super.setUp(); redirectStoreToTemp()
    }

    override func tearDown() {
        unsetenv("CC_DEMO_DATADIR"); super.tearDown()
    }

    /// A fixed Wednesday with a display clock independent of the Mac's local time.
    /// Use the two scroll limits so the tag is fully out of view in both directions.
    private func week(atUTC utcHour: CGFloat) -> CalendarEngine {
        let e = CalendarEngine()
        e.mainTz = "Asia/Tokyo"
        e.now = DeadlineTZ.instant(2026, 5, 17, utcHour)
        e.viewport = Viewport(w: 1200, h: 800)
        e.weekHourH = 60
        e.year = 2026
        e.z = 2
        e.focus = 5
        e.week = CGFloat((firstDOW(e.year, e.focus) + 16) / 7)
        return e
    }

    func testHoverAndClickOnNowTag() throws {
        try clickTag(atUTC: 0.25, displayedHour: 9.25)
        try clickTag(atUTC: 9.25, displayedHour: 18.25)
    }

    private func clickTag(atUTC utcHour: CGFloat, displayedHour nowFrac: CGFloat) throws {
        let e = week(atUTC: utcHour)
        e.demoScrollTimelineToHour(nowFrac < 12 ? 24 : 0)
        let g = e.snapshotInput()
        let rect = try XCTUnwrap(nowEdgeTagRects(g).first, "the edge 'now' tag is up")
        let p = CGPoint(x: rect.midX, y: rect.midY)

        // Hover: the tag reports its mild-hover flag and asks for the pointing hand.
        e.onHover(at: p)
        XCTAssertTrue(e.hover.overNowTag, "hover over the tag sets the styling flag")
        XCTAssertEqual(e.cursorHint(at: p), .pointer, "the tag is a click target → hand cursor")

        // Click: the timeline glides so 'now' sits centered in the viewport.
        e.onPointerDown(at: p)
        e.onPointerUp(at: p)
        let tween = try XCTUnwrap(e.anim.tlScrollTween, "the click starts a scroll glide")
        let tl = timelineInfo(g)
        let halfSpan = (tl.tlBottom - tl.tlTop) / tl.hourH / 2
        let expected = max(0, min(tl.maxScroll, (nowFrac - halfSpan) * tl.hourH))
        XCTAssertEqual(tween.to, expected, accuracy: tl.hourH / 20, "now lands mid-viewport")
    }

    func testNowTagBeatsOverlappingDeadlinePill() throws {
        // A deadline on TODAY scrolled out the same edge as "now": its mini pill and the "now"
        // tag sit beside the same column at the same edge y — overlapping. "now" must win.
        let e = week(atUTC: 9.25) // 18:15 in Tokyo
        _ = e.createDeadline(year: e.year, month: e.focus, day: 17, hour: 20,
                             title: "Clash", color: "red", anchorTz: e.mainTz)
        e.demoScrollTimelineToHour(0)
        let g = e.snapshotInput()
        let tagRect = try XCTUnwrap(nowEdgeTagRects(g).first, "the 'now' tag is up")
        let d = try XCTUnwrap(e.viewDeadlines().first)
        let pill = try XCTUnwrap(deadlineEdgeLabel(d, g), "the deadline pill is up")
        XCTAssertTrue(tagRect.intersects(pill.rect), "precondition: the two genuinely overlap")
        let p = CGPoint(x: pill.rect.midX, y: pill.rect.midY) // inside BOTH
        e.onHover(at: p)
        XCTAssertTrue(e.hover.overNowTag, "\"now\" wins the overlap")
        XCTAssertNil(e.hoveredEventId, "…so the deadline pill does NOT light up")
    }

    func testTagRectsEmptyWhileNowVisible() {
        let e = week(atUTC: 9.25)
        e.demoScrollTimelineToHour(18.25)
        XCTAssertTrue(nowLabelSpecs(e.snapshotInput()).contains { !$0.mini })
        XCTAssertTrue(nowEdgeTagRects(e.snapshotInput()).isEmpty,
                      "no tag (and so no click target) while the now-line is on-screen")
    }
}
