import XCTest

/// Apple's accessibility audit on every screen of the sample workspace: names for what can be pressed, elements
/// VoiceOver can reach, and a tree that hangs together. Contrast is checked from the palette by `design-check.sh`,
/// because the audit samples pixels and reads a chart's gridline as faint text.
final class AccessibilityUITests: XCTestCase {
    @MainActor
    func testEveryScreenPassesTheAccessibilityAudit() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-personalWorkspace", "NO", "-ApplePersistenceIgnoreState", "YES", "-menuBarEnabled", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.buttons["area-home"].firstMatch.waitForExistence(timeout: 12))
        var found: [String] = []
        for area in ["home", "activity", "spending", "plan", "cards", "accounts", "investments", "ask"] {
            window.buttons["area-" + area].firstMatch.click()
            let tabs = window.descendants(matching: .any)["area-screens"].firstMatch
            let names = tabs.waitForExistence(timeout: 2) ? tabs.buttons.allElementsBoundByIndex.map(\.label) : [""]
            for name in names {
                if !name.isEmpty { tabs.buttons[name].firstMatch.click() }
                // The screen's report is worked out off the main thread.
                _ = window.progressIndicators.firstMatch.waitForNonExistence(timeout: 8)
                try app.performAccessibilityAudit(for: [.sufficientElementDescription, .elementDetection, .parentChild, .action]) { issue in
                    let element = issue.element
                    // The window's own frame and toolbar belong to macOS.
                    guard let element, element.exists, window.frame.contains(element.frame) || element.frame.intersects(window.frame) else { return true }
                    found.append("\(area) \(name): \(issue.compactDescription) [\(element.elementType.rawValue)] \(element.identifier) \(element.label.prefix(40))")
                    return true
                }
            }
        }
        let report = found.joined(separator: "\n")
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(found.isEmpty, "\(found.count) issues\n" + report.prefix(6_000))
    }
}
