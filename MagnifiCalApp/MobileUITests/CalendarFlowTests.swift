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
            let controls = app.buttons.matching(identifier: "Cancel").allElementsBoundByAccessibilityElement
            let frames = controls.map(\.frame).filter { !$0.isEmpty }
            guard let close = frames.min(by: { $0.minY < $1.minY }) else {
                XCTFail("Missing Files picker close button")
                return
            }
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: close.midX - app.frame.minX, dy: close.midY - app.frame.minY)).tap()
            XCTAssertTrue(filename.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons["invite-export-email"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        }

        func testInvitationReviewAndExport() {
            tap("new-event")
            title("Ferry")
            tap("entry-save")
            find("Ferry")
            tap("invite-guests")
            for (id, text) in [("invite-from", "owner@example.invalid"),
                               ("invite-to", "guest@example.invalid"),
                               ("invite-message", "Meet by the pier.")] {
                let field = app.descendants(matching: .any)[id].firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 5))
                field.tap()
                field.typeText(text)
            }
            tap("invite-review")
            XCTAssertTrue(app.buttons["invite-export-calendar"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["invite-export-email"].exists)
            XCTAssertFalse(app.buttons["invite-send"].exists)
            XCTAssertTrue(app.staticTexts["invite-preview"].label.contains("Meet by the pier."))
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
            tap("Cancel")
            tap("Discard")
            XCTAssertTrue(app.buttons["entry-edit"].waitForExistence(timeout: 5))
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
