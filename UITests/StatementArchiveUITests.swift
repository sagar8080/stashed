import XCTest

final class StatementArchiveUITests: XCTestCase {
    @MainActor
    func testSelectFiveYearsOfPDFsImportMatchingStatementsAndInspectHistory() throws {
        continueAfterFailure = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for i in 0..<60 {
            let filename = String(format: "Cedar-%04d-%02d.pdf", 2021 + i / 12, i % 12 + 1)
            try ArchiveStatementFixture.write(i, to: folder.appendingPathComponent(filename))
        }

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
        press("import-manual-review")
        press("import-choose-file")
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(folder.path + "/")
        app.typeKey(.return, modifierFlags: [])
        // Every file in this freshly created directory belongs to the same fictional checking account.
        let firstPDF = app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH %@ OR value BEGINSWITH %@ OR title BEGINSWITH %@",
            "Cedar-2021-01", "Cedar-2021-01", "Cedar-2021-01")).firstMatch
        XCTAssertTrue(firstPDF.waitForExistence(timeout: 8))
        firstPDF.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(.return, modifierFlags: [])
        expectText("import-batch-progress", "of 60")
        let name = item("import-account-name")
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.click()
        name.typeText("Cedar Checking")
        press("import-reuse-account")
        press("import-commit")
        expectText("import-batch-progress", "1 imported")
        press("import-matching-pdfs")
        press("import-confirm-matching-pdfs")
        expectText("import-batch-summary", "60 of 60", timeout: 120)
        press("import-view-history")
        expectText("history-month", "December 2025")
        expectText("history-value", "$2,482")
        let screen = XCTAttachment(screenshot: window.screenshot())
        screen.name = "Five years in Stashed History"
        screen.lifetime = .keepAlways
        add(screen)
        press("history-earlier")
        expectText("history-month", "November 2025")
        expectText("history-value", "$2,005")
        press("history-ledger")
        expectText("ledger-count", "4 entries")
    }
}
