import AppKit
import SwiftUI
import FinanceCore
import FinanceServices
#if DEBUG
import LocalAuthentication
#endif

@main
struct StashedApp: App {
    @State private var state: AppState
    private let workspaceTitle: String
    @AppStorage("menuBarEnabled") private var menuBarEnabled = true
    @Environment(\.openWindow) private var openWindow

    init() {
        #if DEBUG
        if ModelBenchmark.requested != nil { Task { @MainActor in await ModelBenchmark.run() } }
        if ProcessInfo.processInfo.environment["STASHED_EPHEMERAL_UI_TEST"] == "1" {
            let identifier = UUID().uuidString
            let suite = "com.stashed.uitests." + identifier
            let defaults = UserDefaults(suiteName: suite)!
            defaults.setVolatileDomain(["personalWorkspace": true, "autoSync": false, "paymentReminders": false], forName: UserDefaults.argumentDomain)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("StashedUITest-" + identifier, isDirectory: true)
            // A software device key that ignores authentication. It can open only this disposable ledger.
            let vault = LedgerVault(location: .init(folder: directory), device: TestingKeyProtector(), legacy: .none)
            if ProcessInfo.processInfo.environment["STASHED_TEST_RECOVERY"] != "1" {
                // Provision the ledger so interface tests skip the one-time recovery key sheet.
                _ = try? vault.open(authentication: OwnerAuthentication(LAContext()))
                try? vault.confirmRecoveryKey()
            }
            // This alternate authenticator can only open the random, disposable UI-test ledger.
            let privacyTest = ProcessInfo.processInfo.environment["STASHED_TEST_LOCK"] == "1"
            var firstAttempt = true
            _state = State(initialValue: AppState(defaults: defaults, vault: vault, models: ModelLibrary(directory: nil),
                idleInterval: privacyTest ? 6 : 300, ownerCheck: { _ in
                    defer { firstAttempt = false }
                    return !privacyTest || !firstAttempt
                }))
            workspaceTitle = "Stashed UI Test Workspace"
            _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                try? FileManager.default.removeItem(at: directory)
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
            return
        }
        #endif
        _state = State(initialValue: AppState())
        workspaceTitle = "Stashed"
    }

    var body: some Scene {
        Window(workspaceTitle, id: "workspace") {
            WorkspaceView(state: state)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-verifyPersonalLedger"),
                       ProcessInfo.processInfo.environment["STASHED_EPHEMERAL_UI_TEST"] == nil {
                        await PersonalLedgerVerification.run()
                        return
                    }
                    #endif
                    await state.start()
                    await state.synchronize(automatic: true)
                }
                .onOpenURL { url in
                    if let screen = QuickDestination(url: url) { QuickNavigation.shared.pending = screen }
                    else { state.openPurchase(url) }
                }
                .onChange(of: QuickNavigation.shared.pending, initial: true) { QuickNavigation.shared.deliver(to: state) }
                .onChange(of: state.isReady && !state.workspaceHidden && !state.isLocked) { QuickNavigation.shared.deliver(to: state) }
                .onDisappear { state.lock() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await state.synchronize(automatic: true) }
                }
        }
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1512, height: 982)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Financial Data…") { openWindow(id: "workspace"); state.add() }.keyboardShortcut("n")
                    .disabled(state.workspaceHidden || state.showingAddData || state.isBusy || !state.isReady)
                Button("Import Statement…") { openWindow(id: "workspace"); state.add(.file) }.keyboardShortcut("i")
                    .disabled(state.workspaceHidden || state.showingAddData || state.isBusy || !state.isReady)
                Button("Synchronize Accounts") { Task { await state.synchronize() } }
                    .keyboardShortcut("r").disabled(state.workspaceHidden || !state.canSync || state.isBusy)
                Button("Export Transactions…") {
                    openWindow(id: "workspace")
                    state.destination = .transactions
                    state.exportRequested = true
                }.keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(state.workspaceHidden || !state.isReady || state.isLocked || state.snapshot.transactions.isEmpty)
            }
            CommandMenu("Workspace") {
                Button("Ask Stashed…") { openWindow(id: "workspace"); state.ask() }
                    .keyboardShortcut("k", modifiers: .command)
                    .disabled(state.workspaceHidden || !state.isReady || state.isLocked || state.snapshot.accounts.isEmpty)
                Divider()
                Button("Lock Personal Workspace") { state.lock() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(state.isSample || state.isLocked)
                Divider()
                Button("Back Up Workspace…") { BackupPanel.export(state) }
                    .disabled(state.workspaceHidden || !state.personalReady || state.isBusy)
                Button("Restore from Backup…") { openWindow(id: "workspace"); state.showingRestore = true }
                    .disabled(state.workspaceHidden || state.isBusy)
            }
            CommandMenu("Navigate") {
                ForEach(Destination.primary) { destination in
                    Button(destination.navigationTitle) {
                        openWindow(id: "workspace")
                        if destination == .overview { state.overviewMonthly = false }
                        state.destination = destination
                    }
                }
                Divider()
                ForEach(Array(Area.allCases.enumerated()), id: \.element) { index, area in
                    Button(area.rawValue) { openWindow(id: "workspace"); state.destination = area.destinations[0] }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                }
                Divider()
                ForEach(Area.allCases.filter { $0.destinations.count > 1 }) { area in
                    Menu(area.rawValue) {
                        ForEach(area.destinations) { item in
                            Button(item.navigationTitle) { openWindow(id: "workspace"); state.destination = item }
                        }
                    }
                }
            }
        }
        Settings { SettingsView(state: state) }
        MenuBarExtra("Stashed", systemImage: "square.3.layers.3d", isInserted: $menuBarEnabled) {
            Text(state.isSample ? "Stashed sample workspace" : "Stashed personal workspace")
            if state.mayShowMenuBalance {
                Text("Net worth  \(state.currentWorth.map { money($0, state.currency) } ?? "—")")
            } else if state.isLocked { Text("Workspace locked") }
            Divider()
            Button("Open Stashed") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "workspace")
            }
            if state.isReady && !state.isSample {
                Button("Lock workspace") { state.lock() }
            }
            Button("Synchronize Accounts") { Task { await state.synchronize() } }
                .disabled(state.workspaceHidden || !state.canSync || state.isBusy)
            SettingsLink { Text("Settings…") }
            Divider()
            Button("Quit Stashed") { NSApp.terminate(nil) }
        }
    }
}
