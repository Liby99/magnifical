import CalendarGeometry
import XCTest

final class TouchWorkspaceTests: XCTestCase {
    private func workspace(_ w: CGFloat, _ h: CGFloat, fold: CGRect? = nil, inside: Bool = true,
                           camera: CGRect? = nil, panel: Bool = false, compact: Bool = false) -> TouchWorkspace {
        TouchWorkspace(size: CGSize(width: w, height: h), compactHeight: compact,
                       hasDivision: inside, activeDivision: fold, occlusions: [camera].compactMap { $0 },
                       showPanel: panel)
    }

    private func assertFits(_ plan: TouchWorkspace, keepingClear of: [CGRect] = [],
                            file: StaticString = #filePath, line: UInt = #line) {
        let areas = [plan.calendar, plan.accessory, plan.actions].compactMap { $0 }
        for (i, rect) in areas.enumerated() {
            XCTAssertFalse(rect.isEmpty, file: file, line: line)
            XCTAssertTrue(plan.bounds.contains(rect), file: file, line: line)
            for other in Array(areas.dropFirst(i + 1)) + of {
                XCTAssertTrue(rect.intersection(other).isEmpty, "\(rect) crosses \(other)", file: file, line: line)
            }
        }
        if let actions = plan.actions {
            XCTAssertGreaterThanOrEqual(actions.width, 44, file: file, line: line)
            XCTAssertGreaterThanOrEqual(actions.height, 176, file: file, line: line)
        }
    }

    func testUninterruptedDisplaysAreNotInferredFromSize() throws {
        let tablet = workspace(1040, 800, inside: false, panel: true)
        XCTAssertEqual(tablet.arrangement, .standard)
        XCTAssertEqual(try XCTUnwrap(tablet.accessory).width, 380)
        XCTAssertFalse(tablet.topBreadcrumb)
        XCTAssertNil(tablet.actions)
        XCTAssertFalse(tablet.canInspectInline)
        assertFits(tablet)
        let phone = workspace(1040, 800, inside: false, panel: true, compact: true)
        XCTAssertNil(phone.accessory)
        XCTAssertEqual(phone.calendar, phone.bounds)
        let island = CGRect(x: 120, y: -8, width: 142, height: 51)
        XCTAssertEqual(workspace(393, 776, inside: false, camera: island).arrangement, .standard)
    }

    func testOuterCornerCameraLeavesFullSizedControlsBelowIt() throws {
        for camera in [CGRect(x: 332, y: -8, width: 67, height: 62),
                       CGRect(x: -10, y: -4, width: 66, height: 48)] {
            let plan = workspace(390, 726, inside: false, camera: camera)
            XCTAssertEqual(plan.arrangement, .cornerCamera)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(plan.actions).minY, camera.maxY)
            XCTAssertNil(plan.accessory)
            XCTAssertFalse(plan.canDockDashboard)
            assertFits(plan, keepingClear: [camera])
        }
    }

    func testStatusAreaAlreadyOutsideTheCalendarUsesTheAdjacentEdge() throws {
        for side in [TouchWorkspace.Side.leading, .trailing] {
            let plan = TouchWorkspace(size: CGSize(width: 382, height: 644), compactHeight: false,
                                      hasDivision: false, activeDivision: nil, occlusions: [],
                                      showPanel: false, systemSide: side)
            XCTAssertTrue(plan.topBreadcrumb)
            let actions = try XCTUnwrap(plan.actions)
            XCTAssertEqual(actions.minX, side == .leading ? 0 : plan.calendar.maxX)
            XCTAssertEqual(plan.calendar.width + actions.width, plan.bounds.width)
            assertFits(plan)
        }
    }

    func testExistingInspectorReservesSpaceOnReturnToASingleDisplay() throws {
        for inside in [true, false] {
            let plan = TouchWorkspace(size: inside ? CGSize(width: 669, height: 842) : CGSize(width: 382, height: 642),
                                      compactHeight: false, hasDivision: inside, activeDivision: nil,
                                      occlusions: [], showPanel: true, keepingInspector: true)
            assertFits(plan)
            XCTAssertFalse(plan.hasPermanentPanel)
            XCTAssertEqual(plan.calendar.maxY, try XCTUnwrap(plan.accessory).minY)
            XCTAssertGreaterThanOrEqual(plan.calendar.height, 288)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(plan.accessory).height, 192)
        }
    }

    func testBothFlatWindowsHaveNoSeam() throws {
        let flat = workspace(800, 600)
        XCTAssertEqual(flat.arrangement, .wide)
        XCTAssertTrue(flat.canInspectInline)
        XCTAssertNil(flat.accessory)
        XCTAssertEqual(flat.calendar.maxX, try XCTUnwrap(flat.actions).minX)
        let withDetails = workspace(800, 600, panel: true)
        XCTAssertEqual(withDetails.actions, flat.actions)
        XCTAssertEqual(withDetails.calendar.maxX, try XCTUnwrap(withDetails.accessory).minX)
        assertFits(withDetails)
        let tall = workspace(600, 800, panel: true)
        XCTAssertEqual(tall.arrangement, .tall)
        XCTAssertEqual(tall.calendar, tall.bounds)
        XCTAssertNil(tall.accessory)
        XCTAssertNil(tall.actions)
        XCTAssertFalse(tall.canInspectInline)
    }

    func testBookAndTabletopUseRealOffCenterFoldIncludingMargins() throws {
        let vertical = CGRect(x: 331.5, y: -20, width: 25, height: 750)
        let camera = CGRect(x: 743, y: -10, width: 38, height: 56)
        let book = workspace(776, 570, fold: vertical, camera: camera)
        XCTAssertEqual(book.arrangement, .book)
        XCTAssertTrue(book.hasPermanentPanel)
        XCTAssertTrue(book.canInspectInline)
        XCTAssertEqual(book.calendar.maxX, vertical.minX)
        XCTAssertEqual(try XCTUnwrap(book.accessory).minX, vertical.maxX)
        assertFits(book, keepingClear: [vertical, camera])
        let horizontal = CGRect(x: -10, y: 339, width: 610, height: 32.5)
        let tabletop = workspace(570, 776, fold: horizontal)
        XCTAssertEqual(tabletop.arrangement, .tabletop)
        XCTAssertTrue(tabletop.hasPermanentPanel)
        XCTAssertEqual(tabletop.calendar.maxY, horizontal.minY)
        XCTAssertEqual(try XCTUnwrap(tabletop.accessory).minY, horizontal.maxY)
        XCTAssertNil(tabletop.actions)
        assertFits(tabletop, keepingClear: [horizontal])
    }

    func testNarrowAndPartialOverlapsNeverStraddleTheFold() {
        for width in stride(from: 320, through: 1024, by: 32) {
            let w = CGFloat(width)
            for axis in [true, false] {
                let size = axis ? CGSize(width: w, height: 480) : CGSize(width: 480, height: w)
                for offset in stride(from: -16, through: width, by: 16) {
                    let rect = axis ? CGRect(x: CGFloat(offset), y: 0, width: 24, height: size.height)
                        : CGRect(x: 0, y: CGFloat(offset), width: size.width, height: 24)
                    let plan = workspace(size.width, size.height, fold: rect, panel: true)
                    assertFits(plan, keepingClear: [rect])
                    if plan.hasPermanentPanel {
                        XCTAssertNotNil(plan.accessory)
                        XCTAssertTrue(plan.canDockDashboard)
                    }
                }
            }
        }
    }

    func testControlInsetsDoNotShrinkTimelineTwice() {
        let window = TouchLayout(safeTop: 42, safeBottom: 18)
        let standard = workspace(390, 760, inside: false)
        XCTAssertEqual(standard.canvasInsets(window: window), window)
        let rail = workspace(760, 600).canvasInsets(window: window)
        let tall = workspace(600, 760).canvasInsets(window: window)
        XCTAssertEqual(rail.safeTop, 0)
        XCTAssertEqual(rail.safeBottom, 0)
        XCTAssertEqual(Viewport(w: 360, h: 550, touch: rail).timelineBottom,
                       Viewport(w: 360, h: 550, touch: tall).timelineBottom + 48)
    }

    func testWeeklyNoteStaysWithTheMajorityOfTheVisibleDays() {
        for width: CGFloat in [382, 620, 840] {
            let vp = Viewport(w: width, h: 680, touch: TouchLayout(safeTop: 0, safeBottom: 0))
            // Start each window between Sunday the 13th and Saturday the 19th.
            // A window showing Thursday through Saturday still belongs to the earlier week.
            for offset in 0 ... 6 {
                let scene = SceneInput(z: 2, focus: 11, week: 2 + CGFloat(offset) / 7, vp: vp,
                                       scrollY: 0, tlScroll: 0, now: Date(), year: 2026)
                let turn = weekDashTurn(scene)
                let majority = offset + Int(vp.weekDaysVisible) / 2 < 7 ? "2026-12-13" : "2026-12-20"
                XCTAssertEqual(turn.p < 0.5 ? turn.fromKey : turn.toKey, majority)
                XCTAssertEqual(vp.visibleWeekIndex(scene.week), majority == "2026-12-13" ? 2 : 3)
            }
        }
    }

    func testShortCalendarKeepsAllFourRowsTappableAndReclaimsTimelineSpace() throws {
        let touch = TouchLayout(safeTop: 0, safeBottom: 21)
        let vp = Viewport(w: 760, h: 402, touch: touch)
        XCTAssertEqual(vp.focusedTrackHeight, 26)
        XCTAssertEqual(focusGeom(vp).trackH, vp.focusedTrackHeight)
        // February 2026 begins on Sunday, so day one stays in view at every level.
        for z: CGFloat in [1, 1.5, 2, 2.5, 3] {
            let scene = SceneInput(z: z, focus: 1, week: 0, vp: vp, scrollY: 0, tlScroll: 0,
                                   now: Date(), year: 2026, daily: DailyState(dom: 1, frac: 1))
            let frame = frameFor(1, scene)
            XCTAssertEqual(frame.trackH, vp.focusedTrackHeight)
            let timeline = timelineInfo(scene)
            XCTAssertEqual(timeline.tlTop, vp.topPad + 4 * 26 + 18)
            XCTAssertEqual(timeline.viewH, vp.timelineBottom - vp.topPad - 4 * Layout.trackH - 18 + 56)
            for lane in 0 ..< 4 {
                let event = BandEvent(id: "test", year: 2026, month: 1, track: lane, startDay: 1,
                                      endDay: 1, title: "Harbor", color: "#204060")
                let rect = try XCTUnwrap(bandEventRect(event, scene))
                XCTAssertGreaterThanOrEqual(rect.h, 24)
                let rowTop = frame.bandY + CGFloat(lane) * frame.trackH
                XCTAssertGreaterThanOrEqual(rect.y, rowTop + 1)
                XCTAssertLessThanOrEqual(rect.y + rect.h, rowTop + frame.trackH - 1)
                let slot = try XCTUnwrap(bandSlotAtPoint(rect.x + rect.w / 2, rect.y + rect.h / 2, scene))
                XCTAssertEqual(slot.track, lane)
                XCTAssertEqual(slot.day, 1)
                XCTAssertEqual(slot.month, 1)
            }
        }
    }

    func testLanesInterpolateThroughZoomAndStayAlignedDuringPageTurns() {
        let touch = TouchLayout(safeTop: 0, safeBottom: 0, toolbarAtBottom: false)
        let vp = Viewport(w: 535, h: 380, touch: touch)
        XCTAssertEqual(vp.focusedTrackHeight, 33)
        XCTAssertEqual(Viewport(w: 535, h: 380).focusedTrackHeight, Layout.trackH)
        XCTAssertEqual(Viewport(w: 370, h: 810, touch: touch).focusedTrackHeight, Layout.trackH)
        var scene = SceneInput(z: 0, focus: 3, week: 0, vp: vp, scrollY: 0, tlScroll: 0, now: Date(), year: 2026)
        XCTAssertEqual(frameFor(3, scene).trackH, Layout.trackH)
        scene.z = 0.5
        XCTAssertEqual(frameFor(3, scene).trackH, (Layout.trackH + vp.focusedTrackHeight) / 2)
        XCTAssertEqual(frameFor(4, scene).trackH, Layout.trackH)
        scene.z = 1
        XCTAssertEqual(timelineInfo(scene).viewH, 180)
        for direction in [-1, 1] {
            let turn = PageAnim(dir: direction, p: 0.3)
            XCTAssertEqual(frameFor(3, scene, anim: turn).trackH, vp.focusedTrackHeight)
            XCTAssertEqual(frameFor(3 + direction, scene, anim: turn).trackH, vp.focusedTrackHeight)
        }
    }
}
