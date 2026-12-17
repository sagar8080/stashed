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
        item("import-manual-review").click()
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
        app.navigateToArea("2")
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

    @MainActor
    func testMixedBatchReachesOverviewWithoutReview() throws {
        continueAfterFailure = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ name: String, _ content: String) throws {
            try Data(content.utf8).write(to: folder.appendingPathComponent(name))
        }
        try write("alpha.csv", """
        Institution,Example Bank
        Checking account statement
        Account ending in 0101
        Currency,USD
        Statement period: 2025-01-01 to 2025-02-28
        Opening balance,80.00
        Closing balance as of 2025-02-28,430.00
        Date,Description,Amount
        2025-01-02,Payroll,500.00
        2025-01-31,Transfer to savings,-100.00
        2025-02-16,Credit card payment,-50.00
        """)
        try write("second.csv", """
        Institution,Card Bank
        Credit card statement
        Account ending in 0101
        Currency,USD
        Statement period: 2025-01-01 to 2025-02-28
        Opening balance,0.00
        Closing balance as of 2025-02-28,0.00
        Date,Description,Amount
        2025-01-09,Whole Foods,-60.00
        2025-02-09,Whole Foods refund,10.00
        2025-02-16,Payment thank you,50.00
        """)
        try write("third.ofx", """
        <OFX><STMTRS><CURDEF>USD</CURDEF><BANKACCTFROM><BANKID>Example</BANKID><ACCTID>0022</ACCTID><ACCTTYPE>SAVINGS</ACCTTYPE></BANKACCTFROM>
        <BANKTRANLIST><DTSTART>20250101120000</DTSTART><DTEND>20250228120000</DTEND>
        <STMTTRN><TRNTYPE>XFER</TRNTYPE><DTPOSTED>20250201120000</DTPOSTED><TRNAMT>100</TRNAMT><FITID>1</FITID><NAME>Transfer from checking</NAME></STMTTRN>
        <STMTTRN><TRNTYPE>INT</TRNTYPE><DTPOSTED>20250225120000</DTPOSTED><TRNAMT>2</TRNAMT><FITID>2</FITID><NAME>Interest earned</NAME></STMTTRN>
        </BANKTRANLIST><LEDGERBAL><BALAMT>122</BALAMT><DTASOF>20250228120000</DTASOF></LEDGERBAL></STMTRS></OFX>
        """)
        let app = XCUIApplication()
        app.launchEnvironment["STASHED_EPHEMERAL_UI_TEST"] = "1"
        app.launchArguments = ["-menuBarEnabled", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.openIsolatedWorkspace()
        XCTAssertTrue(window.waitForExistence(timeout: 8), "Open the isolated workspace before presenting the file picker.")
        func item(_ id: String) -> XCUIElement {
            window.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func press(_ id: String, line: UInt = #line) {
            let control = item(id)
            XCTAssertTrue(control.waitForExistence(timeout: 10), "Missing \(id)", line: line)
            control.click()
        }
        func expectText(_ id: String, _ value: String, timeout: TimeInterval = 10, line: UInt = #line) {
            let predicate = NSPredicate(format: "value CONTAINS[c] %@ OR label CONTAINS[c] %@ OR title CONTAINS[c] %@", value, value, value)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: item(id))],
                                          timeout: timeout), .completed, "Expected \(value) in \(id)", line: line)
        }

        press("unlock-personal")
        XCTAssertTrue(window.staticTexts["Your first account"].waitForExistence(timeout: 8))
        app.typeKey("i", modifierFlags: .command)
        press("import-choose-file")
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(folder.path + "/")
        app.typeKey(.return, modifierFlags: [])
        // Select the entire mixed batch in the isolated fixture directory.
        let firstFile = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH %@ OR value BEGINSWITH %@ OR title BEGINSWITH %@",
            "alpha", "alpha", "alpha")).firstMatch
        XCTAssertTrue(firstFile.waitForExistence(timeout: 8))
        firstFile.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(.return, modifierFlags: [])
        // No clicks, confirmations or edits after the handoff.
        expectText("overview-income", "$502", timeout: 20)
        expectText("overview-spending", "$50")
        expectText("overview-net", "$452")
        expectText("overview-worth", "$552")
        XCTAssertTrue(item("flow-groceries").waitForExistence(timeout: 6))
        XCTAssertFalse(item("import-commit").exists)
        XCTAssertFalse(item("overview-month").exists)
    }
}

extension StatementImportUITests {
    @MainActor
    func testUnreconciledPDFImportsForReviewAndPostsAfterCorrection() throws {
        continueAfterFailure = false
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try ArchiveStatementFixture.write(0, to: source, closingAdjustment: 1)
        defer { try? FileManager.default.removeItem(at: source) }
        let app = XCUIApplication()
        app.launchEnvironment["STASHED_EPHEMERAL_UI_TEST"] = "1"
        app.launchArguments = ["-personalWorkspace", "NO", "-menuBarEnabled", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.openIsolatedWorkspace()
        func item(_ id: String) -> XCUIElement {
            window.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        item("unlock-personal").click()
        XCTAssertTrue(window.staticTexts["Your first account"].waitForExistence(timeout: 8))
        app.typeKey("i", modifierFlags: .command)
        item("import-manual-review").click()
        item("import-choose-file").click()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(source.path)
        app.typeKey(.return, modifierFlags: [])
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
        app.typeKey(.return, modifierFlags: [])

        for text in ["$1.00 below the printed balance", "opens at $4,200.00. Net activity is +$976.00",
                     "That gives $5,176.00. The statement closes at $5,177.00"] {
            let match = NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@ OR label CONTAINS %@", text, text, text)
            XCTAssertTrue(window.staticTexts.matching(match).firstMatch.waitForExistence(timeout: 10), "Expected " + text)
        }
        item("import-for-review").click()
        let resolve = item("review-statement-drafts")
        XCTAssertTrue(resolve.waitForExistence(timeout: 10))
        resolve.click()
        let name = item("import-account-name")
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        name.click()
        name.typeText("Cedar reconciliation test")
        XCTAssertFalse(item("review-post").isEnabled)
        item("review-add-row").click()
        let description = item("review-description")
        XCTAssertTrue(description.waitForExistence(timeout: 8))
        description.click()
        description.typeText("Interest")
        let amount = item("review-amount")
        amount.click()
        amount.typeText("1.00")
        item("review-apply").click()
        let saveEdits = item("review-save-edits")
        XCTAssertTrue(saveEdits.waitForExistence(timeout: 6))
        saveEdits.click()
        XCTAssertTrue(saveEdits.waitForNonExistence(timeout: 6))
        let post = item("review-post")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: post)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
        post.click()
        XCTAssertTrue(window.staticTexts["Reviewed statement posted to the ledger."].waitForExistence(timeout: 10))
        XCTAssertFalse(resolve.exists)
        app.navigateToArea("2")
        XCTAssertTrue(window.staticTexts["Interest"].firstMatch.waitForExistence(timeout: 8))
    }
}
