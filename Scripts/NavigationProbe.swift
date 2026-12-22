import AppKit
import FinanceCore
import FinanceIntelligence
import FinanceIntegrations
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

    /// A nonempty chart frame can still contain only axes. Count wide, filled
    /// columns in the rendered card. No screen capture, files or personal records.
    @MainActor private static func checkTrendBars(_ state: AppState) throws {
        let query = PulseQuery(state)
        let calendar = Calendar.current
        let anchor = calendar.dateInterval(of: .month, for: query.end)!.start
        let account = FinancialAccount(id: "synthetic", name: "Test", institution: "Test", kind: .checking,
                                       currency: query.currency, balance: 100, asOf: query.end)
        var ledger = LedgerSnapshot(accounts: [account], transactions: [])
        for offset in -11...0 {
            let date = calendar.date(byAdding: .month, value: offset, to: anchor)!
            for (category, amount) in [("Paycheck", 8000), ("Dining", offset.isMultiple(of: 2) ? -4000 : -12000)] {
                ledger.transactions.append(LedgerTransaction(id: "\(category)-\(-offset)", accountID: account.id,
                    date: date, merchant: "Test", amount: Decimal(amount), category: category))
            }
        }
        let analytics = LedgerAnalytics(snapshot: ledger, currency: query.currency, calendar: calendar)
        let report = try PulseReport(query: query, analytics: analytics, original: ledger)
        func verify(_ report: PulseReport, metric: Int, dark: Bool, sameDays: Bool, expected: Int) throws {
            let session = PulseSession()
            session.metric = metric
            session.sameDays = sameDays
            session.period = dark ? 10 : 11
            let width: CGFloat = dark ? 838 : 580
            let page = PulseContent(state: state, session: session, report: report, mainWidth: width)
            let renderer = ImageRenderer(content: page.combo.frame(width: width, height: 490)
                .environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = 1
            guard let image = renderer.cgImage else { throw CancellationError() }
            let bitmap = NSBitmapImageRep(cgImage: image)
            var count = 0, run = 0
            // Only count sustained vertical fill in the plot. Labels, the
            // comparison control, thin zero marks and the average line are excluded.
            for x in 0..<image.width {
                var filled = 0
                for y in stride(from: 160, to: image.height - 105, by: 3) {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if c.greenComponent - c.redComponent > 0.04 { filled += 1 }
                }
                run = filled >= 14 ? run + 1 : 0
                if run == 8 { count += 1 }
            }
            guard count == expected else {
                print("Expected \(expected) visible trend bars, found \(count) for metric \(metric), dark \(dark), same days \(sameDays)")
                throw CancellationError()
            }
        }
        for metric in 0...2 {
            for dark in [true, false] {
                for sameDays in [false, true] {
                    try verify(report, metric: metric, dark: dark, sameDays: sameDays, expected: 12)
                }
            }
        }
        // Exercise a chart with the rolling line, a missing month and a
        // spending-only month. Neither should turn into a positive income bar.
        ledger.transactions.removeAll { $0.id.hasSuffix("-6") || $0.id == "Paycheck-3" }
        ledger.statementIntervals = [.init(accountID: account.id,
            firstDay: calendar.date(byAdding: .month, value: -12, to: anchor)!, lastDay: query.end)]
        let sparse = try PulseReport(query: query,
            analytics: LedgerAnalytics(snapshot: ledger, currency: query.currency, calendar: calendar), original: ledger)
        let months = sparse.trends(sameDays: false)
        guard months[5].value(0) == nil, months[8].value(0) == 0,
              PulseReport.rolling(months, index: 4, metric: 0, calendarMonths: true) == 8000 else {
            print("Missing month, recorded zero or rolling average did not match the test ledger")
            throw CancellationError()
        }
        try verify(sparse, metric: 0, dark: true, sameDays: false, expected: 10)
        print("Pixel check passed for all 12 bars across income, spending and signed cash flow in both appearances and date modes")
        print("Sparse income chart preserved the gap and recorded zero with a rolling average")
    }

    @MainActor private static func checkPlanningScreens(state: AppState, now: Date, window: NSWindow) async throws {
        let calendar = Calendar.current
        var (ledger, overlay) = preparationFixture(ending: now)
        let date = calendar.date(byAdding:.month,value:-1,to:now)!
        ledger.statementIntervals = ledger.accounts.map {
            StatementInterval(accountID:$0.id,firstDay:calendar.date(byAdding:.year,value:-2,to:now)!,lastDay:now)
        }
        let account = FinancialAccount(id:"broker",name:"Test fund",institution:"Fixture",kind:.investment,currency:"USD",balance:1100,asOf:now)
        for owner in ledger.accounts where !ledger.balances.contains(where: {
            $0.accountID == owner.id && calendar.isDate($0.date, equalTo: date, toGranularity: .month)
        }) {
            ledger.balances.append(AccountBalance(accountID:owner.id,date:date,amount:owner.balance))
        }
        ledger.accounts.append(account)
        ledger.balances.append(AccountBalance(accountID:account.id,date:date,amount:1000))
        let ready = try await state.preparedLedger(ledger,overlay:overlay)
        state.present(ledger,overlay:overlay,preparation:ready)
        state.records.positions = [Position(id:"example",accountID:account.id,symbol:"TEST",currency:"USD",units:10,price:110,basis:1000,date:now)!]
        state.records.markets[account.id] = try MarketHistory.csv(Data("date,symbol,currency,close\n2024-01-10,TEST,USD,10\n2024-01-11,TEST,USD,12".utf8),currency:"USD")
        let query = PulseQuery(state), analytics = state.analytics
        let data = ledger
        let report = try await AppState.background { try PulseReport(query:query,analytics:analytics,original:data) }
        guard report.performance[account.id]?.first?.earnings == 100,
              report.signals.windows.map(\.id) == [30,90,365],
              report.signals.steps.count >= 2 else {
            print("Synthetic coverage", report.accounts.count, analytics.snapshot.balances.count,
                  report.performance.count, report.signals.steps.count, report.signals.windows.map(\.id), report.query.currency)
            print("Missing investment, rolling or net worth series")
            throw CancellationError()
        }
        try checkTrendBars(state)
        let page = PulseContent(state:state,session:PulseSession(),report:report,mainWidth:670)
        let selected = PulseSession()
        selected.metric = 0
        selected.period = 1
        let income = PulseContent(state: state, session: selected, report: report, mainWidth: 670)
        let matched = PulseSession()
        matched.metric = 0
        matched.sameDays = true
        let comparison = PulseContent(state: state, session: matched, report: report, mainWidth: 670)
        let panels: [AnyView] = [AnyView(income.combo), AnyView(income.gauge),
                                 AnyView(comparison.combo), AnyView(comparison.gauge),
                                 AnyView(page.horizons),AnyView(page.worthBridge),AnyView(page.safety),
                                 AnyView(WealthStudio(state:state,report:report) { EmptyView() }),
                                 AnyView(PerformancePanel(state:state,report:report,account:account,positions:state.records.positions))]
        for (i,panel) in panels.enumerated() {
            let host = NSHostingView(rootView: panel.frame(width:670))
            window.contentView = host
            try await Task.sleep(for:.milliseconds(120))
            let size = host.fittingSize
            guard size.width == 670, size.height.isFinite, size.height > 75 else {
                print("Planning panel layout failed at \(i)")
                throw CancellationError()
            }
        }
        print("Income charts and gauges rendered in both modes, along with the planning panels")
    }

    @MainActor private static func run() async throws {
        let screens = ScreenDirectory.results(for: "")
        guard screens.count == Destination.allCases.count, Set(screens) == Set(Destination.allCases),
              Set(Area.allCases.flatMap(\.destinations)) == Set(Destination.allCases),
              Area.allCases.flatMap(\.destinations).count == Destination.allCases.count,
              Set(ScreenDirectory.columns.flatMap { $0 }) == Set(Area.allCases),
              Set(Area.allCases.map(\.shortcut)).count == Area.allCases.count,
              ScreenDirectory.results(for: " overVIEW ") == [.overview],
              ScreenDirectory.results(for: "cash flow") == [.flow],
              ScreenDirectory.results(for: "no-such-page").isEmpty else {
            print("Sidebar destinations or search failed")
            throw CancellationError()
        }
        print("Areas and search for all \(screens.count) screens passed")
        let suite = "com.stashed.probe." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.setVolatileDomain(["personalWorkspace": false, "autoSync": false, "paymentReminders": false],
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = LedgerVault(location: .init(folder: folder), device: TestingKeyProtector(), legacy: .none)
        let state = AppState(defaults: defaults, vault: vault, models: ModelLibrary(directory: nil))
        if CommandLine.arguments.contains("--trends") {
            // The regular app checks need no workspace, window or UI automation.
            try checkTrendBars(state)
            return
        }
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
        if CommandLine.arguments.contains("--planning") {
            try await checkPlanningScreens(state: state, now: now, window: window)
            return
        }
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
            .today, .charts, .spend, .flow, .portfolio, .opportunities, .workbook, .today,
            .overview, .transactions, .recurring, .subscriptions, .history, .accounts, .budgets, .review, .categories,
            .savings, .cards, .workbook, .insights, .today, .overview, .transactions,
            .accounts, .history, .overview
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
        try await checkPlanningScreens(state: state, now: now, window: window)
        print("Main actor heartbeat p95 \(delays.sorted()[delays.count * 95 / 100]) ms")
        print("Median \(gaps.sorted()[gaps.count / 2]) ms, maximum \(gaps.max() ?? 0) ms")
    }
}
