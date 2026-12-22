import XCTest

final class OverviewUITests: XCTestCase {
    @MainActor
    func testOverviewOpensFromHomeAndSwitchesPeriod() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-menuBarEnabled", "NO", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["area-home"].firstMatch.waitForExistence(timeout: 12))
        let overview = window.buttons["Overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 8))
        overview.click()
        let month = window.descendants(matching: .any)["overview-month"].firstMatch
        let allTime = window.radioButtons["All time"].firstMatch
        XCTAssertTrue(allTime.waitForExistence(timeout: 8))
        XCTAssertFalse(month.exists)
        window.radioButtons["Month"].firstMatch.click()
        XCTAssertTrue(month.waitForExistence(timeout: 5))
        allTime.click()
        XCTAssertTrue(month.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testCompatibleReaderKeepsOverviewAvailable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-legacyReports", "YES",
                               "-menuBarEnabled", "NO", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        app.activate()
        let window = app.windows.firstMatch
        app.navigateToArea("1")
        let overview = window.buttons["Overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 10))
        overview.click()
        let income = window.descendants(matching: .any).matching(identifier: "overview-income").firstMatch
        XCTAssertTrue(income.waitForExistence(timeout: 10))
        XCTAssertFalse(window.radioButtons["Money movement"].firstMatch.exists)
        income.click()
        let count = window.descendants(matching: .any).matching(identifier: "ledger-count").firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 8))
    }

    @MainActor
    func testMovementSourcesFilterRoutesAndReturnToOperatingFlows() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-menuBarEnabled", "NO", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        app.activate()
        let window = app.windows.firstMatch
        app.navigateToArea("1")
        let overview = window.buttons["Overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 10))
        overview.click()
        let movement = window.radioButtons["Money movement"].firstMatch
        XCTAssertTrue(movement.waitForExistence(timeout: 10))
        movement.click()
        let source = window.descendants(matching: .any).matching(identifier: "movement-source").firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        // The routes can start below the edge of a short window.
        for _ in 0..<6 where !source.isHittable { window.scrollViews.containing(.any, identifier: "movement-source").firstMatch.scroll(byDeltaX: 0, deltaY: -160) }
        source.click()
        let reset = window.buttons["Show all routes"].firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 6))
        reset.click()
        window.radioButtons["Income & spending"].firstMatch.click()
        XCTAssertFalse(source.exists)
    }

    @MainActor
    func testAllTimeIncomeOpensEveryPostedMonth() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-menuBarEnabled", "NO", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        app.navigateToArea("1")
        let overview = window.buttons["Overview"].firstMatch
        XCTAssertTrue(overview.waitForExistence(timeout: 10))
        overview.click()
        let income = window.descendants(matching: .any).matching(identifier: "overview-income").firstMatch
        XCTAssertTrue(income.waitForExistence(timeout: 8))
        XCTAssertTrue(window.radioButtons["All time"].firstMatch.exists)
        XCTAssertFalse(window.descendants(matching: .any).matching(identifier: "overview-month").firstMatch.exists)
        // Scrolling past the balance chart must leave All Time selected.
        let sections = window.descendants(matching: .any).matching(identifier: "overview-sections").firstMatch
        sections.click()
        let ledger = app.menuItems.matching(identifier: "rail-ledger").firstMatch
        XCTAssertTrue(ledger.waitForExistence(timeout: 5))
        ledger.click()
        let table = window.descendants(matching: .any).matching(identifier: "overview-ledger-table").firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 6))
        XCTAssertFalse(window.descendants(matching: .any).matching(identifier: "overview-month").firstMatch.exists)
        overview.click()
        income.click()
        // Two posts per month across nine months and a single bonus.
        let count = window.descendants(matching: .any).matching(identifier: "ledger-count").firstMatch
        let expected = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "19 entries", "19 entries")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: count)],
                                      timeout: 8), .completed)
        let monthly = window.radioButtons["Month"].firstMatch
        XCTAssertTrue(monthly.waitForExistence(timeout: 5))
        monthly.click()
        let oneMonth = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "2 entries", "2 entries")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: oneMonth, object: count)],
                                      timeout: 8), .completed)
    }

    @MainActor
    func testCalendarOpensOnlySpendingForTheSelectedDay() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-stashedScrollY", "1400"]
        app.launch()
        let window = app.windows.firstMatch
        app.navigateToArea("1")
        func item(_ id: String) -> XCUIElement { window.descendants(matching: .any).matching(identifier: id).firstMatch }
        let day = item("spend-day-26")
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: day)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 12), .completed)
        let chart = XCTAttachment(screenshot: window.screenshot())
        chart.name = "November spending calendar"
        chart.lifetime = .keepAlways
        add(chart)
        day.click()
        // November 26 also contains both sides of a $1,250 savings transfer.
        let expected = [("ledger-count", "1 entry"), ("ledger-spending", "$191")].map { id, text in
            XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text), object: item(id))
        }
        XCTAssertEqual(XCTWaiter.wait(for: expected, timeout: 6), .completed)
        XCTAssertTrue(app.staticTexts["Corner Market"].exists)
    }

    @MainActor
    func testSampleOverviewDrillsIntoLedgerAndRespondsToWindowSize() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        let window = app.windows.firstMatch
        app.navigateToArea("1")
        XCTAssertTrue(window.waitForExistence(timeout: 15))

        func item(_ id: String) -> XCUIElement {
            window.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func expectText(_ id: String, _ text: String, line: UInt = #line) {
            let predicate = NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@ OR title CONTAINS[c] %@", text, text, text)
            let ready = XCTNSPredicateExpectation(predicate: predicate, object: item(id))
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, "Expected \(id) to contain \(text)", line: line)
        }
        func click(_ id: String, line: UInt = #line) {
            if ["rail-flow", "rail-balance", "rail-ledger"].contains(id) {
                item("overview-sections").click()
                let entry = app.menuItems.matching(identifier: id).firstMatch
                XCTAssertTrue(entry.waitForExistence(timeout: 5), "Missing overview section", line: line)
                entry.click()
                return
            }
            let control = item(id)
            XCTAssertTrue(control.waitForExistence(timeout: 6), "Missing \(id)", line: line)
            control.click()
        }
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func screen(_ title: String, line: UInt = #line) {
            let segment = title == "Month" ? window.radioButtons[title].firstMatch : window.buttons[title].firstMatch
            XCTAssertTrue(segment.waitForExistence(timeout: 6), "Missing the \(title) screen", line: line)
            segment.click()
        }

        // The window opens on Home, with the sample's safe-to-spend figure and forecast.
        XCTAssertTrue(item("today-safe").waitForExistence(timeout: 8))
        XCTAssertTrue(item("today-forecast").exists)
        capture("Stashed — Home")
        screen("Overview")
        XCTAssertTrue(window.radioButtons["All time"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(item("overview-month").exists)
        screen("Month")
        expectText("overview-month", "November 2026")
        expectText("overview-worth", "$48,250")
        capture("Stashed — November overview")
        click("month-previous")
        expectText("overview-month", "October 2026")
        expectText("overview-worth", "$45,600")
        click("month-next")
        expectText("overview-month", "November 2026")

        click("rail-flow")
        click("balance-check-accounts")
        XCTAssertTrue(item("balance-check-account").waitForExistence(timeout: 5))
        click("balance-check-accounts")
        click("balance-check-transfers")
        expectText("flow-show-entries", "Show 6 transactions")
        click("flow-linked-transfer")
        expectText("overview-ledger-toggle", "2 entries")
        expectText("overview-ledger-toggle", "Everyday Cash Card")
        click("rail-flow")
        click("flow-show-entries")
        expectText("overview-ledger-toggle", "Net transfers")
        click("rail-flow")
        // The smaller real categories stay available individually, with merchant evidence.
        expectText("flow-remainder", "2 more")
        click("flow-category-toggle")
        XCTAssertFalse(item("flow-remainder").exists)
        click("flow-subscriptions")
        expectText("flow-show-entries", "Show 3 transactions")
        click("flow-merchant")
        expectText("overview-ledger-toggle", "1 entry")
        expectText("overview-ledger-toggle", "Subscriptions")
        click("rail-flow")
        click("flow-category-toggle")
        click("flow-groceries")
        expectText("flow-show-entries", "Show 4 transactions")
        click("flow-show-entries")
        XCTAssertTrue(item("overview-ledger-table").waitForExistence(timeout: 6))
        expectText("overview-ledger-toggle", "Groceries")
        click("ledger-reset")
        XCTAssertFalse(item("ledger-reset").exists)

        click("rail-balance")
        let day = item("balance-day-picker")
        XCTAssertTrue(day.waitForExistence(timeout: 6))
        day.click()
        let november30 = app.menuItems.matching(NSPredicate(format: "title CONTAINS %@ OR label CONTAINS %@", "Nov 30", "Nov 30")).firstMatch
        XCTAssertTrue(november30.waitForExistence(timeout: 5))
        november30.click()
        expectText("balance-day-picker", "November 30")
        click("balance-show-entries")
        expectText("overview-ledger-toggle", "November 30")
        XCTAssertTrue(item("overview-ledger-table").waitForExistence(timeout: 6))

        screen("Accounts")
        let checking = window.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@ OR title CONTAINS %@", "Everyday Checking", "Everyday Checking", "Everyday Checking")
        ).firstMatch
        XCTAssertTrue(checking.waitForExistence(timeout: 6))
        // The sidebar also names the account, so wait for a control only Accounts has.
        XCTAssertTrue(window.radioButtons["All accounts"].firstMatch.waitForExistence(timeout: 6))
        // Overview is a tab of Home.
        app.navigateToArea("1")
        screen("Overview")
        expectText("overview-worth", "$48,250")
        app.buttons["Add data"].firstMatch.click()
        let sheet = window.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 6))
        sheet.buttons["Close"].click()

        let widthBefore = window.frame.width
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -2, dy: -2))
        // Preserve room for the narrow layout on a large display, or expand an already narrow window.
        let adjustment: CGFloat = widthBefore > 930 ? max(850 - widthBefore, -400) : 95
        corner.click(forDuration: 0.15, thenDragTo: corner.withOffset(CGVector(dx: adjustment, dy: -20)))
        XCTAssertGreaterThan(abs(window.frame.width - widthBefore), 20)
        click("rail-flow")
        XCTAssertTrue(item("flow-groceries").waitForExistence(timeout: 6))
        screen("Overview")
        XCTAssertTrue(window.radioButtons["All time"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(item("overview-month").exists)
        screen("Month")
        expectText("overview-month", "November 2026")
        capture("Stashed — resized overview")
        click("overview-spending")
        expectText("ledger-spending", "$3,850")
        XCTAssertTrue(item("ledger-clear-filters").exists)
    }
}

final class PulseUITests: XCTestCase {
    @MainActor func testPulseLensesAndPrivacyCurtain() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-menuBarEnabled", "NO", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["area-spending"].firstMatch.waitForExistence(timeout: 12))
        window.buttons["area-spending"].firstMatch.click()
        let insights = window.buttons["Insights"].firstMatch
        XCTAssertTrue(insights.waitForExistence(timeout: 8))
        insights.click()
        for (lens, heading) in [("Changes", "What moved spending?"), ("Calendar", "Individual purchases"),
                                ("What if", "Monthly investment"), ("Trends", "Monthly budget")] {
            let tab = window.buttons[lens].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8))
            tab.click()
            XCTAssertTrue(window.staticTexts[heading].firstMatch.waitForExistence(timeout: 8), lens)
        }
        window.buttons["Hide workspace"].firstMatch.click()
        XCTAssertTrue(window.buttons["Show workspace"].waitForExistence(timeout: 5))
        XCTAssertFalse(window.staticTexts["Monthly budget"].exists)
        window.buttons["Show workspace"].click()
        XCTAssertTrue(window.staticTexts["Monthly budget"].firstMatch.waitForExistence(timeout: 8))
    }
}
