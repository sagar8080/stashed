import XCTest

/// Cancelling a subscription, keeping a card's credits and reading the alert limits, in the sample workspace.
final class HouseholdUITests: XCTestCase {
    @MainActor private func launch() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return (app, app.windows.firstMatch)
    }

    @MainActor
    func testASubscriptionCanBeCancelledAndBroughtBack() {
        continueAfterFailure = false
        let (app, window) = launch()
        defer { app.terminate() }
        let plan = window.buttons["area-plan"].firstMatch
        XCTAssertTrue(plan.waitForExistence(timeout: 12))
        plan.click()
        window.descendants(matching: .any)["area-screens"].firstMatch.buttons["Subscriptions"].firstMatch.click()
        let list = window.descendants(matching: .any)["subscription-list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        let rows = list.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subscription-' AND label CONTAINS 'a year'"))
        let count = rows.count
        XCTAssertGreaterThan(count, 0)
        rows.firstMatch.click()
        let cancelled = window.buttons["subscription-cancelled"].firstMatch
        XCTAssertTrue(cancelled.waitForExistence(timeout: 5))
        cancelled.click()
        let restore = window.buttons["subscription-restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, count - 1)
        restore.click()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        XCTAssertEqual(rows.count, count)
    }

    @MainActor
    func testACreditCanBeAddedAndMarkedUsed() {
        continueAfterFailure = false
        let (app, window) = launch()
        defer { app.terminate() }
        let cards = window.buttons["area-cards"].firstMatch
        XCTAssertTrue(cards.waitForExistence(timeout: 12))
        cards.click()
        let add = window.descendants(matching: .any)["credit-add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.click()
        app.menuItems["Everyday Cash"].firstMatch.hover()
        let item = app.menuItems["Credit…"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 4))
        item.click()
        let name = app.textFields["credit-name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        let save = app.buttons["credit-save"].firstMatch
        XCTAssertFalse(save.isEnabled)
        name.click()
        name.typeText("Streaming")
        app.buttons["credit-new-amount-raise"].firstMatch.click()
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: save)
        waitForExpectations(timeout: 4)
        save.click()
        let use = window.buttons["Mark Streaming as used"].firstMatch
        XCTAssertTrue(use.waitForExistence(timeout: 5))
        use.click()
        XCTAssertTrue(window.buttons["Mark Streaming as not used"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testAlertLimitsSayHowOftenTheyWouldHaveFired() {
        continueAfterFailure = false
        let (app, window) = launch()
        defer { app.terminate() }
        XCTAssertTrue(window.buttons["area-home"].firstMatch.waitForExistence(timeout: 12))
        app.typeKey(",", modifierFlags: .command)
        let tab = app.buttons["Alerts"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 6))
        tab.click()
        for kind in ["largeCharge", "lowBalance", "budget", "newRecurring", "priceRise"] {
            XCTAssertTrue(app.descendants(matching: .any)["alert-" + kind].firstMatch.waitForExistence(timeout: 5), kind)
        }
        // The sample never asks to send notifications.
        app.descendants(matching: .any)["alert-largeCharge"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["alert-largeCharge-limit"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'last 3 months' OR label CONTAINS 'last 3 months'")).firstMatch.waitForExistence(timeout: 5))
    }
}
