import Foundation
import FinanceCore
import FinanceIntegrations
import FinanceStorage
import Testing

@Test func threeStatementFormatsReconcileInOneEncryptedCardLedger() async throws {
    let calendar = Calendar.current
    func close(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 23))!
    }
    let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: local) }
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Packages/FinanceIntegrations/Tests/FinanceIntegrationsTests/Fixtures")
    let statements = [
        ("september.csv", close(9,30), Decimal(string: "-163.99")!),
        ("october.xlsx", close(10,31), Decimal(string: "-184.28")!),
        ("november.pdf", close(11,30), Decimal(string: "-191.60")!)
    ]
    let url = local.appendingPathComponent("ledger.sqlite")
    let key = Data(repeating: 89, count: 32)
    let store = try LedgerStore(url: url, key: key)
    let card = CardStatementImporter.account(name: "Harbor Card", institution: "Fixture Bank", kind: .credit,
                                             currency: "USD", closingBalance: 0, asOf: close(9,1))
    for (name, ending, balance) in statements {
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent(name))
        let parsed = try await CardStatementImporter.preview(data: bytes, filename: name, convention: .signedLedger, statementEnd: ending)
        #expect(parsed.issues.isEmpty)
        #expect(parsed.rows.count == 4)
        let statement = try parsed.snapshot(account: card, closingBalance: balance, balanceDate: ending)
        try store.merge(statement)
        try store.merge(statement)
    }
    let snapshot = try LedgerStore(url: url, key: key).snapshot()
    #expect(snapshot.accounts.count == 1)
    #expect(snapshot.accounts.first?.balance == Decimal(string: "-191.60"))
    #expect(snapshot.transactions.count == 12)
    let analytics = LedgerAnalytics(snapshot: snapshot, currency: "USD")
    let november = analytics.cashFlow(containing: close(11,30))
    #expect(november.spent == Decimal(string: "107.32"))
    #expect(november.income == 0)
    #expect(november.transactions.count == 3)
    #expect(november.transactions(for: "Groceries").first?.merchant == "Whole Foods Market")
    let groceries = BudgetPlan(category: "Groceries", limit: 100)
    #expect(groceries.remaining(in: analytics.month(containing: close(11,30))) == Decimal(string: "27.55"))
    let last = try #require(analytics.balanceBridge(ending: close(11,30), months: 3).last)
    #expect(last.change == Decimal(string: "-7.32"))
    let sub = try #require(analytics.recurring(asOf: close(11,30)).first { $0.merchant == "Spotify" })
    #expect(sub.amount == Decimal(string: "12.99"))
    #expect(calendar.isDate(sub.nextDate, inSameDayAs: close(12,8)))
}
