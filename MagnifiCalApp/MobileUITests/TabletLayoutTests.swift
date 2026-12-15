#if targetEnvironment(simulator)
    import UIKit
    import XCTest

    /// The fixture is staged in the demo store. No account, remote fetch or real calendar is used.
    @MainActor
    final class TabletLayoutTests: XCTestCase {
        private let app = XCUIApplication()

        private func launch(_ payload: String, size: UIContentSizeCategory = .large) throws {
            try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Requires an iPad destination")
            continueAfterFailure = false
            XCUIDevice.shared.orientation = .portrait
            app.launchEnvironment["CC_DEMO"] = "bench-idle"
            app.launchEnvironment["CC_BENCH_PAYLOAD"] = payload
            app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                   "-UIPreferredContentSizeCategoryName", size.rawValue]
            app.launch()
            XCTAssertTrue(app.buttons["dashboard"].waitForExistence(timeout: 10))
        }

        private func checkTarget(_ button: XCUIElement, in frame: CGRect,
                                 file: StaticString = #filePath, line: UInt = #line) {
            let id = button.identifier
            XCTAssertTrue(button.isHittable, id, file: file, line: line)
            XCTAssertTrue(frame.contains(button.frame), id, file: file, line: line)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44, id, file: file, line: line)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, id, file: file, line: line)
        }

        private func checkToolbar(in viewport: XCUIElement) {
            for id in ["today", "dashboard", "calendar-more", "new-event"] {
                checkTarget(app.buttons[id].firstMatch, in: viewport.frame)
            }
        }

        func testDashboardScalesWithTextSize() throws {
            var priorTitleHeight: CGFloat = 0
            var priorTabWidth: CGFloat = 0
            for size in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge] {
                try launch("empty", size: size)
                if app.frame.width < 820 {
                    rotate(.landscapeLeft)
                }
                let canvas = app.otherElements["calendar.viewport"]
                app.buttons["dashboard"].tap()
                let dock = app.otherElements["dashboard.dock"]
                XCTAssertTrue(dock.waitForExistence(timeout: 5))
                checkToolbar(in: canvas)
                checkTarget(app.buttons["calendar.year"].firstMatch, in: canvas.frame)
                let heading = app.staticTexts["dashboard.title"].frame
                XCTAssertGreaterThan(heading.height, priorTitleHeight)
                priorTitleHeight = heading.height
                let bounds = CGRect(x: canvas.frame.maxX, y: app.frame.minY,
                                    width: app.frame.maxX - canvas.frame.maxX, height: app.frame.height)
                XCTAssertTrue(bounds.contains(heading))
                for id in ["TODO", "PROJ", "NOTE"] {
                    let tab = app.buttons[id]
                    checkTarget(tab, in: bounds)
                    XCTAssertFalse(heading.intersects(tab.frame))
                }
                let note = app.buttons["NOTE"]
                XCTAssertGreaterThan(note.frame.width, priorTabWidth)
                priorTabWidth = note.frame.width
                note.tap()
                let edit = app.buttons["edit-scope-note"]
                XCTAssertTrue(edit.waitForExistence(timeout: 4))
                checkTarget(edit, in: bounds)
                capture("Dashboard-" + size.rawValue)
                app.terminate()
            }
            XCUIDevice.shared.orientation = .portrait
        }

        func testAccessibleDaySurvivesCancelledSearchAndNoteEditing() throws {
            try launch("empty", size: .accessibilityExtraExtraExtraLarge)
            defer { XCUIDevice.shared.orientation = .portrait }
            let canvas = app.otherElements["calendar.viewport"]
            app.buttons["today"].tap()
            app.buttons["dashboard"].tap()
            XCTAssertTrue(app.staticTexts["DAILY DASHBOARD"].waitForExistence(timeout: 5))
            let title = app.staticTexts["dashboard.title"]
            let date = title.label
            let note = app.buttons["NOTE"]
            note.tap()
            capture("Accessible-day-portrait")
            if app.otherElements["dashboard.dock"].exists {
                checkToolbar(in: canvas)
                let back = app.buttons["calendar.back"]
                if canvas.frame.width < 500 || back.exists {
                    checkTarget(back, in: canvas.frame)
                }
            }
            rotate(.landscapeLeft)
            XCTAssertTrue(app.otherElements["dashboard.dock"].waitForExistence(timeout: 5))
            XCTAssertEqual(title.label, date)
            XCTAssertTrue(note.isSelected)
            checkToolbar(in: canvas)
            capture("Accessible-day-landscape")

            app.buttons["calendar-more"].tap()
            app.buttons["Find or go to date"].tap()
            let close = app.buttons["Close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            close.tap()
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            XCTAssertTrue(note.isSelected)
            XCTAssertEqual(title.label, date)

            app.buttons["edit-scope-note"].tap()
            let field = app.textViews["note-text"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText("Board at noon")
            let keyboard = app.keyboards.firstMatch
            for action in [app.buttons["note-save"], app.buttons["Cancel"]] {
                XCTAssertTrue(action.isHittable)
                XCTAssertTrue(app.frame.contains(action.frame))
                if keyboard.exists {
                    XCTAssertFalse(action.frame.intersects(keyboard.frame))
                }
            }
            capture("Accessible-note-keyboard")
            app.buttons["note-save"].tap()
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            XCTAssertEqual(title.label, date)
            XCTAssertTrue(note.isSelected)
            app.buttons["edit-scope-note"].tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, "Board at noon")
            app.buttons["Cancel"].tap()
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            XCTAssertEqual(title.label, date)
        }

        func testAccessibleNoteReflowsInNarrowWindow() throws {
            try launch("empty", size: .accessibilityExtraExtraExtraLarge)
            // Resize the actual iPadOS window. Use the starting screen's dimensions
            // to verify that restoring it takes us back to the same workspace.
            let portrait = XCUIScreen.main.screenshot().image.size
            let proSizes = [CGSize(width: 834, height: 1210), CGSize(width: 1032, height: 1376)]
            try XCTSkipUnless(proSizes.contains(portrait),
                              "Requires an 11- or 13-inch M4 or M5 iPad Pro simulator, found \(portrait)")
            restoreFullScreen(CGRect(origin: .zero, size: portrait))
            let full = CGRect(x: 0, y: 0, width: portrait.height, height: portrait.width)
            let window = app.windows.firstMatch
            XCUIDevice.shared.orientation = .landscapeLeft
            restoreFullScreen(full)
            defer {
                if app.frame != full {
                    maximize(full)
                }
                rotate(.portrait)
            }

            app.buttons["today"].tap()
            app.buttons["dashboard"].tap()
            let heading = app.staticTexts["dashboard.title"]
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            let date = heading.label
            app.buttons["NOTE"].tap()
            let edit = app.buttons["edit-scope-note"]
            edit.tap()
            let field = app.textViews["note-text"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            let draft = "Arrive by 10"
            field.typeText(draft)
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists {
                keyboard.coordinate(withNormalizedOffset: CGVector(dx: 0.955, dy: 0.9)).tap()
            }

            // Start the resize after the keyboard animation. iPadOS may keep
            // an offscreen keyboard in the accessibility hierarchy.
            XCTAssertTrue(app.buttons["Attach"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 0.994, dy: 0.994))
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.61, dy: 0.91))
            corner.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
            try XCTSkipUnless(app.frame != full, "Requires resizable iPad windows")
            XCTAssertTrue(app.wait(for: \.frame.width, toEqual: 375, timeout: 5))
            XCTAssertEqual(field.value as? String, draft)
            let todo = app.buttons["To-do"].firstMatch
            let attach = app.buttons["Attach"].firstMatch
            checkTarget(todo, in: window.frame)
            checkTarget(attach, in: window.frame)
            XCTAssertGreaterThanOrEqual(attach.frame.minY, todo.frame.maxY)
            capture("Narrow-note")
            app.buttons["note-save"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            XCTAssertEqual(heading.label, date)
            XCTAssertTrue(app.buttons["NOTE"].isSelected)
            let close = app.buttons["dashboard.close"]
            checkTarget(close, in: window.frame)
            capture("Narrow-dashboard")
            close.tap()
            XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
            checkTarget(app.buttons["calendar.back"], in: window.frame)
            checkToolbar(in: window)

            // A large sheet can cover the window controls. Expand the calendar
            // first, then confirm the dashboard docks before restoring portrait.
            maximize(full)
            app.buttons["dashboard"].tap()
            XCTAssertTrue(app.otherElements["dashboard.dock"].waitForExistence(timeout: 5))
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            XCTAssertEqual(heading.label, date)
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            edit.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, draft)
            app.buttons["Cancel"].tap()
            XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        }

        func testRotationAndDashboard() throws {
            try launch("display")
            defer { XCUIDevice.shared.orientation = .portrait }
            let dashboard = app.buttons["dashboard"]
            let dock = app.otherElements["dashboard.dock"]
            let canvas = app.otherElements["calendar.viewport"]
            let note = app.buttons["NOTE"]
            let title = app.staticTexts["dashboard.title"]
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
            checkToolbar(in: canvas)
            capture("Dock-in-landscape")
            let originalScope = title.label
            note.tap()
            XCTAssertTrue(note.isSelected)

            // Mini and older iPads cross the sheet/dock boundary when turned upright.
            rotate(.portrait)
            if portraitWidth >= 820 {
                XCTAssertTrue(dock.waitForExistence(timeout: 4))
                XCTAssertGreaterThanOrEqual(canvas.frame.width, 440)
                checkToolbar(in: canvas)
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

        private func maximize(_ frame: CGRect, file: StaticString = #filePath, line: UInt = #line) {
            // The status bar can sit above the window controls when a resized
            // window touches the top of the display. Locate them from the canvas.
            let window = app.windows.firstMatch
            if #available(iOS 27, *) {
                let viewport = app.otherElements["calendar.viewport"].firstMatch
                let titleY = viewport.frame.minY - window.frame.minY - 17
                window.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: 40, dy: titleY)).tap()
                let zoom = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Zoom"]
                XCTAssertTrue(zoom.waitForExistence(timeout: 4), file: file, line: line)
                zoom.tap()
            } else {
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.017)).doubleTap()
            }
            XCTAssertTrue(app.wait(for: \.frame, toEqual: frame, timeout: 5),
                          "Expected full-screen \(frame), found \(app.frame)", file: file, line: line)
        }

        private func restoreFullScreen(_ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
            if app.wait(for: \.frame, toEqual: expected, timeout: 3) { return }
            // iPadOS remembers a smaller landscape window across launches
            // after the resize exercise, even when portrait starts full-screen.
            let actual = app.frame
            if actual.width < expected.width, actual.height <= expected.height {
                maximize(expected, file: file, line: line)
            } else {
                XCTAssertEqual(actual, expected, "Unexpected window after rotation", file: file, line: line)
            }
        }

        private func rotate(_ orientation: UIDeviceOrientation, file: StaticString = #filePath, line: UInt = #line) {
            let before = app.frame
            XCUIDevice.shared.orientation = orientation
            let after = CGRect(origin: before.origin, size: CGSize(width: before.height, height: before.width))
            restoreFullScreen(after, file: file, line: line)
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
            // A restored iPadOS window can be visible before it owns keyboard
            // focus. Interact once with the calendar before exercising shortcuts.
            let today = app.buttons["today"]
            checkTarget(today, in: app.frame)
            today.tap()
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
            let month = viewport.buttons["calendar.month"]
            let week = viewport.buttons["calendar.week"]
            let day = viewport.staticTexts["calendar.day"]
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
            let focusedDay = try XCTUnwrap(day.label.split(separator: " ").last.flatMap { Int($0) })
            rotate(.landscapeLeft)
            app.buttons["dashboard"].tap()
            XCTAssertTrue(app.otherElements["dashboard.dock"].waitForExistence(timeout: 4))
            XCTAssertEqual(day.label.split(separator: " ").last.flatMap { Int($0) }, focusedDay)
            XCTAssertEqual(month.label, focusedMonth)
            checkTarget(month, in: viewport.frame)
            checkTarget(week, in: viewport.frame)
            capture("Day-with-dashboard")
            point(0.76, 0.55).press(forDuration: 0.12, thenDragTo: point(0.10, 0.55))
            let next = NSPredicate(format: "identifier == %@ AND label ENDSWITH %@",
                                   "calendar.day", ", \(focusedDay + 1)")
            XCTAssertTrue(viewport.staticTexts.matching(next).firstMatch.waitForExistence(timeout: 4))
            point(0.42, 0.76).press(forDuration: 0.12, thenDragTo: point(0.42, 0.40))
            XCTAssertEqual(day.label.split(separator: " ").last.flatMap { Int($0) }, focusedDay + 1)
            viewport.pinch(withScale: 0.33, velocity: -2)
            XCTAssertTrue(day.waitForNonExistence(timeout: 4))
            XCTAssertTrue(week.exists)
            XCTAssertEqual(month.label, focusedMonth)
            capture("Week-after-pinch")
        }
    }
#endif
