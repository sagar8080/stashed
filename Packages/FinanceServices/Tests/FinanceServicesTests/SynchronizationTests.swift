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
