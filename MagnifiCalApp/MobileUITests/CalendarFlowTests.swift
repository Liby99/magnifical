#if targetEnvironment(simulator)
    import UIKit
    import XCTest

    /// Always launch with a disposable synthetic store. Never use a signed-in calendar.
    @MainActor
    final class CalendarFlowTests: XCTestCase {
        private let app = XCUIApplication()

        override func setUp() async throws {
            continueAfterFailure = false
            XCUIDevice.shared.orientation = .portrait
            app.launchEnvironment["CC_DEMO"] = "bench-idle"
            app.launchEnvironment["CC_BENCH_PAYLOAD"] = "empty"
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            XCTAssertTrue(app.buttons["new-event"].waitForExistence(timeout: 15))
        }

        private func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }

        private func tap(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
            let target = app.buttons[name].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 6), "Missing \(name)", file: file, line: line)
            target.tap()
        }

        private func title(_ text: String) {
            let field = app.descendants(matching: .any)["entry-title"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(text)
        }

        private func find(_ text: String) {
            tap("calendar-more")
            tap("Find or go to date")
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(text)
            tap("search-result")
        }

        func testCreateFindEditDeleteUndo() {
            tap("new-event")
            title("Harbor visit")
            capture("New entry")
            tap("entry-save")
            find("Harbor")
            tap("entry-edit")
            title("Revised ")
            tap("entry-save")
            find("revised")
            XCTAssertTrue(app.buttons["entry-edit"].waitForExistence(timeout: 6))
            capture("Edited entry")
            tap("entry-delete")
            tap("Delete event")
            tap("calendar-more")
            tap("Undo")
            find("revised")
            XCTAssertTrue(app.buttons["entry-edit"].waitForExistence(timeout: 6))
            tap("entry-done")
        }

        func testDiscardDraft() {
            tap("new-event")
            title("Discard me")
            tap("Cancel")
            tap("Keep editing")
            XCTAssertTrue(app.buttons["entry-save"].isEnabled)
            tap("Cancel")
            tap("Discard changes")
            XCTAssertTrue(app.buttons["new-event"].waitForExistence(timeout: 5))
        }

        func testRestoreAfterRemoteRemovalRequiresConfirmationAndSurvivesRestart() {
            func relaunch(_ payload: String) {
                app.terminate()
                app.launchEnvironment["CC_BENCH_PAYLOAD"] = payload
                app.launch()
                XCTAssertTrue(app.buttons["calendar-more"].waitForExistence(timeout: 12))
            }
            relaunch("recovery")
            tap("calendar-more")
            tap("Calendars and sync")
            XCTAssertTrue(app.staticTexts["Field work"].waitForExistence(timeout: 5))
            for button in ["restore-calendar", "discard-recovery"] {
                XCTAssertGreaterThanOrEqual(app.buttons[button].frame.height, 44)
            }
            capture("Unsent calendar retained on this device")
            tap("discard-recovery")
            tap("Cancel")
            tap("restore-calendar")
            tap("Restore as new")
            XCTAssertTrue(app.buttons["restore-calendar"].waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["1 local item"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["Awaiting upload"].exists)
            capture("New calendar restored")
            relaunch("resume-test-store")
            find("Harbor check")
            XCTAssertTrue(app.staticTexts["Harbor check"].firstMatch.waitForExistence(timeout: 5))
        }

        func testProviderAccountsStayDisabledInDemo() {
            tap("calendar-more")
            tap("Calendars and sync")
            tap("provider-accounts")
            XCTAssertTrue(app.navigationBars["Calendar accounts"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Sign in"].exists)
            capture("Offline accounts")
        }

        private func dismissTabletExport(_ kind: String) {
            // The two-column iPad picker can reopen in a tag or read-only folder without
            // a Save button. Its filename distinguishes a fresh export from a stale sheet.
            let filename = app.textFields["DOCPicker.filenameTextField"].firstMatch
            XCTAssertTrue(filename.waitForExistence(timeout: 10))
            let expected = kind == "calendar" ? ["invite", "invite.ics"] : ["invitation", "invitation.eml"]
            let name = filename.value as? String ?? ""
            XCTAssertTrue(expected.contains(name), "Files proposed '\(name)' for the \(kind) export")
            capture("Export " + kind)

            // Files lives in a separate process. Its top-left Cancel reports a valid
            // frame even when XCTest reports both it and the covered composer as unhittable.
            // The 13-inch picker is wider but starts below the covered invitation sheet.
            let controls = app.buttons.matching(identifier: "Cancel").allElementsBoundByAccessibilityElement
            let frames = controls.filter { $0.identifier != "invite-cancel" }.map(\.frame).filter { !$0.isEmpty }
            guard let close = frames.min(by: { $0.minX < $1.minX }) else {
                XCTFail("Missing Files picker close button")
                return
            }
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: close.midX - app.frame.minX, dy: close.midY - app.frame.minY)).tap()
            XCTAssertTrue(filename.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons["invite-export-email"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        }

        /// A dedicated simulator has no Mail account. Compose must preserve
        /// the typed fields and offer a calendar export without SMTP setup.
        func testInvitationWithMailUnavailable() {
            tap("new-event")
            title("Studio")
            tap("entry-save")
            find("Studio")
            tap("invite-guests")
            let recipient = app.descendants(matching: .any)["invite-to"].firstMatch
            XCTAssertTrue(recipient.waitForExistence(timeout: 6))
            recipient.tap()
            recipient.typeText("Alex <alex@example.invalid>")
            capture("Compose for Apple Mail")
            tap("invite-compose")
            let alert = app.alerts["Check invitation"]
            XCTAssertTrue(alert.waitForExistence(timeout: 6))
            let reason = NSPredicate(format: "label CONTAINS 'Apple Mail'")
            XCTAssertTrue(alert.staticTexts.containing(reason).firstMatch.exists)
            alert.buttons["OK"].tap()
            tap("invite-review")
            XCTAssertTrue(app.buttons["invite-export-calendar"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["invite-export-email"].exists)
            XCTAssertFalse(app.buttons["invite-send"].exists)
            let body = app.staticTexts["invite-preview"].label
            XCTAssertTrue(body.contains("Guests:") && body.contains("Alex · alex@example.invalid"))
            XCTAssertTrue(body.contains("When:"))
            XCTAssertFalse(body.contains("Location:"))
            capture("Calendar attachment without an organizer")
        }

        func testInvitationSeriesScopeAndUpdate() {
            tap("new-event")
            title("Seminar")
            if !app.buttons["entry-repeat"].firstMatch.isHittable {
                app.collectionViews.firstMatch.swipeUp()
            }
            tap("entry-repeat")
            tap("Weekly")
            tap("entry-save")
            find("Seminar")
            tap("invite-guests")
            let recipient = app.descendants(matching: .any)["invite-to"].firstMatch
            XCTAssertTrue(recipient.waitForExistence(timeout: 6))
            recipient.tap()
            recipient.typeText("Jamie <jamie@example.invalid>")
            capture("Invite to a series")
            tap("This date")
            tap("invite-review")
            let preview = app.staticTexts["invite-preview"].firstMatch
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            XCTAssertFalse(preview.label.contains("Weekly"))
            tap("invite-back")
            tap("Entire series")
            tap("invite-review")
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            XCTAssertTrue(preview.label.contains("Weekly"))
            XCTAssertTrue(preview.label.contains("jamie@example.invalid"))
            tap("invite-back")
            tap("invite-options")
            tap("invite-action")
            tap("Updated invitation")
            tap("Done")
            tap("invite-review")
            XCTAssertTrue(app.alerts["Check invitation"].waitForExistence(timeout: 5))
            app.alerts["Check invitation"].buttons["OK"].tap()
            XCTAssertTrue(recipient.exists)
        }

        func testInvitationReviewAndExport() {
            // A device-local organizer set once, outside the guest sheet.
            app.terminate()
            app.launchArguments += ["-ios.development.invitation.organizerEmail", "owner@example.invalid",
                                    "-ios.development.invitation.organizerName", "Jamie Bell"]
            app.launch()
            tap("new-event")
            title("Ferry")
            let note = app.textViews["note-text"].firstMatch
            // A full-height form swipe can start inside the SE keyboard. Start
            // in the visible part of the form, below the navigation buttons.
            if !note.exists || !note.isHittable {
                let form = app.collectionViews.firstMatch
                let keyboard = app.keyboards.firstMatch
                let top = max(form.frame.minY, app.buttons["entry-save"].frame.maxY)
                let bottom = keyboard.exists ? min(form.frame.maxY, keyboard.frame.minY) : form.frame.maxY
                let anchor = app.coordinate(withNormalizedOffset: .zero)
                // XCTest's reported keyboard frame excludes the suggestion bar.
                let dx = form.frame.minX + form.frame.width * 0.2 - app.frame.minX
                let startY = top + (bottom - top) * 0.7
                let start = anchor.withOffset(CGVector(dx: dx, dy: startY - app.frame.minY))
                let end = anchor.withOffset(CGVector(dx: dx, dy: top + 18 - app.frame.minY))
                for _ in 0 ..< 3 {
                    start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
                    if note.exists, note.isHittable { break }
                }
            }
            XCTAssertTrue(note.wait(for: \.isHittable, toEqual: true, timeout: 5))
            note.tap()
            note.typeText("Location: Pier 2\nPrivate reminder to buy tickets.")
            tap("entry-save")
            find("Ferry")
            tap("invite-guests")
            let field = app.descendants(matching: .any)["invite-to"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            for key in ["invite-from", "invite-subject", "invite-message", "invite-configure-server"] {
                XCTAssertFalse(app.descendants(matching: .any)[key].firstMatch.exists)
            }
            XCTAssertFalse(app.textFields["Location"].exists)
            field.tap()
            field.typeText("Alex Chen <guest@example.invalid>")
            capture("Guests only")
            tap("invite-review")
            XCTAssertTrue(app.buttons["invite-export-calendar"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["invite-export-email"].exists)
            XCTAssertFalse(app.buttons["invite-send"].exists)
            let body = app.staticTexts["invite-preview"].label
            XCTAssertTrue(body.contains("Location:") && body.contains("Pier 2"))
            XCTAssertTrue(body.contains("Jamie Bell – organizer") && body.contains("Alex Chen"))
            XCTAssertFalse(body.contains("Private reminder"))
            capture("Invitation review")
            for kind in ["calendar", "email"] {
                tap("invite-export-" + kind)
                if UIDevice.current.userInterfaceIdiom == .pad {
                    dismissTabletExport(kind)
                    continue
                }
                let save = app.buttons["Save"].firstMatch
                XCTAssertTrue(save.waitForExistence(timeout: 10))
                capture("Export " + kind)
                // The Files picker may open inside a folder. Dismiss the sheet
                // without tapping the composer's Cancel button underneath it.
                let start = save.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                    .withOffset(CGVector(dx: -80, dy: 0))
                start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 500)))
                XCTAssertTrue(save.waitForNonExistence(timeout: 5))
            }
            tap("invite-back")
            tap("invite-cancel")
            tap("Discard")
            XCTAssertTrue(app.buttons["entry-edit"].waitForExistence(timeout: 5))
        }

        #if compiler(>=6.4)
            /// The same physical orientation produces a tall cover and a wide inner display.
            /// Wait for the app to move between screens before reading the toolbar or editor.
            private func waitForWindow(wide: Bool, widerThan coverWidth: CGFloat = 0,
                                       file: StaticString = #filePath, line: UInt = #line) {
                let match = NSPredicate { object, _ in
                    guard let frame = (object as? XCUIElement)?.frame, !frame.isEmpty else { return false }
                    return min(frame.width, frame.height) > coverWidth && (frame.width > frame.height) == wide
                }
                let wait = XCTNSPredicateExpectation(predicate: match, object: app.windows.firstMatch)
                XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 8), .completed, file: file, line: line)
            }

            private func waitForDetailPage(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
                let middle = app.windows.firstMatch.frame.midX
                let match = NSPredicate { object, _ in
                    guard let frame = (object as? XCUIElement)?.frame else { return false }
                    return frame.minX > middle
                }
                let wait = XCTNSPredicateExpectation(predicate: match, object: field)
                XCTAssertEqual(XCTWaiter().wait(for: [wait], timeout: 6), .completed, file: file, line: line)
            }

            func testDuoDatePathAndNoteSurviveChangingDisplays() throws {
                guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
                    throw XCTSkip("Requires an iPhone Duo simulator")
                }
                let start = hinge.angle
                defer {
                    hinge.angle = start
                    XCUIDevice.shared.orientation = .portrait
                }
                let device = XCUIDevice.shared
                hinge.angle = 0
                device.orientation = .portrait
                waitForWindow(wide: false)
                let cover = app.windows.firstMatch.frame
                tap("calendar-more")
                tap("Go to current")
                tap("Day")
                capture("Duo cover day")
                let coverMonth = app.buttons["calendar.month"].firstMatch
                XCTAssertTrue(coverMonth.waitForExistence(timeout: 5))
                XCTAssertLessThan(coverMonth.frame.midY, cover.midY)
                device.orientation = .landscapeRight
                let today = app.buttons["today"].firstMatch
                XCTAssertTrue(today.wait(for: \.isHittable, toEqual: true, timeout: 6))
                XCTAssertTrue(app.windows.firstMatch.frame.contains(today.frame))
                capture("Duo cover landscape")
                hinge.angle = .pi
                device.orientation = .portrait
                waitForWindow(wide: true, widerThan: cover.width)
                let week = app.buttons["calendar.week"].firstMatch
                let month = app.buttons["calendar.month"].firstMatch
                let day = app.descendants(matching: .any)["calendar.day"].firstMatch
                XCTAssertTrue(day.waitForExistence(timeout: 10))
                XCTAssertTrue(week.label.hasPrefix("Week "))
                XCTAssertTrue(month.wait(for: \.isHittable, toEqual: true, timeout: 6))
                XCTAssertTrue(week.isHittable)
                XCTAssertLessThan(week.frame.midY, app.windows.firstMatch.frame.midY)
                XCTAssertLessThan(month.frame.maxX, week.frame.minX)
                let date = day.label
                capture("Duo spelled out date")
                hinge.angle = .pi / 2
                let panel = app.otherElements["dashboard.dock"].firstMatch
                XCTAssertTrue(panel.waitForExistence(timeout: 6))
                XCTAssertEqual(day.label, date)
                XCTAssertLessThan(week.frame.maxX, panel.frame.minX)
                tap("NOTE")
                tap("edit-scope-note")
                let field = app.textViews["note-text"].firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 6))
                field.tap()
                let message = "Bring the blue folder"
                field.typeText(message)
                func check(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
                    XCTAssertTrue(field.waitForExistence(timeout: 6), file: file, line: line)
                    XCTAssertEqual(field.value as? String, message, file: file, line: line)
                    XCTAssertTrue(app.buttons["note-save"].isHittable, name, file: file, line: line)
                    capture(name)
                }
                waitForDetailPage(field)
                check("Duo book note")
                device.orientation = .landscapeLeft
                waitForWindow(wide: false, widerThan: cover.width)
                check("Duo tabletop note")
                hinge.angle = .pi
                check("Duo tall note")
                device.orientation = .portrait
                hinge.angle = 0
                XCTAssertTrue(app.windows.firstMatch.wait(for: \.frame, toEqual: cover, timeout: 8))
                check("Duo cover note")
                hinge.angle = .pi
                waitForWindow(wide: true, widerThan: cover.width)
                check("Duo wide note")
                hinge.angle = .pi / 2
                tap("note-save")
                XCTAssertTrue(field.waitForNonExistence(timeout: 5))
                XCTAssertTrue(panel.waitForExistence(timeout: 5))
                XCTAssertEqual(day.label, date)
                tap("edit-scope-note")
                XCTAssertTrue(field.waitForExistence(timeout: 6))
                XCTAssertEqual(field.value as? String, message)
                capture("Duo reopened note")
            }

            /// Change the real simulator hinge, then check the resulting view
            /// geometry. Hinge angle alone doesn't establish the current layout.
            func testDuoFivePosesKeepSelectionAndDraft() throws {
                guard #available(iOS 27.1, *), let hinge = XCUIDevice.shared.hinge else {
                    throw XCTSkip("Requires an iPhone Duo simulator")
                }
                let start = hinge.angle
                defer {
                    hinge.angle = start
                    XCUIDevice.shared.orientation = .portrait
                }
                let viewport = app.otherElements["calendar.viewport"].firstMatch
                let inspector = app.scrollViews["calendar.inspector"].firstMatch
                let dashboard = app.otherElements["dashboard.dock"].firstMatch
                func checkControls(file: StaticString = #filePath, line: UInt = #line) {
                    XCTAssertTrue(viewport.waitForExistence(timeout: 6), file: file, line: line)
                    let tools = ["today", "dashboard", "calendar-more", "new-event"].map { app.buttons[$0].firstMatch }
                    for (i, tool) in tools.enumerated() {
                        XCTAssertTrue(tool.isHittable, tool.identifier, file: file, line: line)
                        XCTAssertTrue(app.windows.firstMatch.frame.contains(tool.frame), tool.identifier, file: file, line: line)
                        // A 90° transform can return 43.99999999999997 for a 44 pt target.
                        let epsilon: CGFloat = 0.0001
                        XCTAssertGreaterThanOrEqual(tool.frame.width, 44 - epsilon, file: file, line: line)
                        XCTAssertGreaterThanOrEqual(tool.frame.height, 44 - epsilon, file: file, line: line)
                        for other in tools.prefix(i) {
                            XCTAssertFalse(tool.frame.insetBy(dx: epsilon, dy: epsilon).intersects(other.frame),
                                           file: file, line: line)
                        }
                    }
                }

                hinge.angle = 0
                waitForWindow(wide: false)
                checkControls()
                let cover = app.windows.firstMatch.frame
                capture("Duo outer")
                tap("new-event")
                title("Harbor fold")
                tap("entry-save")

                hinge.angle = .pi
                waitForWindow(wide: true, widerThan: cover.width)
                checkControls()
                XCTAssertGreaterThan(app.windows.firstMatch.frame.width, cover.width)
                XCTAssertFalse(dashboard.exists)
                let flatWidth = viewport.frame.width
                capture("Duo flat landscape")
                find("Harbor fold")
                XCTAssertTrue(inspector.waitForExistence(timeout: 6))
                XCTAssertLessThan(viewport.frame.width, flatWidth)
                let chosen = inspector.staticTexts["Harbor fold"].firstMatch
                XCTAssertTrue(chosen.waitForExistence(timeout: 6))
                capture("Duo flat inspector")

                hinge.angle = .pi / 2
                waitForWindow(wide: true, widerThan: cover.width)
                checkControls()
                XCTAssertTrue(chosen.exists)
                XCTAssertLessThan(viewport.frame.maxX, inspector.frame.minX)
                XCTAssertGreaterThan(inspector.frame.width, 200)
                capture("Duo book")

                hinge.angle = .pi
                XCUIDevice.shared.orientation = .landscapeLeft
                waitForWindow(wide: false, widerThan: cover.width)
                XCTAssertTrue(chosen.waitForExistence(timeout: 5))
                XCTAssertTrue(inspector.exists)
                XCTAssertLessThanOrEqual(viewport.frame.maxY, inspector.frame.minY + 0.01)
                capture("Duo flat portrait")
                hinge.angle = .pi / 2
                waitForWindow(wide: false, widerThan: cover.width)
                checkControls()
                XCTAssertTrue(chosen.exists)
                XCTAssertLessThan(viewport.frame.maxY, inspector.frame.minY)
                capture("Duo tabletop")

                tap("entry-edit")
                let field = app.descendants(matching: .any)["entry-title"].firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 6))
                capture("Duo tabletop form")
                XCTAssertGreaterThan(field.frame.minY, viewport.frame.maxY)
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
                field.typeText(" draft")
                let edited = try XCTUnwrap(field.value as? String)
                XCTAssertEqual(edited, "Harbor fold draft")
                capture("Duo tabletop edit")
                hinge.angle = .pi
                XCUIDevice.shared.orientation = .portrait
                waitForWindow(wide: true, widerThan: cover.width)
                hinge.angle = .pi / 2
                waitForDetailPage(field)
                XCTAssertEqual(field.value as? String, edited)
                capture("Duo book edit")
                hinge.angle = 0
                XCUIDevice.shared.orientation = .portrait
                XCTAssertTrue(app.windows.firstMatch.wait(for: \.frame, toEqual: cover, timeout: 8))
                XCTAssertEqual(field.value as? String, edited)
                capture("Duo outer draft")
                tap("entry-save")
                XCTAssertTrue(field.waitForNonExistence(timeout: 6))
                find("draft")
                XCTAssertTrue(app.staticTexts[edited].firstMatch.waitForExistence(timeout: 6))
                tap("entry-done")
            }
        #endif

        func testPagingBackAndForthAcrossNewYear() throws {
            app.terminate()
            app.launchEnvironment["CC_BENCH_PAYLOAD"] = "display-copies"
            app.launch()
            defer { XCUIDevice.shared.orientation = .portrait }
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.buttons["new-event"].waitForExistence(timeout: 15))
            find("Winter crossing")
            tap("entry-done")
            let viewport = app.otherElements["calendar.viewport"].firstMatch
            let day = app.descendants(matching: .any)["calendar.day"].firstMatch
            let month = app.buttons["calendar.month"].firstMatch
            let week = app.buttons["calendar.week"].firstMatch
            func drag(forward: Bool, vertical: Bool = false) {
                func point(_ t: CGFloat) -> XCUICoordinate {
                    viewport.coordinate(withNormalizedOffset: vertical
                        ? CGVector(dx: 0.62, dy: t) : CGVector(dx: t, dy: 0.50))
                }
                let a = point(0.80), b = point(0.16)
                (forward ? a : b).press(forDuration: 0.12, thenDragTo: forward ? b : a)
            }
            func expect(_ label: String, number: String? = nil,
                        file: StaticString = #filePath, line: UInt = #line) {
                XCTAssertTrue(month.wait(for: \.label, toEqual: label, timeout: 5), file: file, line: line)
                if let number {
                    XCTAssertTrue(day.wait(for: \.label, toEqual: number, timeout: 5), file: file, line: line)
                }
            }
            XCTAssertTrue(viewport.waitForExistence(timeout: 6))
            capture("Before midnight crossing")
            expect("December", number: "Thursday, 31")
            drag(forward: true)
            expect("January", number: "Friday, 1")
            capture("January day")
            drag(forward: false)
            expect("December", number: "Thursday, 31")
            week.tap()
            XCTAssertTrue(day.waitForNonExistence(timeout: 5))
            drag(forward: true)
            expect("January")
            capture("January week")
            drag(forward: false)
            expect("December")
            month.tap()
            XCTAssertTrue(week.waitForNonExistence(timeout: 5))
            drag(forward: true, vertical: true)
            expect("January")
            capture("January month")
            drag(forward: false, vertical: true)
            expect("December")
            app.buttons["2026"].firstMatch.tap()
            let year = app.buttons["calendar.year"].firstMatch
            XCTAssertTrue(year.wait(for: \.label, toEqual: "Year 2026", timeout: 5))
            drag(forward: true, vertical: true)
            XCTAssertTrue(year.wait(for: \.label, toEqual: "Year 2027", timeout: 5))
            capture("January year")
            drag(forward: false, vertical: true)
            XCTAssertTrue(year.wait(for: \.label, toEqual: "Year 2026", timeout: 5))
            capture("December year")
        }

        func testPhoneRotationPreservesDraftAndControls() throws {
            try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Requires an iPhone destination")
            defer { XCUIDevice.shared.orientation = .portrait }
            let portrait = app.frame
            XCTAssertGreaterThan(portrait.height, portrait.width)
            let landscape = CGRect(
                origin: portrait.origin,
                size: CGSize(width: portrait.height, height: portrait.width)
            )
            func checkToolbar() {
                for id in ["today", "dashboard", "calendar-more", "new-event"] {
                    let button = app.buttons[id].firstMatch
                    XCTAssertTrue(button.waitForExistence(timeout: 4))
                    XCTAssertTrue(button.isHittable)
                    XCTAssertTrue(app.frame.contains(button.frame))
                    XCTAssertGreaterThanOrEqual(button.frame.width, 44)
                    XCTAssertGreaterThanOrEqual(button.frame.height, 44)
                }
            }
            checkToolbar()
            capture("Portrait controls")
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.wait(for: \.frame, toEqual: landscape, timeout: 6))
            checkToolbar()
            capture("Landscape controls")
            tap("new-event")
            // A new draft already focuses its title. In compact landscape a second tap
            // during the keyboard animation can hit a QuickType suggestion instead.
            let field = app.descendants(matching: .any)["entry-title"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.typeText("Harbor walk")
            XCTAssertEqual(field.value as? String, "Harbor walk")
            capture("Landscape draft")
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(app.wait(for: \.frame, toEqual: portrait, timeout: 6))
            XCTAssertEqual(field.value as? String, "Harbor walk")
            tap("entry-save")
            find("Harbor")
            XCTAssertTrue(app.buttons["entry-edit"].waitForExistence(timeout: 5))
            XCUIDevice.shared.orientation = .landscapeRight
            XCTAssertTrue(app.wait(for: \.frame, toEqual: landscape, timeout: 6))
            XCTAssertTrue(app.staticTexts["Harbor walk"].firstMatch.waitForExistence(timeout: 5))
            capture("Landscape detail")
            tap("entry-done")
            checkToolbar()
        }

        func testCalendarAndEventTimeZones() {
            func pick(_ link: String, city: String, zone: String) {
                let button = app.buttons[link].firstMatch
                if !button.waitForExistence(timeout: 2) || !button.isHittable {
                    app.collectionViews.firstMatch.swipeUp()
                }
                tap(link)
                let field = app.searchFields.firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 5))
                field.tap()
                field.typeText(city)
                let choice = app.buttons["zone-" + zone]
                XCTAssertTrue(choice.waitForExistence(timeout: 5))
                capture("Time zone search " + city)
                choice.tap()
                XCTAssertTrue(button.waitForExistence(timeout: 5))
                capture("Selected " + city)
            }

            tap("calendar-more")
            tap("Calendars and sync")
            pick("display-zone", city: "New York", zone: "America/New_York")
            tap("Done")
            tap("new-event")
            title("Sakura meeting")
            pick("entry-zone", city: "Tokyo", zone: "Asia/Tokyo")
            let preview = app.staticTexts["entry-local-time"].firstMatch
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            XCTAssertTrue(preview.label.contains("On your calendar"))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
            if !app.frame.contains(preview.frame) {
                app.collectionViews.firstMatch.swipeUp()
            }
            XCTAssertTrue(app.frame.contains(preview.frame))
            capture("Tokyo preview")
            tap("entry-save")
            find("Sakura")
            XCTAssertTrue(app.staticTexts["Sakura meeting"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Asia/Tokyo"))
                .firstMatch.waitForExistence(timeout: 5))
            capture("Saved meeting")
            tap("entry-edit")
            let row = app.buttons["entry-zone"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue((row.label + String(describing: row.value)).contains("Tokyo"))
            tap("Cancel")
            tap("entry-done")
        }

        func testCompareDevicesAfterSaveAndUndo() throws {
            func compare(_ name: String) throws -> String {
                tap("calendar-more")
                tap("Calendars and sync")
                tap("compare-calendars")
                // On iPad the underlying calendar remains visible behind the form sheet.
                let report = app.descendants(matching: .any)["calendar-comparison-report"].firstMatch
                XCTAssertTrue(report.waitForExistence(timeout: 6))
                let code = report.descendants(matching: .any)["calendar-comparison-code"].firstMatch
                XCTAssertTrue(code.waitForExistence(timeout: 6))
                let value = try XCTUnwrap(code.value as? String)
                XCTAssertEqual(value.filter(\.isHexDigit).count, 12)
                capture(name)
                XCTAssertFalse(report.staticTexts["Ferry transfer"].exists)
                app.navigationBars["Compare devices"].buttons.firstMatch.tap()
                tap("Done")
                return value
            }

            let initial = try compare("Comparison before save")
            tap("new-event")
            title("Ferry transfer")
            tap("entry-save")
            let saved = try compare("Comparison after save")
            XCTAssertNotEqual(saved, initial)
            tap("calendar-more")
            tap("Undo")
            XCTAssertEqual(try compare("Comparison after undo"), initial)
        }

        private func writeNote(_ text: String) {
            let field = app.textViews["note-text"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(text)
            tap("note-save")
            XCTAssertTrue(app.buttons["note-save"].waitForNonExistence(timeout: 5))
        }

        private func task(_ line: Int, completed: Bool) -> XCUIElement {
            let target = app.buttons["note-task-\(line)"].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 5))
            XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(target.value as? String, completed ? "Completed" : "Not completed")
            XCTAssertGreaterThanOrEqual(target.frame.height, 44)
            XCTAssertGreaterThanOrEqual(target.frame.width, 44)
            return target
        }

        func testScopeTaskChecksOnlyTappedLine() {
            tap("dashboard")
            tap("NOTE")
            tap("edit-scope-note")
            writeNote("Packing list\n\n- [ ] Bring tickets\n- [ ] Bring tickets")
            task(4, completed: false).tap()
            _ = task(3, completed: false)
            _ = task(4, completed: true)
            capture("Only second task completed")
            tap("edit-scope-note")
            let field = app.textViews["note-text"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertTrue(String(describing: field.value).contains("- [ ] Bring tickets\n- [x] Bring tickets done:"))
            tap("Cancel")
            task(4, completed: true).tap()
            _ = task(4, completed: false)
        }

        func testRecurringEventNotesUseDistinctScopes() {
            tap("new-event")
            title("Harbor check")
            let picker = app.buttons["entry-repeat"].firstMatch
            if !picker.isHittable {
                app.collectionViews.firstMatch.swipeUp()
            }
            tap("entry-repeat")
            tap("Weekly")
            tap("entry-save")
            find("Harbor")
            tap("edit-item-note")
            writeNote("- [ ] Bring supplies")
            _ = task(1, completed: false)
            tap("This occurrence")
            tap("edit-item-note")
            writeNote("- [ ] Buy tickets")
            task(1, completed: false).tap()
            _ = task(1, completed: true)
            capture("Occurrence note")
            tap("Series notes")
            XCTAssertEqual(task(1, completed: false).label, "Bring supplies")
            tap("This occurrence")
            XCTAssertEqual(task(1, completed: true).label, "Buy tickets")
            tap("entry-done")
            find("Harbor")
            tap("This occurrence")
            XCTAssertEqual(task(1, completed: true).label, "Buy tickets")
        }

        func testDisplayCopiesWithoutSigningInAfterRelaunch() {
            func relaunch(_ payload: String) {
                app.terminate()
                app.launchEnvironment["CC_BENCH_PAYLOAD"] = payload
                app.launch()
                XCTAssertTrue(app.buttons["new-event"].waitForExistence(timeout: 15))
            }

            func checkCopy(_ title: String, label: String) {
                find(title)
                XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 5))
                XCTAssertTrue(app.staticTexts[label].firstMatch.waitForExistence(timeout: 5))
                XCTAssertTrue(app.buttons["entry-check-access"].firstMatch.waitForExistence(timeout: 5))
                XCTAssertFalse(app.buttons["edit-original"].exists)
                XCTAssertFalse(app.buttons["entry-edit"].exists)
                XCTAssertFalse(app.buttons["entry-delete"].exists)
                XCTAssertFalse(app.buttons["invite-guests"].exists)
            }

            relaunch("display-copies")
            checkCopy("Harbor rehearsal", label: "Google Calendar · Studio schedule")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "Pier 3"))
                .firstMatch.waitForExistence(timeout: 5))
            capture("Google display copy")
            tap("entry-check-access")
            XCTAssertTrue(app.buttons["Calendar accounts"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["Save"].exists)
            capture("Calendar access on receiving device")

            relaunch("resume-test-store")
            checkCopy("Winter crossing", label: "Microsoft Outlook · Field trips")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@", "December 31, 2026", "January 2, 2027"
            )).firstMatch.waitForExistence(timeout: 5))
            capture("Outlook trip after relaunch")
            tap("entry-done")
            checkCopy("Harbor encore", label: "Google Calendar · Studio schedule")
            tap("entry-done")
            tap("calendar-more")
            tap("Calendars and sync")
            tap("compare-calendars")
            let code = app.descendants(matching: .any)["calendar-comparison-code"].firstMatch
            XCTAssertTrue(code.waitForExistence(timeout: 6))
            XCTAssertEqual(code.value as? String, "4C91 20A1 1F14")
            capture("Same code as Mac")
        }

        func testDashboardNote() {
            tap("dashboard")
            tap("NOTE")
            tap("edit-scope-note")
            let field = app.textViews["note-text"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText("Remember the ferry")
            tap("note-save")
            tap("edit-scope-note")
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertTrue(String(describing: field.value).contains("Remember the ferry"))
            capture("Saved note")
        }
    }
#endif
