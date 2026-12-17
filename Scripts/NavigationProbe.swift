import AppKit
import FinanceCore
import FinanceIntelligence
import FinanceServices
import SwiftUI
@testable import Stashed

/// A disposable, noninteractive window for measuring UI stalls in a logged-in Mac session.
/// Only synthetic inputs and timing information are used. No keychain, bank helper or app data.
@main private enum NavigationProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("Navigation probe failed."); exit(1) }
        }
        app.run()
    }

    @MainActor private static func run() async throws {
        let suite = "com.stashed.probe." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.setVolatileDomain(["personalWorkspace": false, "autoSync": false, "paymentReminders": false],
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = LedgerVault(location: .init(folder: folder), device: TestingKeyProtector(), legacy: .none)
        let state = AppState(defaults: defaults, vault: vault, models: ModelLibrary(directory: nil))
        state.openSample()
        state.isSample = false
        let now = state.reference
        state.selectionDate = now
        var (snapshot, overlay) = preparationFixture(ending: now, stress: true)
        snapshot.balances = []
        let id = UUID()
        state.plaid = PlaidDirectory(id: UUID(), server: nil, banks: [
            .init(id: id, handle: "test", connected: true, lastSync: now, historyComplete: true, categoryVersion: PlaidDirectory.categoryVersion)
        ])
        state.plaidAccountIDs = [id: Set(snapshot.accounts.map(\.id))]
        state.plaidFirstPosting = [id: Dictionary(uniqueKeysWithValues: snapshot.accounts.compactMap { account in
            snapshot.transactions.filter { $0.accountID == account.id }.map(\.date).min().map { (account.id, $0) }
        })]
        let ready = try await state.preparedLedger(snapshot, overlay: overlay)
        state.present(snapshot, overlay: overlay, preparation: ready)
        state.transactionsAllTime = true
        print("Synthetic rows \(snapshot.transactions.count)")
        let window = NSWindow(contentViewController: NSHostingController(rootView: WorkspaceView(state: state)))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1380, height: 890))
        window.ignoresMouseEvents = true
        window.alphaValue = 0.01
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        // Time actual SwiftUI construction and layout with a fresh workbook identity.
        // These are layout costs, not network latency or physical display timings.
        let book = AssistantBook(snapshot: state.snapshot, currency: state.currency, accounts: state.snapshot.accounts.map {
            .init(id: $0.id, name: $0.name, kind: "checking")
        }, categories: [], recurring: [], today: now)
        func month(_ offset: Int) -> String {
            let date = Calendar.current.date(byAdding: .month, value: offset, to: now)!
            return String(format: "%04d-%02d", Calendar.current.component(.year, from: date), Calendar.current.component(.month, from: date))
        }
        let reply = await book.compare(.init(), first: (month(-2), month(-2)), second: (month(-1), month(-1)), by: .category)
        guard let table = reply.table, table.presentation(currency: state.currency) != nil else { throw CancellationError() }
        let entry = Workbook.Entry(question: "Compare spending", asked: now, answer: .claude(.init(
            text: "Recorded comparison", tables: [table], steps: [], removedFigure: false, currency: state.currency,
            engine: .local(name: "Stashed"), snapshot: state.answerSnapshot)))
        state.workbook = .init(pages: [.init(title: "Comparison", entries: [entry])])
        var costs = [Int]()
        for _ in 0..<20 {
            let start = ContinuousClock.now
            let view = NSHostingView(rootView: WorkbookView(state: state))
            view.frame = NSRect(x: 0, y: 0, width: 1100, height: 820)
            view.layoutSubtreeIfNeeded()
            costs.append(Int((ContinuousClock.now - start) / .milliseconds(1)))
            await Task.yield()
        }
        print("Saved Ask initial layout p95 \(costs.sorted()[18]) ms")
        if let bank = state.plaid?.banks.first {
            let view = NSHostingView(rootView: BankActivityView(state: state, bank: bank).frame(width: 540))
            let size = view.fittingSize
            guard size.width == 540, size.height > 60 else { throw CancellationError() }
            print("Bank activity layout passed")
        }
        let destinations: [Destination] = [
            .pulse, .charts, .spend, .flow, .portfolio, .goalJourney, .opportunities, .workbook, .pulse,
            .today, .overview, .transactions, .recurring, .history, .accounts, .budgets, .review, .categories,
            .netWorth, .savings, .cards, .shopping, .workbook, .insights, .today, .overview, .transactions,
            .netWorth, .history, .overview
        ]
        guard Set(destinations) == Set(Destination.allCases) else {
            print("Missing a navigation destination")
            throw CancellationError()
        }
        var gaps = [Int](), delays = [Int]()
        for (index, destination) in destinations.enumerated() {
            let start = ContinuousClock.now
            if index.isMultiple(of: 4) { state.schedulePayEvidence() }
            state.destination = destination
            var previous = start, longest = Duration.zero
            let budget: Duration = index == 0 ? .seconds(3) : .milliseconds(1150)
            repeat {
                try await Task.sleep(for: .milliseconds(12))
                let now = ContinuousClock.now
                delays.append(Int((now - previous) / .milliseconds(1)))
                longest = max(longest, now - previous)
                previous = now
            } while previous - start < budget
            let ms = Int(longest / .milliseconds(1))
            gaps.append(ms)
            print("\(destination.rawValue) longest gap \(ms) ms")
        }
        // Test actual layout in a second pass without contaminating the heartbeat measurements.
        // Hold a fixed outer size and fail when a new page forces the window offscreen.
        let compact = NSSize(width: 830, height: 580)
        window.setContentSize(compact)
        window.appearance = NSAppearance(named: .darkAqua)
        for route in Destination.allCases {
            state.destination = route
            try await Task.sleep(for: .milliseconds(450))
            guard let view = window.contentView else { throw CancellationError() }
            view.layoutSubtreeIfNeeded()
            guard abs(view.bounds.width - compact.width) <= 2,
                  abs(view.bounds.height - compact.height) <= 2 else {
                print("Window overflow in " + route.navigationTitle)
                throw CancellationError()
            }
        }
        print("Compact layouts passed for \(Destination.allCases.count) destinations")
        print("Main actor heartbeat p95 \(delays.sorted()[delays.count * 95 / 100]) ms")
        print("Median \(gaps.sorted()[gaps.count / 2]) ms, maximum \(gaps.max() ?? 0) ms")
    }
}
