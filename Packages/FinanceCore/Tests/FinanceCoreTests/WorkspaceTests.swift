import Foundation
import Testing
@testable import FinanceCore

@Test func budgetCurrencyMatchingIgnoresCaseButKeepsCurrenciesSeparate() {
    let budget = BudgetLimit(category: "Dining", limit: 100, currency: "usd")
    #expect(budget.isInCurrency("USD") && budget.isInCurrency("uSd"))
    #expect(!budget.isInCurrency("CAD"))
}

@Test func transactionKeysRoundTripWhateverTheirIDsContain() {
    let keys = [
        TransactionKey(accountID: "café·checking", transactionID: "rent-1"),
        TransactionKey(accountID: "a:b", transactionID: "12:34"),
        TransactionKey(accountID: "", transactionID: "only-transaction"),
        TransactionKey(accountID: "account", transactionID: ""),
        TransactionKey(accountID: String(repeating: "x", count: 1200), transactionID: "🧾"),
    ]
    for key in keys { #expect(TransactionKey(rowKey: key.rowKey) == key) }
    // The length prefix keeps different splits of the same characters apart.
    #expect(TransactionKey(accountID: "ab", transactionID: "c").rowKey != TransactionKey(accountID: "a", transactionID: "bc").rowKey)
    let row = LedgerTransaction(id: "t", accountID: "acct", date: .now, merchant: "M", amount: -1, category: "Other")
    #expect(TransactionKey(row).rowKey == "4:acctt")
}

@Test func malformedRowKeysAreRejected() {
    for text in ["", "acct", ":abc", "x:abc", "9:short", "-1:abc", "1234567:a"] {
        #expect(TransactionKey(rowKey: text) == nil, "\(text)")
    }
}

@Test func activeMonthsAreGroupedByCurrency() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }
    let ledger = LedgerSnapshot(
        accounts: [FinancialAccount(id: "us", name: "Checking", institution: "Bank", kind: .checking, currency: "usd", balance: 10, asOf: try date(2026, 11, 30)),
                   FinancialAccount(id: "eu", name: "Konto", institution: "Bank", kind: .checking, currency: "EUR", balance: 5, asOf: try date(2026, 11, 2))],
        transactions: [LedgerTransaction(id: "a", accountID: "us", date: try date(2026, 9, 15), merchant: "M", amount: -1, category: "Other"),
                       LedgerTransaction(id: "b", accountID: "unknown", date: try date(2025, 1, 1), merchant: "M", amount: -1, category: "Other")],
        balances: [AccountBalance(accountID: "eu", date: try date(2026, 10, 31), amount: 4)])
    let months = ledger.activeMonths(calendar: calendar)
    #expect(Set(months.keys) == ["USD", "EUR"])
    func month(_ year: Int, _ month: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: 1)))
    }
    #expect(months["USD"] == [try month(2026, 11), try month(2026, 9)])
    #expect(months["EUR"] == [try month(2026, 11), try month(2026, 10)])
}
