import Foundation
import FinanceCore
import FinanceIntegrations
import FinanceServices
import FinanceStorage
import Testing

@Test func dashboardUsesPersistedStatementDataAfterAnOverlappingImport() async throws {
    let csv = Data("""
        date,merchant,amount,category
        2026-04-02,Fixture Payroll,2000.00,Income
        2026-04-03,Fixture Market,-45.67,Groceries
        """.utf8)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("ledger.sqlite")
    let key = Data(repeating: 101, count: 32)
    let statement = try CSVImportProvider(data: csv, accountName: "Testing", closingBalance: 3000)
    let coordinator = LedgerSynchronizer()
    let store = try LedgerStore(url: url, key: key)
    for _ in 0..<2 {
        _ = try await coordinator.sync(provider: statement, store: store, from: .distantPast, to: .distantFuture)
    }
    let restored = try LedgerStore(url: url, key: key).snapshot()
    let account = try #require(restored.accounts.first)
    let dashboard = LedgerAnalytics(snapshot: restored)
    let month = dashboard.month(containing: account.asOf)
    #expect(restored.transactions.count == 2)
    #expect(month.income == 2000)
    #expect(month.expenses == Decimal(string: "45.67")!)
    #expect(dashboard.netWorth(asOf: account.asOf) == 3000)

    let flow = dashboard.cashFlow(containing: account.asOf)
    #expect(flow.netSavings == Decimal(string: "1954.33"))
    #expect(flow.categories.map(\.category) == ["Groceries"])
    #expect(flow.transactions(for: "Groceries").map(\.merchant) == ["Fixture Market"])
    let bridge = try #require(dashboard.balanceBridge(ending: account.asOf).last)
    #expect(bridge.opening == nil)
    #expect(bridge.closing == 3000)
    #expect(bridge.change == nil)
    let observed = try #require(bridge.days.last)
    #expect(observed.transactions.map(\.id) == flow.transactions(for: "Groceries").map(\.id))
    #expect(observed.observedAccountCount == 1)
}
