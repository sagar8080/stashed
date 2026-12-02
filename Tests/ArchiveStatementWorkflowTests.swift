import FinanceCore
import FinanceIntegrations
import FinanceStorage
import Foundation
import Testing

@Test func fiveYearsOfCheckingPDFsReconcileAndReopenInHistory() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = folder.appendingPathComponent("archive.sqlite")
    let key = Data(repeating: 61, count: 32)
    let store = try LedgerStore(url: database, key: key)
    let account = CardStatementImporter.account(name: "Cedar Checking", institution: "Cedar Cooperative",
        kind: .checking, currency: "USD", closingBalance: 0, asOf: ArchiveStatementFixture.date(0, day: 1))
    // Read newest first and repeat the oldest. Account identity, dates and totals must survive either order.
    for month in Array((0..<60).reversed()) + [0] {
        let url = folder.appendingPathComponent("checking-\(month).pdf")
        try ArchiveStatementFixture.write(month, to: url)
        let preview = try await CardStatementImporter.preview(data: Data(contentsOf: url), filename: url.lastPathComponent)
        #expect(preview.issues.isEmpty)
        let close = try #require(preview.detectedStatementEnd)
        let balance = try #require(preview.detectedBalance)
        #expect(balance == Decimal(ArchiveStatementFixture.opening(month) + ArchiveStatementFixture.netChange(month)))
        try store.merge(preview.snapshot(account: account, closingBalance: balance, balanceDate: close))
    }
    let restored = try LedgerStore(url: database, key: key).snapshot()
    #expect(restored.accounts.count == 1)
    #expect(restored.balances.count == 60)
    #expect(restored.transactions.count == 245)
    let end = ArchiveStatementFixture.date(59, day: 31)
    let history = LedgerAnalytics(snapshot: restored, currency: "USD").history(ending: end, months: 60)
    #expect(history.count == 60)
    for (month, point) in history.enumerated() {
        #expect(Calendar.current.isDate(point.date, equalTo: ArchiveStatementFixture.date(month, day: 1), toGranularity: .month))
        #expect(point.income == Decimal(ArchiveStatementFixture.income(month)))
        #expect(point.spending == Decimal(ArchiveStatementFixture.spending(month)))
        #expect(point.netCashFlow == Decimal(ArchiveStatementFixture.income(month) - ArchiveStatementFixture.spending(month)))
        #expect(point.netWorth == Decimal(ArchiveStatementFixture.opening(month) + ArchiveStatementFixture.netChange(month)))
    }
}
