# Storage fixtures

`ledger-v1.sqlite` is a SQLCipher ledger written by the `v1-ledger` schema at commit `93406f0`,
before schema v2 moved workspace preferences out of the `workspace.v1` setting. Its 32-byte
key is `0x2A` repeated. It contains:

- A checking account with the multibyte ID `café·checking` and a credit card account `card`
- Four transactions, two dated balance reports, and the encoded preferences document
- Two budgets, one savings goal, two reward cards (one linked to `card`)
- Category edits for two transactions and one for a transaction that doesn't exist
- A SimpleFIN sync date and the menu-balance opt-in

Keep this file unchanged. Add a new fixture for each later schema version.

To regenerate it, check out `93406f0`, add this test to `Packages/FinanceStorage/Tests/FinanceStorageTests`,
and run it with `STASHED_V1_FIXTURE=/path/to/ledger-v1.sqlite swift test --filter makeLedgerV1Fixture`.

```swift
import Foundation
import Testing
import FinanceCore
@testable import FinanceStorage

// Verbatim shapes of the preferences that the app at commit 93406f0 encoded into the "workspace.v1" setting.
private struct BudgetLimit: Codable { var id = UUID(); var category: String; var limit: Decimal; var currency: String }
private struct SavingsPlan: Codable { var id = UUID(); var name: String; var target: Decimal; var saved: Decimal; var monthly: Decimal; var currency: String }
private struct CardPreference: Codable {
    var id = UUID(); var name: String; var baseRate: Decimal; var category: String; var bonusRate: Decimal
    var accountID: String?; var annualFee: Decimal = 0; var currency: String? = nil
}
private struct WorkspacePreferences: Codable {
    var budgets: [BudgetLimit] = []; var goals: [SavingsPlan] = []; var cards: [CardPreference] = []
    var categories: [String: String] = [:]; var lastSync: Date?; var showMenuBalance: Bool?
}
private func rowKey(_ row: LedgerTransaction) -> String { "\(row.accountID.utf8.count):\(row.accountID)\(row.id)" }

@Test(.enabled(if: ProcessInfo.processInfo.environment["STASHED_V1_FIXTURE"] != nil))
func makeLedgerV1Fixture() throws {
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STASHED_V1_FIXTURE"]!)
    try? FileManager.default.removeItem(at: url)
    let day = { (d: Int) in Date(timeIntervalSinceReferenceDate: 815_000_000 + Double(d) * 86_400) }
    // A multibyte account ID checks that category keys are split by UTF-8 length.
    let checking = FinancialAccount(id: "café·checking", name: "Fixture Checking", institution: "Fixture Bank",
                                    kind: .checking, currency: "USD", balance: Decimal(string: "4210.55")!, asOf: day(30))
    let card = FinancialAccount(id: "card", name: "Fixture Card", institution: "Fixture Bank",
                                kind: .credit, currency: "USD", balance: Decimal(string: "-312.40")!, asOf: day(30))
    let rows = [
        LedgerTransaction(id: "pay-1", accountID: checking.id, date: day(1), merchant: "Fixture Payroll", amount: 3200, category: "Income"),
        LedgerTransaction(id: "rent-1", accountID: checking.id, date: day(2), merchant: "Fixture Apartments", amount: -1700, category: "Housing"),
        LedgerTransaction(id: "mkt-1", accountID: card.id, date: day(3), merchant: "Fixture Market", amount: Decimal(string: "-54.27")!, category: "Groceries"),
        LedgerTransaction(id: "cafe-1", accountID: card.id, date: day(4), merchant: "Corner Cafe", amount: Decimal(string: "-6.10")!, category: "Uncategorized"),
    ]
    let store = try LedgerStore(url: url, key: Data(repeating: 0x2A, count: 32))
    try store.merge(LedgerSnapshot(accounts: [checking, card], transactions: rows, balances: [
        AccountBalance(accountID: checking.id, date: day(30), amount: checking.balance),
        AccountBalance(accountID: card.id, date: day(30), amount: card.balance),
    ]))
    let id = { (n: Int) in UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }
    let preferences = WorkspacePreferences(
        budgets: [BudgetLimit(id: id(1), category: "Groceries", limit: 650, currency: "USD"),
                  BudgetLimit(id: id(2), category: "Dining", limit: Decimal(string: "120.50")!, currency: "USD")],
        goals: [SavingsPlan(id: id(3), name: "Emergency fund", target: 15000, saved: Decimal(string: "10800.25")!, monthly: 450, currency: "USD")],
        cards: [CardPreference(id: id(4), name: "Everyday Cash", baseRate: 2, category: "Other", bonusRate: 2, accountID: card.id, annualFee: 95, currency: "USD"),
                CardPreference(id: id(5), name: "Market Rewards", baseRate: 1, category: "Groceries", bonusRate: 3)],
        categories: [rowKey(rows[3]): "Dining", rowKey(rows[1]): "Rent",
                     // An edit whose transaction no longer exists.
                     "4:gonemissing": "Travel"],
        lastSync: day(29), showMenuBalance: true)
    try store.setSetting(JSONEncoder().encode(preferences), for: "workspace.v1")
}
```
