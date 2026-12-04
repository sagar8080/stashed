import XCTest

final class StatementImportUITests: XCTestCase {
    @MainActor
    func testPDFReviewPostsToEncryptedWorkspaceAndTransactionLedger() throws {
        continueAfterFailure = false
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "november", withExtension: "pdf"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("november.pdf")
        try FileManager.default.copyItem(at: fixture, to: source)

        let app = XCUIApplication()
        app.launchEnvironment["STASHED_EPHEMERAL_UI_TEST"] = "1"
        app.launchArguments = [
            "-personalWorkspace", "NO", "-menuBarEnabled", "NO", "-ApplePersistenceIgnoreState", "YES",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"
        ]
        app.launch()
        defer { app.terminate() }
        // This title is available only with the temporary store and injected credential provider.
        let window = app.openIsolatedWorkspace()
        XCTAssertTrue(window.waitForExistence(timeout: 10), "The isolated test workspace must be active before importing.")
        func item(_ id: String) -> XCUIElement {
            window.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func waitForValue(_ element: XCUIElement, _ text: String, line: UInt = #line) {
            let predicate = NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@ OR label CONTAINS %@", text, text, text)
            let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, "Expected \(text)", line: line)
        }
        func text(_ value: String, in parent: XCUIElement) -> XCUIElement {
            parent.staticTexts.matching(NSPredicate(format: "value == %@ OR title == %@ OR label == %@", value, value, value)).firstMatch
        }

        let unlock = item("unlock-personal")
        XCTAssertTrue(unlock.waitForExistence(timeout: 6))
        unlock.click()
        XCTAssertTrue(window.staticTexts["Your first account"].waitForExistence(timeout: 6))
        app.typeKey("i", modifierFlags: .command)
        let choose = item("import-choose-file")
        XCTAssertTrue(choose.waitForExistence(timeout: 8))
        choose.click()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(source.path)
        app.typeKey(.return, modifierFlags: [])
        let selectable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [selectable], timeout: 8), .completed)
        app.typeKey(.return, modifierFlags: [])

        let sheet = window.sheets.firstMatch
        XCTAssertTrue(text("$107.32", in: sheet).waitForExistence(timeout: 12))
        XCTAssertTrue(text("$100.00", in: sheet).exists)
        waitForValue(item("import-balance"), "-191.6")
        let account = item("import-account-name")
        account.click()
        account.typeText("Harbor fixture card")
        let commit = item("import-commit")
        XCTAssertTrue(commit.isEnabled)
        commit.click()

        XCTAssertTrue(text("Imported 4 new transactions.", in: window).waitForExistence(timeout: 8))
        item("destination-transactions").click()
        waitForValue(item("ledger-count"), "4 entries")
        item("ledger-scope-transfers").click()
        waitForValue(item("ledger-count"), "1 entry")
        XCTAssertTrue(text("Autopay Payment", in: item("transactions-table")).exists)
        item("ledger-scope-debits").click()
        waitForValue(item("ledger-count"), "3 entries")
        let search = item("ledger-search")
        search.click()
        search.typeText("Spotify")
        waitForValue(item("ledger-count"), "1 entry")
        XCTAssertTrue(text("\u{2212}$12.99", in: item("transactions-table")).exists)
    }
}
