import AppKit
import ApplicationServices
import FinanceIntelligence
import FinanceServices
import SwiftUI
@testable import Stashed

/// Exercise the real approval route and local calculations without a provider or token.
private struct OfflineAssistant: AssistantEngine {
    let engine = Engine.openAI
    let stalls: Bool
    func conversation(instructions: String, toolbox: AssistantToolbox) -> any AssistantConversation {
        Conversation(toolbox: toolbox, stalls: stalls)
    }
    private struct Conversation: AssistantConversation {
        let toolbox: AssistantToolbox
        let stalls: Bool
        func send(_ prompt: String) -> AsyncThrowingStream<String, any Error> {
            AsyncThrowingStream { stream in
                let worker = Task {
                    do {
                        if stalls { try await Task.sleep(for: .seconds(30)) }
                        // Use a month in the fictional ledger, independent of the Mac clock.
                        _ = try await toolbox.totals(AssistantFilter(from: "2026-11", to: "2026-11"), by: .none)
                        stream.yield("Recorded spending was [F1].")
                        stream.finish()
                    } catch { stream.finish(throwing: error) }
                }
                stream.onTermination = { _ in worker.cancel() }
            }
        }
    }
}

private enum Failure: String, Error {
    case fixture, window, splitOverflow, resized, trigger, approval, cancel, unexpectedSend, stop, completed, editor, press, calculation, rendering
}

@main private enum AskLayoutProbe {
    private static let sizes = [NSSize(width: 1240, height: 868), NSSize(width: 830, height: 580),
                                NSSize(width: 1500, height: 900), NSSize(width: 830, height: 580)]
    private static let appearances: [NSAppearance.Name] = [.darkAqua, .aqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]

    @MainActor static func main() {
        let existing = CommandLine.arguments.last == "existing"
        let route = existing ? "Ask Again" : "starter"
        if !CommandLine.arguments.contains("--fixture") {
            do {
                try inspect(existing: existing)
                print("Ask layout passed (\(route))")
                exit(0)
            } catch {
                print("Ask layout failed (\(route)): \((error as? Failure)?.rawValue ?? "fixture")")
                exit(1)
            }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(existing: existing); exit(0) }
            catch { print("Ask fixture failed: \((error as? Failure)?.rawValue ?? "fixture")"); exit(1) }
        }
        app.run()
    }

    /// Never accept an external process ID. Launch a copy of this temporary
    /// executable and let it resize its own window after each cancellation.
    @MainActor private static func inspect(existing: Bool) throws {
        guard let url = Bundle.main.executableURL?.resolvingSymlinksInPath() else { throw Failure.fixture }
        let child = Process(), input = Pipe()
        child.executableURL = url
        child.arguments = ["--fixture", existing ? "existing" : "blank"]
        child.standardInput = input
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while NSRunningApplication(processIdentifier: child.processIdentifier)?.executableURL?.resolvingSymlinksInPath() != url {
            guard child.isRunning, ContinuousClock.now < deadline else { throw Failure.fixture }
            Thread.sleep(forTimeInterval: 0.1)
        }
        for size in sizes {
            print("Checking \(Int(size.width)) x \(Int(size.height))")
            try Layout.check(child: child, trigger: existing ? "Ask Again" : "Why did my spending change", size: size)
            try input.fileHandleForWriting.write(contentsOf: Data([10]))
        }
        print(existing ? "Checking Stop on a stalled retry" : "Checking a completed offline answer")
        try Layout.check(child: child, trigger: existing ? "Ask Again" : "Why did my spending change",
                         size: sizes.last!, send: true)
        try input.fileHandleForWriting.write(contentsOf: Data([10]))
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { throw Failure.fixture }
    }

    @MainActor private static func run(existing: Bool) async throws {
        let suite = "com.stashed.ask-layout." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = LedgerVault(location: .init(folder: folder), device: TestingKeyProtector(), legacy: .none)
        defaults.setVolatileDomain(["autoSync": false, "paymentReminders": false], forName: UserDefaults.argumentDomain)
        let state = AppState(defaults: defaults, vault: vault, models: ModelLibrary(directory: nil), ownerCheck: { _ in true })
        state.openSample()
        let example = state.snapshot
        try await state.activatePersonal()
        defer { state.lock() }
        state.pendingRecoveryKey = nil
        state.present(example)
        state.testAssistant = OfflineAssistant(stalls: existing)
        let previous = Workbook.Entry(question: "How much did I spend this month?", asked: state.reference,
            answer: .claude(.init(text: "", tables: [], steps: [], removedFigure: false,
                                 problem: "Please try again.", currency: "USD", engine: .openAI)))
        let book = AssistantBook(snapshot: state.snapshot, currency: state.currency,
            accounts: state.snapshot.accounts.map { .init(id: $0.id, name: $0.name, kind: "checking") },
            categories: [], recurring: [], today: state.throughToday)
        let result = await book.compare(.init(), first: ("2026-09", "2026-09"), second: ("2026-10", "2026-10"), by: .category)
        guard let table = result.table, table.presentation(currency: state.currency) != nil else { throw Failure.fixture }
        let saved = Workbook.Entry(question: "Compare spending from September to October 2026", asked: state.reference,
            answer: .claude(.init(text: String(repeating: "Long verified explanation. ", count: 120), tables: [table],
                                  steps: [], removedFigure: false, currency: state.currency, engine: .openAI, snapshot: state.answerSnapshot)))
        let page = Workbook.Page(title: "Second page", entries: existing ? [saved, previous] : [])
        state.workbook = .init(pages: [.init(title: "First page"), page])
        state.destination = .workbook

        let host = NSHostingController(rootView: WorkspaceView(state: state))
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.alphaValue = 0.02
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for (size, appearance) in zip(sizes, appearances) {
            window.appearance = NSAppearance(named: appearance)
            window.setContentSize(size)
            let expected = window.frameRect(forContentRect: CGRect(origin: .zero, size: size)).size
            let finished = await Task.detached { readLine() != nil }.value
            guard finished else { throw Failure.fixture }
            guard window.frame.size == expected else { throw Failure.resized }
            guard state.workbook.page(page.id) == page, state.cloudLog.entries.isEmpty,
                  state.assistantChats[page.id]?.turns.isEmpty == true else { throw Failure.unexpectedSend }
        }
        guard await Task.detached(operation: { readLine() != nil }).value,
              let chat = state.assistantChats[page.id], !chat.isWriting, chat.turns.count == 1,
              let entries = state.workbook.page(page.id)?.entries, entries.count == (existing ? 2 : 1),
              let entry = entries.last, case .claude(let answer) = entry.answer else { throw Failure.completed }
        if existing {
            guard entry.id == previous.id, answer.problem?.hasPrefix("Stopped") == true,
                  state.cloudLog.entries.count == 1 else { throw Failure.stop }
        } else {
            guard answer.tables.count == 1, state.cloudLog.entries.count == 2 else { throw Failure.calculation }
            guard answer.problem == nil, answer.text.hasPrefix("Recorded spending was "), !answer.removedFigure,
                  !answer.text.contains("[F1]") else { throw Failure.rendering }
        }
    }
}

/// Only inspect the child fixture. Never move the mouse, type, or capture screen content.
private struct Layout {
    private var split: AXUIElement?
    private var trigger: AXUIElement?
    private var editor: AXUIElement?
    private var buttons = [String: AXUIElement]()
    private static let actions = ["ask-approval-cancel", "ask-send", "ask-approval-local"]

    static func check(child: Process, trigger: String, size: CGSize, send: Bool = false) throws {
        let app = AXUIElementCreateApplication(child.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 2)
        var original: CGSize?
        var draftChecked = send // The cancellation pass already filled the editor.
        var phases: [Failure] = [.trigger, .approval]
        if send && trigger == "Ask Again" { phases.append(.stop) }
        phases.append(send ? .completed : .cancel)
        for phase in phases {
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            var failure = Failure.window
            var stable = 0
            while true {
                guard child.isRunning, ContinuousClock.now < deadline else {
                    print("Timed out waiting for", phase.rawValue)
                    throw failure
                }
                Thread.sleep(forTimeInterval: 0.10)
                guard let window = (attribute(app, "AXWindows") as? [AXUIElement])?.first,
                      let frame = rect(window) else { continue }
                var layout = Layout()
                layout.visit(window, title: trigger)
                let bounds = frame.insetBy(dx: -1, dy: -1)
                let ready: Bool
                if phase == .approval {
                    ready = actions.allSatisfy { id in
                        guard let button = layout.buttons[id], let box = rect(button) else { return false }
                        return bounds.contains(box) && enabled(button)
                    }
                } else {
                    let closed = actions.allSatisfy { layout.buttons[$0] == nil }
                    switch phase {
                    case .stop: ready = closed && layout.buttons["ask-stop"].map(enabled) == true
                    case .completed: ready = closed && layout.buttons["ask-stop"] == nil && layout.buttons["ask-history"].map(enabled) == true
                    default: ready = closed && layout.trigger.map(enabled) == true
                    }
                }
                if abs(frame.width - size.width) > 2 || !(size.height...size.height + 64).contains(frame.height)
                    || (original != nil && frame.size != original) {
                    failure = .resized
                } else if let split = layout.split, let box = rect(split), bounds.contains(box) {
                    failure = phase
                    if ready {
                        stable += 1
                        if stable < 3 { continue }
                        original = frame.size
                        if phase == .trigger, !draftChecked, trigger == "Ask Again" {
                            guard let editor = layout.editor else { throw Failure.editor }
                            var owner: pid_t = 0
                            let draft = "Synthetic draft\nSecond line\nThird line\nFourth line\nFifth line"
                            guard AXUIElementGetPid(editor, &owner) == .success, owner == child.processIdentifier,
                                  AXUIElementSetAttributeValue(editor, "AXValue" as CFString, draft as CFString) == .success
                            else { throw Failure.editor }
                            draftChecked = true
                            stable = 0
                            continue
                        }
                        if phase == .trigger { try press(layout.trigger, child: child, failure: .press) }
                        if phase == .approval {
                            try press(layout.buttons[send ? "ask-send" : "ask-approval-cancel"], child: child, failure: .approval)
                        }
                        if phase == .stop { try press(layout.buttons["ask-stop"], child: child, failure: .stop) }
                        break
                    }
                } else { failure = .splitOverflow }
                stable = 0
            }
        }
    }

    private mutating func visit(_ node: AXUIElement, title: String, depth: Int = 0) {
        guard depth < 32, let role = Self.attribute(node, "AXRole") as? String else { return }
        switch role {
        case "AXSplitGroup": split = node
        case "AXButton":
            if let id = Self.attribute(node, "AXIdentifier") as? String, Self.actions.contains(id) || id == "ask-stop" || id == "ask-history" { buttons[id] = node }
            if ["AXTitle", "AXDescription"].contains(where: {
                (Self.attribute(node, $0) as? String)?.hasPrefix(title) == true
            }) { trigger = node }
            return
        case "AXTextField", "AXTextArea":
            if Self.attribute(node, "AXIdentifier") as? String == "ask-field" { editor = node }
            return
        case "AXSecureTextField", "AXStaticText", "AXMenuBar", "AXTable", "AXToolbar": return
        default: break
        }
        for child in Self.attribute(node, "AXChildren") as? [AXUIElement] ?? [] {
            visit(child, title: title, depth: depth + 1)
        }
    }

    private static func attribute(_ node: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func rect(_ node: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(node, "AXPosition"), let s = attribute(node, "AXSize"),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func enabled(_ node: AXUIElement) -> Bool { attribute(node, "AXEnabled") as? Bool == true }

    private static func press(_ node: AXUIElement?, child: Process, failure: Failure) throws {
        var pid: pid_t = 0
        guard let node, child.isRunning, AXUIElementGetPid(node, &pid) == .success, pid == child.processIdentifier,
              AXUIElementPerformAction(node, "AXPress" as CFString) == .success else { throw failure }
    }
}
