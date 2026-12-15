#if targetEnvironment(simulator)
    import UIKit
    import XCTest

    /// The fixture is staged in the demo store. No account, remote fetch or real calendar is used.
    @MainActor
    final class TabletLayoutTests: XCTestCase {
        private let app = XCUIApplication()

        private func launch(_ payload: String) throws {
            try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires an iPad destination")
            continueAfterFailure = false
            XCUIDevice.shared.orientation = .portrait
            app.launchEnvironment["CC_DEMO"] = "bench-idle"
            app.launchEnvironment["CC_BENCH_PAYLOAD"] = payload
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            XCTAssertTrue(app.buttons["dashboard"].waitForExistence(timeout: 10))
        }

        func testRotationAndDashboard() throws {
            try launch("display")
            defer { XCUIDevice.shared.orientation = .portrait }
            let dashboard = app.buttons["dashboard"]
            let dock = app.otherElements["dashboard.dock"]
            let canvas = app.otherElements["calendar.viewport"]
            let note = app.buttons["NOTE"]
            let title = app.staticTexts["dashboard.title"]
            func checkToolbar() {
                for id in ["today", "dashboard", "calendar-more", "new-event"] {
                    let button = app.buttons[id].firstMatch
                    XCTAssertTrue(button.isHittable, id)
                    XCTAssertTrue(canvas.frame.contains(button.frame), id)
                    XCTAssertGreaterThanOrEqual(button.frame.width, 44, id)
                    XCTAssertGreaterThanOrEqual(button.frame.height, 44, id)
                }
            }
            XCTAssertTrue(canvas.waitForExistence(timeout: 4))
            XCTAssertLessThan(app.frame.width, app.frame.height)
            let portraitWidth = app.frame.width

            rotate(.landscapeLeft)
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            let landscapeWidth = app.frame.width
            dashboard.tap()
            XCTAssertTrue(dock.waitForExistence(timeout: 4))
            XCTAssertTrue(title.exists)
            XCTAssertTrue(note.isHittable)
            XCTAssertGreaterThanOrEqual(note.frame.width, 44)
            XCTAssertGreaterThanOrEqual(note.frame.height, 44)
            XCTAssertLessThan(canvas.frame.width, landscapeWidth)
            // The accessibility frame is the union of the panel's children, inset by its padding.
            XCTAssertGreaterThanOrEqual(dock.frame.minX, canvas.frame.maxX - 1)
            XCTAssertLessThanOrEqual(dock.frame.minX, canvas.frame.maxX + 36)
            XCTAssertGreaterThanOrEqual(canvas.frame.width, 440)
            XCTAssertLessThanOrEqual(dock.frame.maxX, app.frame.maxX + 1)
            checkToolbar()
            capture("Dock-in-landscape")
            let originalScope = title.label
            note.tap()
            XCTAssertTrue(note.isSelected)

            // Mini and older iPads cross the sheet/dock boundary when turned upright.
            rotate(.portrait)
            if portraitWidth >= 820 {
                XCTAssertTrue(dock.waitForExistence(timeout: 4))
                XCTAssertGreaterThanOrEqual(canvas.frame.width, 440)
                checkToolbar()
            } else {
                XCTAssertTrue(dock.waitForNonExistence(timeout: 4))
            }
            XCTAssertTrue(note.waitForExistence(timeout: 4))
            XCTAssertTrue(note.isSelected)
            XCTAssertEqual(title.label, originalScope)
            capture("Dashboard-in-portrait")

            rotate(.landscapeRight)
            XCTAssertTrue(dock.waitForExistence(timeout: 4))
            XCTAssertTrue(note.isSelected)
            XCTAssertEqual(title.label, originalScope)
            dashboard.tap()
            XCTAssertTrue(dock.waitForNonExistence(timeout: 4))
            XCTAssertEqual(canvas.frame.width, landscapeWidth, accuracy: 1)
        }

        private func capture(_ name: String) {
            // app.screenshot() can apply the initial portrait crop to a rotated window.
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        private func rotate(_ orientation: UIDeviceOrientation) {
            let before = app.frame
            XCUIDevice.shared.orientation = orientation
            let after = CGRect(origin: before.origin, size: CGSize(width: before.height, height: before.width))
            XCTAssertTrue(app.wait(for: \.frame, toEqual: after, timeout: 5))
        }

        func testNoteDraftSurvivesRotationAndSaves() throws {
            try launch("empty")
            defer { XCUIDevice.shared.orientation = .portrait }
            rotate(.landscapeLeft)
            app.buttons["dashboard"].tap()
            let note = app.buttons["NOTE"]
            XCTAssertTrue(note.waitForExistence(timeout: 4))
            note.tap()
            let edit = app.buttons["edit-scope-note"]
            let field = app.textViews["note-text"].firstMatch
            let save = app.buttons["note-save"]
            edit.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            let text = "Keep the blue folder"
            field.tap()
            field.typeText(text)
            rotate(.portrait)
            capture("Note-in-portrait")
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            XCTAssertEqual(field.value as? String, text)
            save.tap()

            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            edit.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            XCTAssertEqual(field.value as? String, text)
            // Tap the end of the first line. The center of the field can be below all text.
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.1)).tap()
            let suffix = " on the table"
            field.typeText(suffix)
            XCTAssertEqual(field.value as? String, text + suffix)
            rotate(.landscapeRight)
            capture("Note-in-landscape")
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            XCTAssertEqual(field.value as? String, text + suffix)
            save.tap()
            XCTAssertTrue(app.otherElements["dashboard.dock"].waitForExistence(timeout: 5))
            XCTAssertTrue(note.isSelected)
            edit.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            XCTAssertEqual(field.value as? String, text + suffix)
            app.buttons["Cancel"].tap()
        }

        func testEntryDraftSurvivesRotationWithDashboardOpen() throws {
            try launch("empty")
            defer { XCUIDevice.shared.orientation = .portrait }
            rotate(.landscapeLeft)
            app.buttons["dashboard"].tap()
            XCTAssertTrue(app.otherElements["dashboard.dock"].waitForExistence(timeout: 4))
            app.buttons["new-event"].tap()
            let field = app.descendants(matching: .any)["entry-title"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            // The new entry already focuses its title. A second tap during the keyboard
            // transition can select a QuickType suggestion on a short landscape screen.
            let title = "Visit the ferry terminal"
            field.typeText(title)
            XCTAssertEqual(field.value as? String, title)
            capture("Entry-in-landscape")
            rotate(.portrait)
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            XCTAssertEqual(field.value as? String, title)
            capture("Entry-in-portrait")
            XCTAssertTrue(app.buttons["entry-save"].isEnabled)
            rotate(.landscapeRight)
            XCTAssertTrue(field.waitForExistence(timeout: 4))
            XCTAssertEqual(field.value as? String, title)
            app.buttons["Cancel"].tap()
            app.buttons["Discard changes"].tap()
            XCTAssertTrue(app.otherElements["dashboard.dock"].waitForExistence(timeout: 5))
        }

        func testPortraitDashboardReturnsAfterEntryDismissal() throws {
            try launch("empty")
            app.buttons["dashboard"].tap()
            let note = app.buttons["NOTE"]
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            note.tap()
            let scope = app.staticTexts["dashboard.title"].label
            let dock = app.otherElements["dashboard.dock"]
            let wasDocked = dock.exists

            // A medium iPad sheet leaves the calendar toolbar visible and interactive.
            let newEvent = app.buttons["new-event"]
            XCTAssertTrue(newEvent.isHittable)
            newEvent.tap()
            let title = app.descendants(matching: .any)["entry-title"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            app.buttons["Cancel"].tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 5))
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            XCTAssertTrue(note.isSelected)
            XCTAssertEqual(app.staticTexts["dashboard.title"].label, scope)
            XCTAssertEqual(dock.exists, wasDocked)
        }

        func testDashboardRestoresShortcutsAfterDiscard() throws {
            try launch("empty")
            defer { XCUIDevice.shared.orientation = .portrait }
            rotate(.landscapeLeft)
            app.typeKey("j", modifierFlags: .command)
            let dock = app.otherElements["dashboard.dock"]
            XCTAssertTrue(dock.waitForExistence(timeout: 5))
            let note = app.buttons["NOTE"]
            let scope = app.staticTexts["dashboard.title"].label
            note.tap()
            let edit = app.buttons["edit-scope-note"]
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            edit.tap()
            let field = app.textViews["note-text"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            let text = "Temporary directions"
            field.tap()
            field.typeText(text)
            app.buttons["Cancel"].tap()
            app.buttons["Keep editing"].tap()
            XCTAssertTrue(String(describing: field.value).contains(text))
            app.buttons["Cancel"].tap()
            app.buttons["Discard changes"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            XCTAssertTrue(note.isSelected)
            XCTAssertEqual(app.staticTexts["dashboard.title"].label, scope)
            edit.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertFalse(String(describing: field.value).contains(text))
            app.buttons["Cancel"].tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))

            // Once the note closes, keyboard commands should reach the calendar again.
            app.typeKey("n", modifierFlags: .command)
            let title = app.descendants(matching: .any)["entry-title"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            app.buttons["Cancel"].tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 5))
            XCTAssertTrue(note.isSelected)
            app.typeKey("j", modifierFlags: .command)
            XCTAssertTrue(dock.waitForNonExistence(timeout: 5))
        }

        func testZoomDayPagingAndPinchWithDashboard() throws {
            try launch("empty")
            defer { XCUIDevice.shared.orientation = .portrait }
            let viewport = app.otherElements["calendar.viewport"]
            let month = viewport.buttons.matching(NSPredicate(format: "label MATCHES '[A-Z][a-z]{2}'")).firstMatch
            let week = viewport.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wk '")).firstMatch
            let day = viewport.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]{1,2}'")).firstMatch
            func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
                viewport.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
            }

            // Start with an empty fixture so a double tap never opens a real event. A quarter
            // header can land at the midpoint, so allow a second tap one band farther down.
            point(0.53, 0.48).doubleTap()
            if !month.waitForExistence(timeout: 2) {
                point(0.53, 0.58).doubleTap()
            }
            XCTAssertTrue(month.waitForExistence(timeout: 4))
            let focusedMonth = month.label
            point(0.53, 0.45).doubleTap()
            XCTAssertTrue(week.waitForExistence(timeout: 4))
            capture("Week-in-portrait")
            point(0.53, 0.45).doubleTap()
            XCTAssertTrue(day.waitForExistence(timeout: 4))
            let focusedDay = try XCTUnwrap(Int(day.label))
            rotate(.landscapeLeft)
            app.buttons["dashboard"].tap()
            XCTAssertTrue(app.otherElements["dashboard.dock"].waitForExistence(timeout: 4))
            XCTAssertEqual(Int(day.label), focusedDay)
            XCTAssertEqual(month.label, focusedMonth)
            capture("Day-with-dashboard")
            point(0.76, 0.55).press(forDuration: 0.12, thenDragTo: point(0.10, 0.55))
            XCTAssertTrue(day.wait(for: \.label, toEqual: String(focusedDay + 1), timeout: 4))
            point(0.42, 0.76).press(forDuration: 0.12, thenDragTo: point(0.42, 0.40))
            XCTAssertEqual(Int(day.label), focusedDay + 1)
            viewport.pinch(withScale: 0.33, velocity: -2)
            XCTAssertTrue(day.waitForNonExistence(timeout: 4))
            XCTAssertTrue(week.exists)
            XCTAssertEqual(month.label, focusedMonth)
            capture("Week-after-pinch")
        }
    }
#endif
