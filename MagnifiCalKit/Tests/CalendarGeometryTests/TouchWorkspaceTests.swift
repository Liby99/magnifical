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
}
