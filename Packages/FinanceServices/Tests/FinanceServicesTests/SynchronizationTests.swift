import FinanceCore
import FinanceServices
import FinanceStorage
import Foundation
import Testing

private actor SuspendedProvider: FinancialDataProvider {
    let id = "fixture"
    private var release: CheckedContinuation<Void, Never>?
    private var signal: CheckedContinuation<Void, Never>?
    private var hasStarted = false

    func waitForFetch() async {
        if !hasStarted { await withCheckedContinuation { signal = $0 } }
    }

    func finish() {
        release?.resume()
        release = nil
    }

    func fetchSnapshot(from: Date, to: Date) async throws -> LedgerSnapshot {
        // Only suspend the first request so that a regression fails instead of hanging the test.
        if hasStarted { return LedgerSnapshot() }
        hasStarted = true
        await withCheckedContinuation {
            release = $0
            signal?.resume()
            signal = nil
        }
        return LedgerSnapshot()
    }

    func fetchAccounts() async throws -> [FinancialAccount] { [] }
    func fetchTransactions(accountID: String, from: Date, to: Date) async throws -> [LedgerTransaction] { [] }
    func fetchBalances() async throws -> [AccountBalance] { [] }
}

@Test func suspendedSyncCannotBeOvertakenByAnotherFetch() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try LedgerStore(url: folder.appendingPathComponent("test.sqlite"), key: Data(repeating: 77, count: 32))
    let sync = LedgerSynchronizer()
    let provider = SuspendedProvider()
    let now = Date()
    async let first = sync.sync(provider: provider, store: store, from: now, to: now)
    await provider.waitForFetch()
    do {
        _ = try await sync.sync(provider: provider, store: store, from: now, to: now)
        Issue.record("A second sync started while the first was suspended")
    } catch SynchronizationError.inProgress { }
    await provider.finish()
    #expect(try await first == LedgerSnapshot())
}

@Test func syncPlansCoverTheGapSinceTheLastSync() {
    let now = Date(timeIntervalSinceReferenceDate: 815_000_000)
    let day: TimeInterval = 86400

    let first = SyncPlan(lastSync: nil, now: now)
    #expect(first.ranges == [DateInterval(start: now.addingTimeInterval(-89 * day), end: now)])
    #expect(first.isComplete)

    // A recent sync overlaps the previous one by five days to catch late postings.
    let recent = SyncPlan(lastSync: now.addingTimeInterval(-day), now: now)
    #expect(recent.ranges == [DateInterval(start: now.addingTimeInterval(-6 * day), end: now)])

    // A last sync recorded in the future, after a clock change, is treated as now.
    let future = SyncPlan(lastSync: now.addingTimeInterval(30 * day), now: now)
    #expect(future.ranges == [DateInterval(start: now.addingTimeInterval(-5 * day), end: now)])

    // A long absence is backfilled oldest first, two windows per sync.
    let absent = SyncPlan(lastSync: now.addingTimeInterval(-300 * day), now: now)
    let start = now.addingTimeInterval(-305 * day)
    #expect(absent.ranges == [DateInterval(start: start, end: start.addingTimeInterval(89 * day)),
                              DateInterval(start: start.addingTimeInterval(89 * day), end: start.addingTimeInterval(178 * day))])
    #expect(!absent.isComplete)
    #expect(SyncPlan(lastSync: absent.ranges[1].end, now: now).isComplete)
}

private struct FixedProvider: FinancialDataProvider {
    let id = "fixed"
    let ledger: LedgerSnapshot
    func fetchSnapshot(from: Date, to: Date) async throws -> LedgerSnapshot { ledger }
    func fetchAccounts() async throws -> [FinancialAccount] { ledger.accounts }
    func fetchTransactions(accountID: String, from: Date, to: Date) async throws -> [LedgerTransaction] { ledger.transactions }
    func fetchBalances() async throws -> [AccountBalance] { ledger.balances }
}

@Test func syncLeavesOutWhatAStatementAlreadyPutInTheSameAccount() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try LedgerStore(url: folder.appendingPathComponent("test.sqlite"), key: Data(repeating: 78, count: 32))
    let day = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let account = FinancialAccount(id: "bank", name: "Checking", institution: "Harbor", kind: .checking, currency: "USD", balance: 10, asOf: day)
    func row(_ id: String, _ merchant: String) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: "bank", date: day, merchant: merchant, amount: -5, category: "Coffee")
    }
    // The bank reported one coffee; a statement then added the day's second one.
    try store.merge(LedgerSnapshot(accounts: [account], transactions: [row("x1", "JUNIPER CAFE #32")]))
    try store.merge(LedgerSnapshot(accounts: [account], transactions: [row("csv-tx:s2", "Juniper Cafe")]))
    // The bank now reports both, and a third purchase nothing has seen.
    let reported = LedgerSnapshot(accounts: [account], transactions: [row("x1", "JUNIPER CAFE #32"), row("x2", "JUNIPER CAFE #32"),
        LedgerTransaction(id: "x3", accountID: "bank", date: day, merchant: "CITY TRANSIT", amount: -3, category: "Public Transit")])
    let ledger = try await LedgerSynchronizer().sync(provider: FixedProvider(ledger: reported), store: store,
                                                     from: day.addingTimeInterval(-86_400), to: day.addingTimeInterval(86_400))
    #expect(Set(ledger.transactions.map(\.id)) == ["x1", "csv-tx:s2", "x3"])
}

@Test func providerCoverageRequiresAnExplicitInterval() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try LedgerStore(url: folder.appendingPathComponent("test.sqlite"), key: Data(repeating: 13, count: 32))
    defer { store.close() }
    let day = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var snapshot = LedgerSnapshot(accounts: [.init(id: "a", name: "Bank", institution: "Example", kind: .checking,
                                                     currency: "USD", balance: 1, asOf: day)])
    let sync = LedgerSynchronizer()
    let from = day.addingTimeInterval(-86400 * 20)
    _ = try await sync.sync(provider: FixedProvider(ledger: snapshot), store: store, from: from, to: day)
    #expect(try store.overlay().evidence.intervals.isEmpty)
    let declared = StatementInterval(accountID: "a", firstDay: day.addingTimeInterval(-86400), lastDay: day)
    snapshot.statementIntervals = [declared]
    _ = try await sync.sync(provider: FixedProvider(ledger: snapshot), store: store, from: from, to: day)
    #expect(try store.overlay().evidence.intervals == [declared])
}
