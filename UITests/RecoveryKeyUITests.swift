import XCTest

final class RecoveryKeyUITests: XCTestCase {
    @MainActor
    func testFirstUnlockShowsTheRecoveryKeyOnceAndRequiresConfirmation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["STASHED_EPHEMERAL_UI_TEST"] = "1"
        // Start without a provisioned ledger, as on a person's first unlock.
        app.launchEnvironment["STASHED_TEST_RECOVERY"] = "1"
        app.launchArguments = ["-menuBarEnabled", "NO", "-ApplePersistenceIgnoreState", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.openIsolatedWorkspace()
        let unlock = window.buttons["unlock-personal"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        unlock.click()

        let key = app.staticTexts["recovery-key-text"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        let shown = try XCTUnwrap(key.value as? String)
        XCTAssertEqual(shown.split(separator: "-").count, 14)
        let proceed = app.buttons["recovery-key-continue"]
        XCTAssertFalse(proceed.isEnabled)
        app.checkBoxes["recovery-key-stored"].click()
        XCTAssertTrue(proceed.isEnabled)
        proceed.click()
        XCTAssertTrue(key.waitForNonExistence(timeout: 6))

        // A confirmed key is never shown again, including after locking and unlocking.
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(unlock.waitForExistence(timeout: 6))
        unlock.click()
        XCTAssertTrue(window.staticTexts["Your first account"].waitForExistence(timeout: 6))
        XCTAssertFalse(key.exists)
    }
}
