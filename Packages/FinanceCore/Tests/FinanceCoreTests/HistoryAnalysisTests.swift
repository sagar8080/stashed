import FinanceCore
import Foundation
import Testing

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}()

private func day(_ month: Int, _ day: Int = 1) -> Date {
    utc.date(from: .init(year: 2025, month: month, day: day))!
}

private func row(_ id: String, month: Int, amount: Decimal, category: String = "Dining", account: String = "a",
                 pending: Bool = false, parent: String? = nil) -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: account, date: day(month, 8), merchant: "Example", amount: amount,
                      category: category, isPending: pending, splitParentID: parent)
}

private func analysis(_ rows: [LedgerTransaction], coverage: [StatementInterval] = []) -> HistoryAnalysis {
    let through = day(12, 17)
    let accounts = ["a", "b", "c"].map {
        FinancialAccount(id: $0, name: "Fixture", institution: "Test", kind: .checking, currency: $0 == "c" ? "EUR" : "USD",
                         balance: $0 == "a" ? 123 : 50, asOf: through)
    }
    var snapshot = LedgerSnapshot(accounts: accounts, transactions: rows)
    snapshot.statementIntervals = coverage
    let analytics = LedgerAnalytics(snapshot: snapshot, currency: "USD", calendar: utc)
    return HistoryAnalysis(analytics: analytics, history: analytics.history(through: through), through: through)
}

@Test func historyAverageNeedsThreeAdjacentMonthsInOnePostingScope() throws {
    let items = [
        row("partial", month: 1, amount: -140), row("two", month: 2, amount: -60),
        row("three", month: 3, amount: 90, category: "Income"),
        row("refund", month: 4, amount: 30), row("gap", month: 5, amount: -30, category: "Transfer"),
        row("six", month: 6, amount: -10), row("seven", month: 7, amount: -10),
        row("other", month: 8, amount: -70, account: "b"),
        row("nine", month: 9, amount: -10), row("ten", month: 10, amount: -20),
        row("eleven", month: 11, amount: -30), row("current", month: 12, amount: -900)
    ]
    let result = analysis(items)
    #expect(result.averages.keys.sorted() == [day(4), day(11)])
    let april = try #require(result.averages[day(4)])
    #expect(april.netCashFlow == 20)
    #expect(april.spending(in: " DINING ") == 10)
    #expect(april.spending(in: nil) == 10)
    #expect(april.spending(in: "Health") == 0)
    let gap = StatementInterval(accountID: "a", firstDay: day(3, 2), lastDay: day(3, 31))
    #expect(analysis(items, coverage: [gap]).averages[day(4)] == nil)
}

@Test func historyPurchaseBubblesUseGrossChargesAndCountSplitPurchasesOnce() throws {
    let items = [
        row("a1", month: 3, amount: -40, parent: "x"), row("a2", month: 3, amount: -2, category: "dining", parent: "x"),
        row("b", month: 3, amount: -18), row("refund", month: 3, amount: 8),
        row("credit", month: 3, amount: 15, category: "Shopping"), row("pending", month: 3, amount: -50, pending: true),
        row("transfer", month: 3, amount: -10, category: "Transfer"), row("euro", month: 3, amount: -5, account: "c"),
        row("reversal", month: 3, amount: -100, category: "Salary")
    ]
    let result = analysis(items)
    let item = try #require(result.purchases[day(3)]?.first)
    #expect(result.purchases[day(3)]?.count == 1)
    #expect(item.count == 2 && item.charged == 60 && item.average == 30)
    #expect(item.credited == 8 && item.net == 52)
}

@Test func verifiedCoverageCanIncludeQuietEdgesButNeverBridgeAnUncoveredDay() throws {
    let rows = [row("first", month: 1, amount: -30), row("middle", month: 2, amount: -60),
                row("last", month: 3, amount: -90)]
    let full = StatementInterval(accountID: "a", firstDay: day(1), lastDay: day(3, 31))
    let complete = analysis(rows, coverage: [full])
    #expect(complete.averages[day(3)]?.spending(in: nil) == 60)
    let partial = analysis(rows, coverage: [
        StatementInterval(accountID: "a", firstDay: day(1), lastDay: day(2, 4)),
        StatementInterval(accountID: "a", firstDay: day(2, 6), lastDay: day(3, 31))
    ])
    #expect(partial.averages[day(3)] == nil)
}
