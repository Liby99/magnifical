#if targetEnvironment(simulator)
    import XCTest

    /// Always launch with a disposable synthetic store. Never use a signed-in calendar.
    @MainActor
    final class CalendarFlowTests: XCTestCase {
        private let app = XCUIApplication()

        override func setUp() async throws {
            continueAfterFailure = false
            app.launchEnvironment["CC_DEMO"] = "bench-idle"
            app.launchEnvironment["CC_BENCH_PAYLOAD"] = "empty"
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            XCTAssertTrue(app.buttons["new-event"].waitForExistence(timeout: 15))
        }

        private func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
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
