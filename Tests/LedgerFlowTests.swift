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

@Test func automaticPDFIntakeReconcilesAcrossOrderUndoAndReopen() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("journal.sqlite")
    let key = Data(repeating: 42, count: 32)
    var documents = [StatementEvidence]()
    for offset in [1, 0] {
        let file = folder.appendingPathComponent("\(UUID()).pdf")
        try ArchiveStatementFixture.write(offset, to: file)
        let evidence = try await AutomaticStatement.read(data: Data(contentsOf: file), filename: file.lastPathComponent)
        documents.append(evidence)
    }
    let store = try LedgerStore(url: url, key: key)
    let plan = StatementPlan(documents, stored: try store.snapshot(), suffixes: [:], known: [])
    #expect(plan.accepted.count == 2)
    let group = UUID()
    #expect(try store.importDocuments(plan.accepted, group: group) == 2)
    #expect(try store.importDocuments(documents, group: UUID()) == 0)
    store.close()
    let restored = try LedgerStore(url: url, key: key)
    let ledger = try EconomicLedger(snapshot: restored.snapshot(), overlay: restored.overlay())
    let report = ledger.report(.init(currency: "USD", through: ArchiveStatementFixture.date(1, day: 28)))
    #expect(ledger.presented.snapshot.accounts.count == 1)
    #expect(report.balances.difference == 0)
    #expect(report.grossMovement == 700)
    #expect(report.flow.netSpending == Decimal(ArchiveStatementFixture.spending(0) + ArchiveStatementFixture.spending(1)))
    try restored.undoDocuments(group)
    #expect(try restored.snapshot().accounts.isEmpty)
    #expect(try restored.documentDigests().isEmpty)
    #expect(try restored.overlay().evidence.intervals.isEmpty)
    restored.close()
}

@Test func automaticImportsConvergeForEveryAccountOrder() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func parse(_ bank: String, _ kind: String, _ open: Int, _ close: Int, _ rows: [String]) async throws -> StatementEvidence {
        let header = ["Institution," + bank, kind + " statement", "Account ending in 0123", "Currency,USD",
                      "Statement period: 2025-01-01 to 2025-02-28", "Opening balance,\(open).00",
                      "Closing balance as of 2025-02-28,\(close).00", "Date,Description,Amount"]
        return try await AutomaticStatement.read(data: Data((header + rows).joined(separator: "\n").utf8),
                                                 filename: UUID().uuidString + ".csv")
    }
    let checking = try await parse("Example Bank", "Checking account", 80, 430, [
        "2025-01-02,Payroll,500.00", "2025-01-31,Transfer to savings,-100.00", "2025-02-16,Credit card payment,-50.00"])
    let card = try await parse("Card Bank", "Credit card", 0, 0, [
        "2025-01-09,Whole Foods,-60.00", "2025-02-09,Whole Foods refund,10.00", "2025-02-16,Payment thank you,50.00"])
    let savings = try await parse("Reserve Bank", "Savings account", 20, 122, [
        "2025-02-01,Transfer from checking,100.00", "2025-02-25,Interest earned,2.00"])
    let scope = ReportScope(currency: "USD", through: try #require(checking.intervals.first?.lastDay))
    let items = [checking, card, savings]
    var baseline: [JournalEvent]?
    for order in [[0,1,2], [0,2,1], [1,0,2], [1,2,0], [2,0,1], [2,1,0]] {
        let url = folder.appendingPathComponent(UUID().uuidString)
        let store = try LedgerStore(url: url, key: Data(repeating: 19, count: 32))
        defer { store.close() }
        let groups = [UUID(), UUID(), UUID()]
        for (position, index) in order.enumerated() {
            let plan = try StatementPlan([items[index]], stored: store.snapshot(),
                                         suffixes: store.overlay().accountSuffixes, known: store.documentDigests())
            #expect(try store.importDocuments(plan.accepted, group: groups[index]) == 1)
            let ledger = try EconomicLedger(snapshot: store.snapshot(), overlay: store.overlay())
            let report = ledger.report(scope)
            if position < 2 {
                #expect(report.netSavings == nil)
            } else {
                #expect(report.netSavings == 452)
                #expect(report.grossMovement == 150)
                #expect(report.balances.closing == 552)
                #expect(report.balances.mismatchCount == 0)
                if let baseline { #expect(ledger.events == baseline) }
                else { baseline = ledger.events }
            }
        }
        #expect(try store.importDocuments(items, group: UUID()) == 0)
        try store.undoDocuments(groups[2])
        let withoutSavings = try EconomicLedger(snapshot: store.snapshot(), overlay: store.overlay()).report(scope)
        #expect(withoutSavings.netSavings == nil)
        #expect(withoutSavings.missingPeers.map(\.economicKind) == [.savings])
        #expect(withoutSavings.flow.netSpending == 50)
        #expect(try store.importDocuments([savings], group: groups[2]) == 1)
        #expect(try EconomicLedger(snapshot: store.snapshot(), overlay: store.overlay()).events == baseline)
    }
}
