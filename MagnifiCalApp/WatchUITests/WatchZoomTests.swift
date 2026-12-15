#if targetEnvironment(simulator)
    import XCTest

    @MainActor
    final class WatchZoomTests: XCTestCase {
        private let app = XCUIApplication()

        private func launch(_ scale: Double = 3, state: String = "recent") {
            continueAfterFailure = false
            app.launchArguments = ["-WatchCalendarFixture", "-WatchCalendarZoom", String(scale),
                                   "-WatchCalendarDate", "20261215", "-WatchCalendarState", state,
                                   "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
        }

        @discardableResult
        private func calendar(_ level: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
            let rule = NSPredicate(format: "label == %@ AND value BEGINSWITH %@", "MagnifiCal", level + ".")
            let view = app.descendants(matching: .any).matching(rule).firstMatch
            XCTAssertTrue(view.waitForExistence(timeout: 6), "Expected \(level) calendar", file: file, line: line)
            return view
        }

        private func capture(_ title: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = title
            shot.lifetime = .keepAlways
            add(shot)
        }

        func testDigitalCrownKeepsTheFocusedDay() throws {
            launch()
            let start = try XCTUnwrap(calendar("Day").value as? String)
            XCTAssertTrue(start.contains("Studio review"))
            capture("Day before zoom")
            XCUIDevice.shared.rotateDigitalCrown(delta: -1, velocity: 0.5)
            capture("After Crown out")
            calendar("Year")
            XCUIDevice.shared.rotateDigitalCrown(delta: 1, velocity: 0.5)
            XCTAssertEqual(calendar("Day").value as? String, start)
            capture("Day after zoom")
        }

        func testSparseLayersAndOfflineWarnings() throws {
            for (scale, name) in ["Year", "Month", "Week", "Day"].enumerated() {
                launch(Double(scale))
                let value = try XCTUnwrap(calendar(name).value as? String)
                XCTAssertEqual(value.contains("Studio review"), name == "Day")
                XCTAssertFalse(value.contains("TODO"))
                capture(name)
                app.terminate()
            }
            launch(state: "saved")
            XCTAssertTrue(try XCTUnwrap(calendar("Day").value as? String).contains("Saved"))
            capture("Saved day")
            app.terminate()
            launch(1, state: "partial")
            XCTAssertTrue(try XCTUnwrap(calendar("Month").value as? String).contains("Partial"))
            capture("Partial month")
        }
    }
#endif
