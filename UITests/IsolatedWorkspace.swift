import XCTest

extension XCUIApplication {
    /// The Navigate menu keeps these shortcuts available when the sidebar is collapsed.
    @MainActor func navigateToArea(_ shortcut: String) {
        activate()
        typeKey(shortcut, modifierFlags: .command)
    }

    @MainActor func openIsolatedWorkspace() -> XCUIElement {
        activate()
        let window = windows["Stashed UI Test Workspace"]
        // Another running Stashed instance can leave this test instance with only its menu.
        // Navigate > Today presents the window and leaves the personal ledger locked.
        if !window.waitForExistence(timeout: 3) { typeKey("1", modifierFlags: .command) }
        return window
    }
}
