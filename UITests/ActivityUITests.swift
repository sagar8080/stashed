import XCTest

/// Review one decision at a time, and tags, views and changes to several entries in Transactions.
final class ActivityUITests: XCTestCase {
    @MainActor private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        app.navigateToArea("2")
        return app
    }

    @MainActor private func item(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func click(_ id: String, in app: XCUIApplication, line: UInt = #line) {
        XCTAssertTrue(item(id, in: app).waitForExistence(timeout: 8), id, line: line)
        item(id, in: app).click()
    }

    @MainActor private func expect(_ id: String, _ text: String, in app: XCUIApplication, line: UInt = #line) {
        let shows = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text), object: item(id, in: app))
        XCTAssertEqual(XCTWaiter.wait(for: [shows], timeout: 8), .completed, "\(id) should show \(text)", line: line)
    }

    @MainActor private func capture(_ name: String, in app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testReviewDecidesOneAtATimeAndUndoes() {
        let app = launch()
        click("Review", in: app)
        // The choice of card or list is remembered. A launch argument would pin it, so it is set here.
        click("review-deck", in: app)
        XCTAssertTrue(item("review-card", in: app).waitForExistence(timeout: 10))
        capture("Review card", in: app)
        let left = item("review-left", in: app)
        // The count is plain text, which macOS reports as a label or as a value.
        func count() -> String { left.exists ? [left.label, left.value as? String ?? ""].first { !$0.isEmpty } ?? "" : "" }
        let before = count()
        XCTAssertFalse(before.isEmpty)
        // Putting an item off takes it out of the queue, and Undo puts it back.
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(item("review-undo", in: app).waitForExistence(timeout: 8))
        XCTAssertNotEqual(count(), before)
        click("review-undo", in: app)
        expect("review-left", before, in: app)
        // The same queue as a list, and back.
        click("review-list", in: app)
        XCTAssertTrue(item("review-card", in: app).waitForNonExistence(timeout: 6))
        capture("Review list", in: app)
        click("review-deck", in: app)
        XCTAssertTrue(item("review-card", in: app).waitForExistence(timeout: 6))
    }

    @MainActor
    func testTagsViewsAndChangesToSeveralEntries() {
        let app = launch()
        expect("ledger-count", "entries", in: app)
        click("ledger-search", in: app)
        app.typeText("groceries")
        XCTAssertTrue(item("ledger-clear-filters", in: app).waitForExistence(timeout: 6))
        click("ledger-select", in: app)
        click("ledger-select-all", in: app)
        expect("ledger-selected-count", "selected", in: app)
        click("ledger-bulk-tags", in: app)
        click("ledger-bulk-new-tag", in: app)
        app.typeText("Fixture trip\r")
        XCTAssertTrue(item("decision-undo", in: app).waitForExistence(timeout: 6))
        capture("Several selected", in: app)
        app.typeKey(.escape, modifierFlags: [])
        click("ledger-select-done", in: app)

        // The tag filters the list, shows its own total, and the filters can be kept.
        click("ledger-clear-filters", in: app)
        click("ledger-tags", in: app)
        click("tag-filter-Fixture trip", in: app)
        XCTAssertTrue(item("ledger-tag-total", in: app).waitForExistence(timeout: 6))
        click("ledger-save-view", in: app)
        XCTAssertTrue(item("ledger-view-name", in: app).waitForExistence(timeout: 6))
        click("ledger-view-save", in: app)
        XCTAssertTrue(item("ledger-view-Fixture trip", in: app).waitForExistence(timeout: 6))
        capture("Tag and view", in: app)
        click("ledger-clear-filters", in: app)
        XCTAssertTrue(item("ledger-tag-total", in: app).waitForNonExistence(timeout: 6))
        click("ledger-view-Fixture trip", in: app)
        XCTAssertTrue(item("ledger-tag-total", in: app).waitForExistence(timeout: 6))
    }
}
