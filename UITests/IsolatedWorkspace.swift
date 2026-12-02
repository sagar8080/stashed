import XCTest

extension XCUIApplication {
    @MainActor func openIsolatedWorkspace() -> XCUIElement {
        activate()
        let window = windows["Stashed UI Test Workspace"]
        // Another running Stashed instance can leave this test instance with only its menu.
        // Navigate > Overview presents the window and leaves the personal ledger locked.
        if !window.waitForExistence(timeout: 3) { typeKey("1", modifierFlags: .command) }
        return window
    }
}
