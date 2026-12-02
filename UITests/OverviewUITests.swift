import XCTest

final class OverviewUITests: XCTestCase {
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

        expectText("overview-month", "November 2026")
        expectText("overview-worth", "$48,250.00")
        capture("Stashed — November overview")
        click("month-previous")
        expectText("overview-month", "October 2026")
        expectText("overview-worth", "$45,600.00")
        click("month-next")
        expectText("overview-month", "November 2026")

        click("rail-flow")
        click("flow-groceries")
        expectText("flow-show-entries", "4 ledger entries")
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

        click("destination-accounts")
        let checking = window.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@ OR title CONTAINS %@", "Everyday Checking", "Everyday Checking", "Everyday Checking")
        ).firstMatch
        XCTAssertTrue(checking.waitForExistence(timeout: 6))
        click("rail-top")
        expectText("overview-worth", "$48,250.00")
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
        click("rail-top")
        expectText("overview-month", "November 2026")
        capture("Stashed — resized overview")
    }
}
