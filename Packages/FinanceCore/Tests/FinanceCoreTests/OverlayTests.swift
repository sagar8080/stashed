import Foundation
import Testing
@testable import FinanceCore

private let day = Date(timeIntervalSinceReferenceDate: 815_000_000)
private func account(_ id: String, _ kind: AccountKind = .checking, currency: String = "USD") -> FinancialAccount {
    FinancialAccount(id: id, name: id.capitalized, institution: "Bank", kind: kind, currency: currency, balance: 0, asOf: day)
}
private func row(_ id: String, _ account: String, _ amount: Decimal, _ merchant: String = "Merchant",
                 category: String = "Other", days: Double = 0, pending: Bool = false) -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: account, date: day.addingTimeInterval(days * 86400), merchant: merchant,
                      amount: amount, category: category, isPending: pending)
}
private func key(_ row: LedgerTransaction) -> TransactionKey { TransactionKey(row) }

@Test func editsBeatRulesAndRulesBeatImportedCategories() {
    let cafe = row("t1", "checking", -4, "SQ *BLUE BOTTLE COFFEE #12", category: "Uncategorized")
    // The same transaction ID in another account is a different transaction.
    let other = row("t1", "card", -20, "Blue Bottle Coffee", category: "Groceries")
    let rent = row("t2", "checking", -1800, "ACH PROPERTY MGMT", category: "Housing")
    let ledger = LedgerSnapshot(accounts: [account("checking"), account("card", .credit)], transactions: [cafe, other, rent])
    var overlay = LedgerOverlay(rules: [
        CategoryRule(pattern: "blue bottle", accountID: "checking", category: "Coffee", merchant: "Blue Bottle"),
        CategoryRule(pattern: "blue bottle", category: "Dining"),
    ])
    var shown = ledger.presented(with: overlay).snapshot.transactions
    #expect(shown.map(\.category) == ["Coffee", "Dining", "Housing"])
    #expect(shown.map(\.merchant) == ["Blue Bottle", "Blue Bottle Coffee", "ACH PROPERTY MGMT"])

    overlay.edits[key(cafe)] = TransactionEdit(category: "Treats", merchant: "Blue Bottle Hayes", note: "with Sam")
    overlay.categoryAliases[SpendingCategory.key("housing")] = "Home"
    shown = ledger.presented(with: overlay).snapshot.transactions
    #expect(shown[0].category == "Treats")
    #expect(shown[0].merchant == "Blue Bottle Hayes")
    #expect(shown[0].note == "with Sam")
    #expect(shown[2].category == "Home")
    #expect(overlay.categoryNames(in: ledger).contains("Home"))
    #expect(!overlay.categoryNames(in: ledger).contains("Housing"))
}

@Test func hiddenRowsLeaveTheLedgerButStayRestorable() {
    let kept = row("a", "checking", -10)
    let dropped = row("b", "checking", -99, "Duplicate charge")
    let ledger = LedgerSnapshot(accounts: [account("checking")], transactions: [kept, dropped])
    let presented = ledger.presented(with: LedgerOverlay(edits: [key(dropped): TransactionEdit(isHidden: true)]))
    #expect(presented.snapshot.transactions.map(\.id) == ["a"])
    #expect(presented.hidden.map(\.id) == ["b"])
    #expect(LedgerAnalytics(snapshot: presented.snapshot).month(containing: day).expenses == 10)
}

@Test func splitTransactionsCountInEachOfTheirCategories() {
    let costco = row("c", "card", -150, "COSTCO", category: "Shopping")
    let ledger = LedgerSnapshot(accounts: [account("card", .credit)], transactions: [costco])
    let lines = [SplitLine(category: "Groceries", amount: -110), SplitLine(category: "Household", amount: -40, note: "paper towels")]
    let presented = ledger.presented(with: LedgerOverlay(splits: [key(costco): lines])).snapshot
    #expect(presented.transactions.map(\.category) == ["Groceries", "Household"])
    #expect(presented.transactions.allSatisfy { $0.splitParentID == "c" && $0.ledgerKey == key(costco) })
    #expect(presented.transactions[1].note == "paper towels")
    let spending = LedgerAnalytics(snapshot: presented).month(containing: day).spending
    #expect(Set(spending.map(\.category)) == ["Groceries", "Household"])

    // Lines that no longer add up, after the bank corrected the amount, leave the transaction whole.
    let broken = [SplitLine(category: "Groceries", amount: -100), SplitLine(category: "Household", amount: -40)]
    #expect(!SplitLine.isValid(broken, total: -150))
    #expect(!SplitLine.isValid([SplitLine(category: "Groceries", amount: -150)], total: -150))
    #expect(ledger.presented(with: LedgerOverlay(splits: [key(costco): broken])).snapshot.transactions.map(\.id) == ["c"])
}

@Test func transfersNeedEvidenceBeforeTheyApplyOnTheirOwn() {
    let accounts = [account("checking"), account("savings", .savings), account("card", .credit), account("euro", currency: "EUR")]
    let toSavings = row("s-out", "checking", -500, "ONLINE TRANSFER TO SAV 1234", days: 0)
    let intoSavings = row("s-in", "savings", 500, "Deposit", days: 1)
    let cardPayment = row("p-out", "checking", -320.15, "CHASE CREDIT CRD EPAY", days: 2)
    let onCard = row("p-in", "card", 320.15, "Thank you", days: 3)
    // Same size and close dates, but nothing says it's a transfer.
    let rent = row("r-out", "checking", -75, "Venue deposit", days: 5)
    let refund = row("r-in", "savings", 75, "Interest", days: 6)
    let tooLate = row("late-in", "savings", 40, "Transfer", days: 20)
    let tooLateOut = row("late-out", "checking", -40, "Transfer", days: 10)
    let euros = row("e-in", "euro", 60, "Transfer", days: 7)
    let dollars = row("d-out", "checking", -60, "Transfer", days: 7)
    let pending = row("pend", "savings", 320.15, "Transfer", days: 2, pending: true)
    let rows = [toSavings, intoSavings, cardPayment, onCard, rent, refund, tooLate, tooLateOut, euros, dollars, pending]

    let matches = TransferMatcher.matches(rows, accounts: accounts)
    #expect(Set(matches.filter(\.isClear).map(\.pair)) == [TransferPair(outflow: key(toSavings), inflow: key(intoSavings)),
                                                          TransferPair(outflow: key(cardPayment), inflow: key(onCard))])
    #expect(matches.filter { !$0.isClear }.map(\.pair) == [TransferPair(outflow: key(rent), inflow: key(refund))])

    let ledger = LedgerSnapshot(accounts: accounts, transactions: rows)
    var overlay = LedgerOverlay()
    var presented = ledger.presented(with: overlay)
    let byID = Dictionary(uniqueKeysWithValues: presented.snapshot.transactions.map { ($0.id, $0) })
    #expect(byID["s-out"]?.category == "Transfer")
    #expect(byID["s-in"]?.transferPeer == key(toSavings))
    #expect(byID["p-in"]?.category == "Transfer")
    #expect(byID["r-out"]?.category == "Other")
    #expect(presented.suggestedTransfers == [TransferPair(outflow: key(rent), inflow: key(refund))])

    // Confirming a suggestion links it; rejecting one stops it coming back.
    overlay.linkedTransfers = [TransferPair(outflow: key(rent), inflow: key(refund))]
    presented = ledger.presented(with: overlay)
    #expect(presented.snapshot.transactions.first { $0.id == "r-in" }?.category == "Transfer")
    #expect(presented.suggestedTransfers.isEmpty)
    overlay.linkedTransfers = []
    overlay.rejectedTransfers = [TransferPair(outflow: key(rent), inflow: key(refund)), TransferPair(outflow: key(toSavings), inflow: key(intoSavings))]
    presented = ledger.presented(with: overlay)
    #expect(presented.suggestedTransfers.isEmpty)
    #expect(presented.snapshot.transactions.first { $0.id == "s-out" }?.category == "Other")

    // A category the person chose keeps the row out of automatic matching.
    overlay.rejectedTransfers = []
    overlay.edits[key(toSavings)] = TransactionEdit(category: "Rent")
    presented = ledger.presented(with: overlay)
    #expect(presented.snapshot.transactions.first { $0.id == "s-out" }?.category == "Rent")
    #expect(presented.snapshot.transactions.first { $0.id == "s-in" }?.category == "Other")
}

@Test func aSideWithTwoPossiblePartnersIsOnlySuggested() {
    let accounts = [account("checking"), account("savings", .savings), account("brokerage", .investment)]
    let out = row("out", "checking", -200, "Transfer")
    let first = row("in-1", "savings", 200, "Transfer", days: 1)
    let second = row("in-2", "brokerage", 200, "Transfer", days: 1)
    let matches = TransferMatcher.matches([out, first, second], accounts: accounts)
    #expect(matches.count == 1)
    #expect(matches.allSatisfy { !$0.isClear })
}

@Test func rulesMatchTheWayStatementsVary() {
    let rule = CategoryRule(pattern: "Café Nero", match: .startsWith, direction: .outflow, minimum: 2, maximum: 20, category: "Dining")
    #expect(rule.matches(row("1", "a", -4.5, "CAFE NERO #4471 LONDON")))
    #expect(!rule.matches(row("2", "a", 4.5, "CAFE NERO #4471 LONDON")))
    #expect(!rule.matches(row("3", "a", -45, "CAFE NERO #4471 LONDON")))
    #expect(!rule.matches(row("4", "a", -4.5, "PRET CAFE NERO")))
    #expect(!CategoryRule(pattern: " - ", category: "Dining").matches(row("5", "a", -1, "anything")))
    #expect(CategoryRule(pattern: "pret a manger", match: .exactly, category: "Dining").matches(row("6", "a", -1, "PRET-A-MANGER")))
}

@Test func renamedAccountsKeepTheirIdentity() {
    let ledger = LedgerSnapshot(accounts: [account("acct-1")], transactions: [row("x", "acct-1", -1)])
    let shown = ledger.presented(with: LedgerOverlay(accountNames: ["acct-1": "Joint checking"])).snapshot
    #expect(shown.accounts.map(\.name) == ["Joint checking"])
    #expect(shown.accounts.map(\.id) == ["acct-1"])
}
