import XCTest

/// Arranging Home, and looking back over a finished month, in the sample workspace.
final class HomeUITests: XCTestCase {
    @MainActor private func launch() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return (app, app.windows.firstMatch)
    }

    @MainActor
    func testHomeCanBeArrangedAndPutBack() {
        continueAfterFailure = false
        let (app, window) = launch()
        defer { app.terminate() }
        let arrange = window.buttons["today-arrange"].firstMatch
        XCTAssertTrue(arrange.waitForExistence(timeout: 12))
        arrange.click()
        let reset = app.buttons["arrange-reset"].firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertFalse(reset.isEnabled, "Home starts in its own order")
        XCTAssertFalse(app.buttons["arrange-up-attention"].firstMatch.isEnabled)
        app.buttons["arrange-down-attention"].firstMatch.click()
        XCTAssertTrue(app.buttons["arrange-up-attention"].firstMatch.waitForExistence(timeout: 3))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: app.buttons["arrange-up-attention"].firstMatch)
        waitForExpectations(timeout: 4)
        let recent = app.checkBoxes["arrange-show-recent"].firstMatch
        recent.click()
        XCTAssertTrue(reset.isEnabled)
        reset.click()
        expectation(for: NSPredicate(format: "enabled == false"), evaluatedWith: reset)
        waitForExpectations(timeout: 4)
    }

    @MainActor
    func testAFinishedMonthCanBeReviewedFromOverview() {
        continueAfterFailure = false
        let (app, window) = launch()
        defer { app.terminate() }
        let overview = window.buttons["Overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 12))
        overview.click()
        let month = window.buttons["Month"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 8))
        month.click()
        let previous = window.buttons["Previous month"].firstMatch
        XCTAssertTrue(previous.waitForExistence(timeout: 5))
        previous.click()
        let open = window.buttons["overview-month-review"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        let next = app.buttons["month-review-next"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["month-review-back"].firstMatch.isEnabled)
        for _ in 0..<4 { next.click() }
        XCTAssertEqual(next.label, "Done")
        next.click()
        XCTAssertTrue(next.waitForNonExistence(timeout: 5))
    }
}
