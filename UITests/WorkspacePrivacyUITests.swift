import XCTest

final class WorkspacePrivacyUITests: XCTestCase {
    @MainActor
    func testPersonalWorkspaceStartsLockedRejectsDeniedAuthenticationAndRelocks() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["STASHED_EPHEMERAL_UI_TEST"] = "1"
        app.launchEnvironment["STASHED_TEST_LOCK"] = "1"
        app.launchArguments = ["-menuBarEnabled", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.openIsolatedWorkspace()
        let unlock = window.buttons["unlock-personal"]
        let ledger = window.staticTexts["Your first account"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        app.typeKey("i", modifierFlags: .command)
        XCTAssertFalse(window.buttons["import-choose-file"].exists)
        unlock.click()
        let dismiss = app.buttons["OK"].firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 6))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(unlock.exists)
        XCTAssertFalse(ledger.exists)
        unlock.click()
        XCTAssertTrue(ledger.waitForExistence(timeout: 6))
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(unlock.waitForExistence(timeout: 6))
        XCTAssertFalse(ledger.exists)
        unlock.click()
        XCTAssertTrue(ledger.waitForExistence(timeout: 6))
        XCTAssertTrue(unlock.waitForExistence(timeout: 12))
        XCTAssertFalse(ledger.exists)
    }
}
