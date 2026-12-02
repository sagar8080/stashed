import XCTest

final class PlanningUITests: XCTestCase {
    @MainActor
    func testGoalChangesRewardsAndSupportingEntries() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func click(_ identifier: String, line: UInt = #line) {
            let control = element(identifier)
            XCTAssertTrue(control.waitForExistence(timeout: 8), "Missing \(identifier)", line: line)
            control.click()
        }
        func fill(_ identifier: String, _ value: String) {
            let input = element(identifier)
            XCTAssertTrue(input.waitForExistence(timeout: 6))
            input.click()
            input.typeKey("a", modifierFlags: .command)
            input.typeText(value)
        }
        func hasValue(_ identifier: String, _ text: String, line: UInt = #line) {
            let predicate = NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@ OR title CONTAINS[c] %@", text, text, text)
            let expected = XCTNSPredicateExpectation(predicate: predicate, object: element(identifier))
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed, line: line)
        }

        click("destination-savings")
        click("goal-new")
        fill("plan-name", "Fixture bicycle")
        fill("plan-value", "800")
        fill("plan-second", "125")
        fill("plan-third", "100")
        click("plan-save")
        hasValue("goal-picker", "Fixture bicycle")
        click("goal-contribution")
        fill("goal-contribution-value", "25")
        click("goal-contribution-save")
        click("goal-edit")
        hasValue("plan-second", "150")
        fill("plan-third", "90")
        click("plan-save")
        click("goal-edit")
        hasValue("plan-third", "90")
        click("plan-delete")
        click("plan-confirm-delete")
        hasValue("goal-picker", "Emergency fund")

        click("destination-shopping")
        fill("shop-amount", "100")
        let reward = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND (value == %@ OR label == %@ OR title == %@)",
            "shop-reward-", "$2.00", "$2.00", "$2.00"
        )).firstMatch
        XCTAssertTrue(reward.waitForExistence(timeout: 6))
        reward.click()
        click("shop-detail-close")

        click("destination-insights")
        click("insight-subscriptions.detected")
        let receipt = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "plan-entry-")).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 6))
        receipt.click()
        hasValue("transaction-category", "Subscriptions")
        click("transaction-close")
        XCTAssertTrue(element("transactions-table").exists)
    }
}
