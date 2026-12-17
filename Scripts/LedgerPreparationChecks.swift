import FinanceCore
import FinanceServices
import Foundation
@testable import Stashed

/// A large in-memory ledger with two years of posted activity, repeated amounts,
/// debt payments, savings, pending entries, hidden rows and presentation choices.
func preparationFixture(ending today: Date, stress: Bool = false) -> (LedgerSnapshot, LedgerOverlay) {
    let calendar = Calendar.current
    var balances: [AccountBalance] = []
    var running: [String: Decimal] = ["checking": 2400, "savings": 600, "card": -120]
    var rows: [LedgerTransaction] = []
    var overlay = LedgerOverlay(rules: [.init(pattern: "local transit", category: "Public Transit")])
    overlay.privateMerchants = [MerchantName.key("Fixture Cafe")]
    let days = stress ? 2880 : 720
    for day in 0..<days {
        let date = calendar.date(byAdding: .day, value: day - (days - 1), to: today)!
        func add(_ id: String, _ account: String, _ merchant: String, _ amount: Decimal,
                 _ category: String, pending: Bool = false) {
            let row = LedgerTransaction(id: "\(day)-\(id)", accountID: account, date: date, merchant: merchant,
                                        amount: amount, category: category, isPending: pending)
            rows.append(row)
            if !pending { running[account, default: 0] += amount }
        }
        add("market", "card", stress ? "Fixture Market \(day % 113)" : "Fixture Market", -Decimal(20 + day % 15), "Groceries")
        if day == 0 {
            var food = SplitLine(category: "Groceries", amount: -15)
            var supplies = SplitLine(category: "Household", amount: -5)
            food.identity = "food"
            supplies.identity = "supplies"
            overlay.splits[TransactionKey(rows.last!)] = [food, supplies]
        }
        add("coffee", "checking", "Fixture Cafe", -4, "Coffee", pending: day == days - 1)
        if day.isMultiple(of: 90) { overlay.edits[TransactionKey(rows.last!)] = .init(note: "Hidden fixture", isHidden: true) }
        add("transit", "checking", "Local Transit", -3, "Other")
        add("shop", "card", stress ? "Fixture Books \(day % 371)" : "Fixture Books", -Decimal(3 + day % 6), "Unclassified purchases")
        if day.isMultiple(of: 9), let row = rows.last {
            overlay.localCategories[TransactionKey(row)] = .init(row: row, category: "Books", engine: "fixture")
        }
        if day.isMultiple(of: 14) { add("pay", "checking", "Fixture Payroll", 960, "Income") }
        if day % 30 == 29 {
            add("out", "checking", "Transfer to savings", -240, "Transfer")
            add("in", "savings", "Transfer from checking", 240, "Transfer")
            add("debit", "checking", "Credit Card Payment", -970, "Credit Card Payment")
            add("payment", "card", "Payment Thank You", 970, "Credit Card Payment")
            for id in running.keys.sorted() {
                balances.append(.init(accountID: id, date: date, amount: running[id]!))
            }
        }
    }
    func account(_ id: String, _ kind: AccountKind) -> FinancialAccount {
        FinancialAccount(id: id, name: id, institution: "Fixture", kind: kind, currency: "USD",
                         balance: running[id]!, asOf: today)
    }
    let accounts = [account("checking", .checking), account("savings", .savings), account("card", .credit)]
    return (LedgerSnapshot(accounts: accounts, transactions: Array(rows.reversed()), balances: balances), overlay)
}

#if !NAVIGATION_PROBE
@MainActor private final class PreparationHeartbeat {
    var ticks = 0
}

/// The foreground calculation is the equivalence baseline. Check that another
/// MainActor job actually runs before the background result is ready, without
/// setting a wall-clock limit or comparing speeds across different machines.
@MainActor func checkLedgerPreparation(defaults: UserDefaults, vault: LedgerVault) async throws {
    func makeState() -> AppState {
        let state = AppState(defaults: defaults, vault: vault, models: ModelLibrary(directory: nil))
        state.selectionDate = state.reference
        return state
    }
    let baseline = makeState(), state = makeState()
    let (ledger, overlay) = preparationFixture(ending: state.reference)
    baseline.present(LedgerSnapshot(), overlay: overlay)
    let start = ContinuousClock.now
    baseline.apply(ledger)
    let synchronous = start.duration(to: .now)

    let revision = state.ledgerRevision
    let heartbeat = PreparationHeartbeat()
    let pulse = Task { @MainActor in
        while !Task.isCancelled {
            heartbeat.ticks += 1
            try? await Task.sleep(for: .milliseconds(8))
        }
    }
    defer { pulse.cancel() }
    let backgroundStart = ContinuousClock.now
    let ready = try await state.preparedLedger(ledger, overlay: overlay)
    let preparation = backgroundStart.duration(to: .now)
    pulse.cancel()
    try check(heartbeat.ticks > 0, "Ledger preparation blocked the MainActor")
    try check(state.ledgerRevision == revision && state.snapshot == LedgerSnapshot() && state.journal == nil,
              "Preparing a ledger published unfinished results")
    let publishStart = ContinuousClock.now
    state.present(ledger, overlay: overlay, preparation: ready)
    let publication = publishStart.duration(to: .now)

    try check(state.ledgerRevision == revision + 1 && state.rawSnapshot == ledger && state.overlay == overlay,
              "Prepared ledger did not publish its source and choices exactly once")
    try check(state.months == baseline.months && Set(baseline.months) == ready.months["USD"] &&
              state.staleCategories == baseline.staleCategories && !state.staleCategories.isEmpty,
              "Prepared month or category indexes differed from the foreground calculation")
    try check(state.snapshot == baseline.snapshot && state.hiddenTransactions == baseline.hiddenTransactions &&
              !state.hiddenTransactions.isEmpty && state.suggestedTransfers == baseline.suggestedTransfers,
              "Prepared presentation differed from the foreground calculation")
    try check(state.health == baseline.health && state.health.accounts.count == ledger.accounts.count,
              "Prepared health checks differed from the foreground calculation")
    guard let journal = state.journal, let expected = baseline.journal else { throw Failure("Missing prepared journal") }
    try check(journal.events == expected.events && journal.sourceIndex == expected.sourceIndex &&
              journal.invalidSources == expected.invalidSources && journal.evidence == expected.evidence,
              "Prepared journal differed from the foreground calculation")

    // The faster transaction view must keep exactly the cash-flow report's scope
    // and treatment of pending, private, hidden and non-operating entries.
    let visible = state.snapshot, cutoff = state.throughToday, selected = state.selectionDate, end = state.periodEnd
    let flow = state.analytics.cashFlow(through: cutoff)
    let query = TransactionQuery(revision: state.ledgerRevision, currency: state.currency, month: selected,
                                 periodEnd: end, through: cutoff, allTime: true, selection: nil, scope: .all,
                                 order: .newest, query: "", accountID: nil, category: nil, merchant: nil,
                                 day: nil, budget: nil, cashFilter: nil)
    let list = try await AppState.background { try query.evaluate(visible, placements: overlay.categoryGroups) }
    try check(list.rows.count == visible.transactions.count && list.totals?.income == flow.netIncome &&
              list.totals?.expenses == flow.netSpending && list.totals?.saved == flow.netSavings,
              "Transaction totals diverged from the cash flow report")
    try check(list.rows.allSatisfy { state.presentedRow(id: $0.id) == $0.transaction } &&
              state.presentedRow(id: "unavailable") == nil, "Inspector index returned the wrong transaction")
    let privacy = HistoricalMerchantPrivacy(state)
    try check(privacy.display("Fixture Cafe") == LedgerOverlay.privateLabel,
              "Cached workbook redactions omitted a private merchant")
    let privateSearch = TransactionQuery(revision: state.ledgerRevision, currency: state.currency, month: selected,
                                         periodEnd: end, through: cutoff, allTime: true, selection: nil, scope: .all,
                                         order: .newest, query: "Fixture Cafe", accountID: nil, category: nil,
                                         merchant: nil, day: nil, budget: nil, cashFilter: nil)
    let matches = try await AppState.background { try privateSearch.evaluate(visible, placements: overlay.categoryGroups) }
    try check(matches.rows.isEmpty && matches.totals == nil, "Search revealed a masked merchant")
    try check(state.categoryCounts.values.reduce(0, +) == visible.transactions.count &&
              state.visibleCategoryNames == overlay.visibleCategoryNames(in: ledger),
              "Category index diverged from the presented counts or raw picker options")

    // A preparation started on one workspace must never publish into a later session.
    state.isSample = false
    state.isReady = true
    // Reopening a tab with the same immutable request reuses its result.
    // A new key or publication invalidates it, even if the input array is shared.
    try await state.screenReport(for: "worker") {
        dispatchPrecondition(condition: .notOnQueue(.main))
        await Task.yield()
        dispatchPrecondition(condition: .notOnQueue(.main))
    }
    let firstReport = try await state.screenReport(for: "first") { 17 }
    let secondReport = try await state.screenReport(for: "first") { 18 }
    let changedReport = try await state.screenReport(for: "other") { 19 }
    state.present(ledger, overlay: overlay, preparation: ready)
    let nextRevision = try await state.screenReport(for: "other") { 20 }
    try check([firstReport, secondReport, changedReport, nextRevision] == [17, 17, 19, 20],
              "Screen report reused stale data or rebuilt an unchanged tab")
    state.statementNotice = true
    state.notice = "Category update"
    try check(!state.statementNotice, "An unrelated notice offered statement actions")
    let interrupt = Task { @MainActor in state.lock() }
    do {
        _ = try await state.preparedLedger(ledger, overlay: overlay)
        throw Failure("Preparation survived a lock")
    } catch is CancellationError {}
    await interrupt.value
    try check(state.snapshot.accounts.isEmpty && state.categoryIndex == nil && state.isLocked,
              "Lock retained prepared category information")

    func ms(_ duration: Duration) -> String {
        let time = duration.components
        return String(format: "%.2f", Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15)
    }
    print("Synthetic ledger (\(ledger.transactions.count) rows) foreground \(ms(synchronous)) ms, " +
          "background preparation \(ms(preparation)) ms, publication \(ms(publication)) ms, MainActor ticks \(heartbeat.ticks).")
}
#endif
