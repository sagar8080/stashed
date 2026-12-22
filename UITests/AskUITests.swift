import XCTest

/// A change asked for in one line: nothing moves before Approve, Undo puts it back, and Decline leaves it alone.
final class AskUITests: XCTestCase {
    @MainActor
    func testABudgetIsProposedApprovedUndoneAndDeclined() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func item(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        func limit(_ text: String, line: UInt = #line) {
            app.windows.firstMatch.buttons["area-plan"].firstMatch.click()
            XCTAssertTrue(item("budget-category-dining").waitForExistence(timeout: 10), line: line)
            item("budget-category-dining").click()
            let shows = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: app.textFields["budget-limit"].firstMatch)
            XCTAssertEqual(XCTWaiter.wait(for: [shows], timeout: 6), .completed, "The dining limit should be \(text)", line: line)
            app.windows.firstMatch.buttons["area-ask"].firstMatch.click()
        }
        func status(_ text: String, line: UInt = #line) {
            let shows = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text), object: item("proposal-status"))
            XCTAssertEqual(XCTWaiter.wait(for: [shows], timeout: 8), .completed, text, line: line)
        }
        XCTAssertTrue(app.windows.firstMatch.buttons["area-ask"].firstMatch.waitForExistence(timeout: 12))
        limit("550")
        XCTAssertTrue(item("ask-field").waitForExistence(timeout: 8))
        item("ask-field").click()
        app.typeText("set my dining budget to $400\r")
        XCTAssertTrue(item("proposal-approve").waitForExistence(timeout: 12))
        limit("550")
        item("proposal-approve").click()
        status("Approved")
        limit("400")
        item("proposal-undo").click()
        status("Undone")
        limit("550")
        item("proposal-reopen").click()
        XCTAssertTrue(item("proposal-decline").waitForExistence(timeout: 6))
        item("proposal-decline").click()
        status("Declined")
        limit("550")
    }
}
