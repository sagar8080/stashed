import XCTest

final class PlanningUITests: XCTestCase {
    @MainActor
    func testTodayForecastBudgetAndLedger() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.navigateToArea("1")
        func item(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        func click(_ id: String, line: UInt = #line) {
            XCTAssertTrue(item(id).waitForExistence(timeout: 8), id, line: line)
            item(id).click()
        }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(item("today-budget-groceries").waitForExistence(timeout: 10))
        capture("Today")
        click("forecast-next")
        XCTAssertTrue(item("forecast-lowest").isEnabled)
        click("forecast-lowest")
        XCTAssertFalse(item("forecast-lowest").isEnabled)
        click("today-budget-groceries")
        XCTAssertTrue(item("budget-move").waitForExistence(timeout: 6))
        XCTAssertTrue(item("budget-category-groceries").isSelected)
        capture("Budgets")
        click("budget-move")
        click("budget-move-amount")
        app.typeText("9999")
        XCTAssertFalse(item("budget-move-save").isEnabled)
        app.typeKey("a", modifierFlags: .command)
        app.typeText("20")
        XCTAssertTrue(item("budget-move-preview-to").waitForExistence(timeout: 5))
        capture("Preview")
        click("budget-move-save")
        let limit = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "720"), object: app.textFields["budget-limit"].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [limit], timeout: 5), .completed, "Groceries should have the $20 moved to it")
        click("budget-ledger")
        XCTAssertTrue(item("ledger-clear-filters").waitForExistence(timeout: 6))
        let expected = [("ledger-count", "4 entries"), ("ledger-spending", "$620")].map { id, text in
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text), object: item(id))
        }
        XCTAssertEqual(XCTWaiter.wait(for: expected, timeout: 6), .completed)
        capture("Budget transactions")
        click("ledger-clear-filters")
        XCTAssertFalse(item("ledger-clear-filters").exists)
    }

    @MainActor
    func testRecurringPickerTracksForecastMonthIndependentlyOfLedger() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        func expectMonth(_ name: String, ids: [String] = ["month", "recurring-calendar-month"]) {
            let predicate = NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@ OR title CONTAINS %@", name, name, name)
            let matches = ids.map { XCTNSPredicateExpectation(predicate: predicate, object: element($0)) }
            XCTAssertEqual(XCTWaiter.wait(for: matches, timeout: 6), .completed)
        }
        app.navigateToArea("4")
        expectMonth("December 2026")
        element("month-next").click()
        expectMonth("January 2027")
        element("month-previous").click()
        element("month-previous").click()
        expectMonth("November 2026")
        XCTAssertFalse(element("month-previous").isEnabled)
        element("month-next").click()
        expectMonth("December 2026")
        app.navigateToArea("3")
        expectMonth("November 2026", ids: ["month"])
    }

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

        func screen(_ title: String, line: UInt = #line) {
            let segment = app.buttons[title].firstMatch
            XCTAssertTrue(segment.waitForExistence(timeout: 8), "Missing the \(title) screen", line: line)
            segment.click()
        }

        app.navigateToArea("3")
        screen("Goals")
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

        // Cards: the sample's two cards, a new one, and the purchase it wins.
        app.navigateToArea("7")
        XCTAssertTrue(element("card-picks").waitForExistence(timeout: 8))
        click("card-new")
        fill("card-search", "sapphire")
        XCTAssertTrue(element("card-pick-chase.sapphire-preferred").waitForExistence(timeout: 5))
        click("card-custom")
        fill("card-name", "Fixture Grocer")
        fill("card-base", "1")
        click("card-add-bonus")
        fill("card-bonus-rate", "4")
        XCTAssertFalse(element("card-save").isEnabled)
        click("card-bonus-categories")
        let groceries = app.menuItems["Groceries"].firstMatch
        XCTAssertTrue(groceries.waitForExistence(timeout: 5))
        groceries.click()
        click("card-save")
        XCTAssertTrue(element("card-save").waitForNonExistence(timeout: 6))
        fill("shop-amount", "100")
        element("shop-category").click()
        app.menuItems["Groceries"].firstMatch.click()
        let reward = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND (value == %@ OR label == %@ OR title == %@)",
            "shop-reward-", "$4.00", "$4.00", "$4.00"
        )).firstMatch
        XCTAssertTrue(reward.waitForExistence(timeout: 6))

        app.navigateToArea("6")
        screen("Patterns")
        click("insight-subscriptions.detected")
        let receipt = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "plan-entry-")).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 6))
        receipt.click()
        hasValue("transaction-category", "Subscriptions")
        click("transaction-close")
        XCTAssertTrue(element("transactions-table").exists)
    }

    @MainActor
    func testAccountsCanBeRenamedAndRestored() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        app.navigateToArea("1")
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        window.buttons["Accounts"].firstMatch.click()
        let row = window.buttons["account-row-sample.credit"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        func names(_ text: String, line: UInt = #line) {
            let named = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", text), object: row)
            XCTAssertEqual(XCTWaiter.wait(for: [named], timeout: 6), .completed, "Expected \(text)", line: line)
        }
        func rename(_ choice: String, line: UInt = #line) {
            let open = window.buttons["account-rename"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 6), line: line)
            open.click()
            // An alert drops its field's identifier.
            let field = window.sheets.firstMatch.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 6), line: line)
            if choice == "Save" {
                field.click()
                field.typeKey("a", modifierFlags: .command)
                field.typeText("Travel card")
            }
            // The Touch Bar repeats the alert's buttons, so press the one in the alert.
            window.sheets.firstMatch.buttons[choice].firstMatch.click()
        }
        names("Everyday Cash Card")
        row.click()
        rename("Save")
        names("Travel card")
        rename("Use original name")
        names("Everyday Cash Card")
    }
}
