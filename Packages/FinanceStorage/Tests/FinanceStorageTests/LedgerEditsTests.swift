import Foundation
import Testing
import FinanceCore
@testable import FinanceStorage

private typealias F = HistoryFixture

private func seeded() throws -> HistoryFixture {
    let fixture = try HistoryFixture()
    try fixture.store.merge(LedgerSnapshot(
        accounts: [F.account(balance: 100, days: 0), F.account("savings", balance: 500, days: 0, kind: .savings)],
        transactions: [F.row("costco", -150, "COSTCO WHSE #1", category: "Shopping"),
                       F.row("out", -200, "Online transfer", days: 1),
                       F.row("in", 200, "Deposit", account: "savings", days: 2),
                       F.row("cafe", -4, "Blue Bottle", category: "Dining")]))
    return fixture
}

private func key(_ id: String, _ account: String = "checking") -> TransactionKey { TransactionKey(accountID: account, transactionID: id) }

@Test func editsSplitsAndTransfersRoundTripAndShowInTheLedger() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    try store.setEdit(TransactionEdit(category: " Treats ", merchant: "Blue Bottle Hayes", note: "with Sam"), for: key("cafe"))
    try store.setSplit([SplitLine(category: "Groceries", amount: -110), SplitLine(category: "Household", amount: -40)], for: key("costco"))
    #expect(throws: LedgerStoreError.invalidSplit) {
        try store.setSplit([SplitLine(category: "Groceries", amount: -100), SplitLine(category: "Household", amount: -40)], for: key("costco"))
    }
    #expect(throws: LedgerStoreError.invalidReference) { try store.setEdit(TransactionEdit(note: "x"), for: key("missing")) }

    let overlay = try store.overlay()
    #expect(overlay.edits[key("cafe")] == TransactionEdit(category: "Treats", merchant: "Blue Bottle Hayes", note: "with Sam"))
    // A failed split leaves the earlier one in place.
    #expect(overlay.splits[key("costco")]?.map(\.category) == ["Groceries", "Household"])

    let shown = try store.snapshot().presented(with: overlay).snapshot.transactions
    #expect(shown.map(\.category).sorted() == ["Groceries", "Household", "Transfer", "Transfer", "Treats"])

    // Clearing everything returns the imported rows.
    try store.setEdit(TransactionEdit(), for: key("cafe"))
    try store.setSplit(nil, for: key("costco"))
    let pair = TransferPair(outflow: key("out"), inflow: key("in", "savings"))
    try store.setTransfer(pair, linked: false)
    let cleared = try store.overlay()
    #expect(cleared.edits.isEmpty && cleared.splits.isEmpty)
    #expect(cleared.rejectedTransfers == [pair])
    #expect(try store.snapshot().presented(with: cleared).snapshot.transactions.allSatisfy { $0.category != "Transfer" })
}

@Test func confirmingATransferReleasesAnyEarlierPairOfEitherSide() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    let first = TransferPair(outflow: key("out"), inflow: key("in", "savings"))
    let second = TransferPair(outflow: key("cafe"), inflow: key("in", "savings"))
    try store.setTransfer(first, linked: true)
    try store.setTransfer(second, linked: true)
    #expect(try store.overlay().linkedTransfers == [second])
    try store.setTransfer(second, linked: nil)
    #expect(try store.overlay().linkedTransfers.isEmpty)
    #expect(throws: LedgerStoreError.invalidTransfer) { try store.setTransfer(TransferPair(outflow: key("out"), inflow: key("cafe")), linked: true) }
}

@Test func rulesKeepTheirOrderAndRejectEmptyFields() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    let coffee = CategoryRule(pattern: "blue bottle", category: "Coffee", merchant: "Blue Bottle")
    let bulk = CategoryRule(pattern: "costco", match: .startsWith, accountID: "checking", direction: .outflow,
                            minimum: 100, maximum: Decimal(string: "999.99"), category: "Groceries")
    try store.saveRules([coffee, bulk])
    #expect(try store.overlay().rules == [coffee, bulk])
    try store.saveRules([bulk])
    #expect(try store.overlay().rules == [bulk])
    #expect(throws: LedgerStoreError.invalidCategory) { try store.saveRules([CategoryRule(pattern: "x", category: "  ")]) }
    #expect(try store.overlay().rules == [bulk])
}

@Test func renamingACategoryReachesEveryPlaceItIsUsed() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    try store.addCategory("Coffee")
    try store.addCategory("coffee ")
    #expect(try store.overlay().customCategories == ["Coffee"])
    try store.setEdit(TransactionEdit(category: "Coffee"), for: key("cafe"))
    try store.setSplit([SplitLine(category: "Dining", amount: -100), SplitLine(category: "Coffee", amount: -50)], for: key("costco"))
    try store.saveRules([CategoryRule(pattern: "blue", category: "coffee")])
    var workspace = try store.workspace()
    workspace.budgets = [BudgetLimit(category: "Coffee", limit: 40, currency: "USD"), BudgetLimit(category: "Dining", limit: 300, currency: "USD")]
    try store.saveWorkspace(workspace)

    try store.renameCategory("COFFEE", to: "Cafés")
    var overlay = try store.overlay()
    #expect(overlay.customCategories == ["Cafés"])
    #expect(overlay.edits[key("cafe")]?.category == "Cafés")
    #expect(overlay.splits[key("costco")]?.map(\.category) == ["Dining", "Cafés"])
    #expect(overlay.rules.map(\.category) == ["Cafés"])
    #expect(try store.workspace().budgets.map(\.category) == ["Cafés", "Dining"])

    // Imported rows keep their text and show the new name; a later rename follows the chain.
    try store.renameCategory("Dining", to: "Eating out")
    try store.renameCategory("Eating out", to: "Food")
    overlay = try store.overlay()
    #expect(overlay.category("dining") == "Food")
    #expect(overlay.category("Eating Out") == "Food")
    let shown = try store.snapshot().presented(with: overlay).snapshot.transactions
    #expect(shown.first { $0.splitParentID == "costco" }?.category == "Food")

    // Renaming onto an existing category merges the two, and renaming back undoes the alias.
    try store.renameCategory("Cafés", to: "Food")
    overlay = try store.overlay()
    #expect(overlay.customCategories == ["Food"])
    #expect(overlay.edits[key("cafe")]?.category == "Food")
    try store.renameCategory("Food", to: "Dining")
    overlay = try store.overlay()
    #expect(overlay.categoryAliases[SpendingCategory.key("Dining")] == nil)
    #expect(overlay.category("Eating out") == "Dining")
    #expect(overlay.customCategories == ["Dining"])
    #expect(throws: LedgerStoreError.invalidCategory) { try store.renameCategory("Dining", to: " ") }
    for reserved in ["Transfer", "credit card payment", "Income"] {
        #expect(throws: LedgerStoreError.invalidCategory) { try store.renameCategory(reserved, to: "Moving money") }
    }
}

@Test func accountsCanTakeTheirOwnNames() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    try fixture.store.renameAccount("savings", to: "  Rainy day  ")
    #expect(try fixture.store.overlay().accountNames == ["savings": "Rainy day"])
    // A later import doesn't overwrite the person's name.
    try fixture.store.merge(LedgerSnapshot(accounts: [F.account("savings", balance: 510, days: 3, kind: .savings)]))
    let shown = try fixture.store.snapshot().presented(with: try fixture.store.overlay()).snapshot
    #expect(shown.accounts.first { $0.id == "savings" }?.name == "Rainy day")
    try fixture.store.renameAccount("savings", to: nil)
    #expect(try fixture.store.overlay().accountNames.isEmpty)
    #expect(throws: LedgerStoreError.invalidReference) { try fixture.store.renameAccount("nowhere", to: "x") }
}
