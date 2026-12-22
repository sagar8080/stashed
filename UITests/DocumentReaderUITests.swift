import XCTest

final class DocumentReaderUITests: XCTestCase {
    @MainActor
    func testPDFReaderSelectionAndSourceBoundPosting() throws {
        continueAfterFailure = false
        let bundle = Bundle(for: Self.self)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        func fixture(_ ext: String) throws -> URL {
            let original = try XCTUnwrap(bundle.url(forResource: "docling-checking", withExtension: ext))
            let copy = folder.appendingPathComponent(original.lastPathComponent)
            try FileManager.default.copyItem(at: original, to: copy)
            return copy
        }
        let pdf = try fixture("pdf")
        let extraction = try fixture("stashed-extract")
        let wrong = folder.appendingPathComponent("other.stashed-extract")
        var other = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: extraction)) as? [String: Any])
        other["sourceSHA256"] = String(repeating: "0", count: 64)
        try JSONSerialization.data(withJSONObject: other).write(to: wrong)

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
        func waitForText(_ text: String, within element: XCUIElement, timeout: TimeInterval = 12, line: UInt = #line) {
            let predicate = NSPredicate(format: "value CONTAINS %@ OR title CONTAINS %@ OR label CONTAINS %@", text, text, text)
            XCTAssertTrue(element.staticTexts.matching(predicate).firstMatch.waitForExistence(timeout: timeout), "Expected \(text)", line: line)
        }
        func choose(_ url: URL, line: UInt = #line) {
            let open = app.buttons["Open"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 8), line: line)
            app.typeKey("g", modifierFlags: [.command, .shift])
            app.typeText(url.path)
            app.typeKey(.return, modifierFlags: [])
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: open)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed, line: line)
            app.typeKey(.return, modifierFlags: [])
        }
        func reader(_ title: String, line: UInt = #line) {
            let menu = item("import-pdf-reader")
            XCTAssertTrue(menu.waitForExistence(timeout: 8), line: line)
            menu.click()
            let action = app.menuItems[title].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5), line: line)
            action.click()
        }

        item("unlock-personal").click()
        XCTAssertTrue(window.staticTexts["Your first account"].waitForExistence(timeout: 12))
        app.typeKey("i", modifierFlags: .command)
        item("import-manual-review").click()
        item("import-choose-file").click()
        choose(pdf)
        reader("Recognize table layout on this Mac")
        waitForText("Table layout recognized on this Mac", within: window, timeout: 60)
        waitForText("rose by $976.00, from $4,200.00 to $5,176.00", within: window)
        reader("Choose Docling extraction…")
        choose(wrong)
        waitForText("belongs to a different PDF", within: window)
        XCTAssertFalse(item("import-commit").isEnabled)
        reader("Choose Docling extraction…")
        choose(extraction)
        waitForText("Docling extraction matched to this PDF", within: window)
        waitForText("rows reconcile to the printed balances", within: window)
        waitForText("rose by $976.00, from $4,200.00 to $5,176.00", within: window)
        waitForText("$3,200.00", within: window)
        waitForText("$2,224.00", within: window)
        let account = item("import-account-name")
        account.click()
        account.typeText("Cedar fixture checking")
        let commit = item("import-commit")
        XCTAssertTrue(commit.isEnabled)
        commit.click()
        waitForText("Imported 4 new transactions.", within: window)
        app.navigateToArea("2")
        waitForText("Cedar Payroll", within: item("transactions-table"))
        waitForText("Aldi Groceries", within: item("transactions-table"))
    }
}
