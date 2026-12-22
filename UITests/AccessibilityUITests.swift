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
                    guard let element, element.exists, element.frame.intersects(window.frame) else { return true }
                    if self.belongsToSystem(issue.compactDescription, element, in: window) { return true }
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

    /// What the audit reports about parts macOS draws and the app can't change. Each was read through the
    /// accessibility API the way VoiceOver reads it before it was let through here.
    @MainActor private func belongsToSystem(_ issue: String, _ element: XCUIElement, in window: XCUIElement) -> Bool {
        switch element.elementType {
        // Split views, scroll views and table cells are containers; what is in them is read, and is audited itself.
        case .group, .splitGroup, .cell, .tableRow, .outlineRow: return issue.contains("no description")
        case .other where issue.contains("no description"): return holdsNamedContent(element.frame, in: window)
        // Native pop-ups and menus do have a press action. One beside its title is named by it, so only its value shows here.
        case .popUpButton, .menuButton: return issue.contains("Action is missing") && ![element.label, element.title, element.value as? String ?? ""].allSatisfy(\.isEmpty)
        // The knob inside a slider that has its own name.
        case .valueIndicator: return true
        // Swift Charts gives a mark a name and a value and no role. A mark is named by its month; a row never is.
        default: return issue.contains("Unknown role") && element.label.range(of: Self.month, options: .regularExpression) != nil
        }
    }

    /// Whether something with a name of its own lies inside this frame, which makes the frame a container.
    @MainActor private func holdsNamedContent(_ frame: CGRect, in window: XCUIElement) -> Bool {
        func search(_ node: XCUIElementSnapshot) -> Bool {
            if node.frame != frame, !node.frame.isEmpty, frame.contains(node.frame),
               ![node.label, node.title, node.value as? String ?? ""].allSatisfy(\.isEmpty) { return true }
            return node.children.contains(where: search)
        }
        return (try? window.snapshot()).map(search) ?? false
    }

    private static let month = "^((Income|Spending|Price change), )?(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)"
}
