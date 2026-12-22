import FinanceCore
import Foundation
import Testing
@testable import FinanceIntelligence

private let day = Date(timeIntervalSinceReferenceDate: 815_000_000)

private func account(_ id: String, _ currency: String) -> FinancialAccount {
    FinancialAccount(id: id, name: id, institution: "Fixture", kind: .checking, currency: currency, balance: 0, asOf: day)
}

@Test func reviewPutsUrgentItemsThenTheMostMoneyFirst() {
    let rows = [-10, -20, -30, -4_000, 900].enumerated().map { index, amount in
        LedgerTransaction(id: "\(index)", accountID: "usd", date: day, merchant: "Fixture", amount: Decimal(amount), category: "Dining")
    } + [-3_000, -2_000, -9_000].enumerated().map { index, amount in
        LedgerTransaction(id: "y\(index)", accountID: "yen", date: day, merchant: "Fixture", amount: Decimal(amount), category: "Dining")
    } + [LedgerTransaction(id: "moved", accountID: "usd", date: day, merchant: "Fixture", amount: -50_000, category: "Transfer"),
         LedgerTransaction(id: "waiting", accountID: "usd", date: day, merchant: "Fixture", amount: -50_000, category: "Dining", isPending: true)]
    let typical = ReviewOrder.typical(in: LedgerSnapshot(accounts: [account("usd", "usd"), account("yen", "JPY")], transactions: rows))
    #expect(typical == ["USD": 30, "JPY": 3_000])

    func rank(_ id: String, _ amount: Decimal, _ currency: String = "USD", urgent: Bool = false, on offset: TimeInterval = 0) -> ReviewRank {
        ReviewRank(id: id, urgent: urgent, amount: amount, typical: typical[currency], date: day.addingTimeInterval(offset))
    }
    let order = [rank("small", -5), rank("yen", -6_000, "JPY"), rank("late", -1, urgent: true), rank("large", 300),
                 rank("newer", -5, on: 60), rank("a", -5), rank("unknown", -9_999, "CHF")].sorted(by: ReviewRank.precedes).map(\.id)
    // 6,000 yen is two typical purchases in yen, not 200 in dollars. A currency with nothing to compare comes last.
    #expect(order == ["late", "large", "yen", "newer", "a", "small", "unknown"])
}

@Test func aFewLettersFindTheCategory() {
    let names = ["Groceries", "Dining", "Fast food", "Food and drink", "Seafood", "Café", "Foo"]
    #expect(CategorySearch.matches("foo", in: names) == ["Foo", "Food and drink", "Fast food", "Seafood"])
    #expect(CategorySearch.matches("CAFE ", in: names) == ["Café"])
    #expect(CategorySearch.matches("d", in: names, limit: 2) == ["Dining", "Food and drink"])
    #expect(CategorySearch.matches("  ", in: names).isEmpty && CategorySearch.matches("zz", in: names).isEmpty)
}
