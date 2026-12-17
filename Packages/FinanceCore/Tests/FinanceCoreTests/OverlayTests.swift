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

@Test func explicitCardPaymentExplainsOnlyAnUnassignedBankCredit() {
    let payment = row("payment", "bank", -500, "Issuer", category: "Credit Card Payment")
    let credit = row("receipt", "card", 500, "ACH CREDIT", category: "Uncategorized", days: 1)
    let purchase = row("purchase", "card", -90, "Books", category: "Books")
    for kind in [AccountKind.checking, .savings] {
        let ledger = LedgerSnapshot(accounts: [account("bank", kind), account("card", .credit)],
                                    transactions: [credit, purchase, payment])
        let journal = EconomicLedger(snapshot: ledger)
        let report = journal.report(.init(currency: "USD", through: day.addingTimeInterval(172800)))
        #expect(report.routes.count == 1)
        #expect(report.routes.first?.kind == .cardPayment)
        #expect(report.routes.first?.resolution == .paired)
        #expect(report.missingPeers.isEmpty)
        #expect(report.grossMovement == 500)
        #expect(report.flow.netIncome == 0)
        #expect(report.flow.netSpending == 90)
        #expect(report.flow.refunds == 0)
        #expect(report.flow.netSavings == -90)
        #expect(journal.presented.suggestedTransfers.isEmpty)
    }
}

@Test func matchingCardAmountsDoNotOverruleRefundsOrUserDecisions() {
    let accounts = [account("bank"), account("card", .credit)]
    let payment = row("payment", "bank", -500, "Issuer", category: "Credit Card Payment")
    let credit = row("receipt", "card", 500, "ACH CREDIT", category: "Uncategorized")
    let pair = TransferPair(outflow: key(payment), inflow: key(credit))
    let snapshot = LedgerSnapshot(accounts: accounts, transactions: [payment, credit])
    for other in [
        row("refund", "card", 500, "ACH CREDIT", category: "Refunds"),
        row("declared", "card", 500, "ACH CREDIT", category: "Card credit"),
        row("merchant", "card", 500, "Bookshop", category: "Uncategorized"),
        row("reward", "card", 500, "ACH CREDIT REWARDS", category: "Uncategorized"),
        row("return", "card", 500, "ACH CREDIT REFUND", category: "Uncategorized")
    ] {
        let journal = EconomicLedger(snapshot: .init(accounts: accounts, transactions: [payment, other]))
        #expect(journal.events.count == 2)
        #expect(journal.report(.init(currency: "USD", through: day)).flow.refunds == 500)
    }
    for other in [
        row("debit", "bank", -500, "Transfer", category: "Transfer"),
        row("purchase", "bank", -500, "Bookshop", category: "Books"),
        row("fee", "bank", -500, "Returned payment fee", category: "Credit Card Payment")
    ] {
        let ledger = LedgerSnapshot(accounts: accounts, transactions: [other, credit])
        #expect(ledger.presented(with: .init()).snapshot.transactions.allSatisfy { $0.transferPeer == nil })
    }
    var corrected = LedgerOverlay()
    corrected.evidence.overrides[key(payment)] = .savings
    for edits in [
        corrected, LedgerOverlay(rejectedTransfers: [pair]),
        LedgerOverlay(edits: [key(credit): .init(category: "Refunds")]),
        LedgerOverlay(edits: [key(credit): .init(merchant: "Store refund")]),
        LedgerOverlay(rules: [.init(pattern: "ach credit", category: "Card credit")])
    ] {
        #expect(snapshot.presented(with: edits).snapshot.transactions.allSatisfy { $0.transferPeer == nil })
    }
    var ambiguous = snapshot
    ambiguous.transactions.append(row("another", "bank", -500, "Issuer", category: "Credit Card Payment"))
    #expect(ambiguous.presented(with: .init()).snapshot.transactions.allSatisfy { $0.transferPeer == nil })
}

@Test func indexedRuleCountsMatchIndependentChecksAcrossOverlappingRules() throws {
    let rules = [CategoryRule(pattern: "Cafe", category: "Coffee"),
                 CategoryRule(pattern: "CAFÉ NERO", match: .startsWith, accountID: "a", direction: .outflow,
                              minimum: 2, maximum: 8, category: "Dining"),
                 CategoryRule(pattern: "cafe-nero", match: .exactly, category: "Food"),
                 CategoryRule(pattern: " - ", category: "Other")]
    let rows = [row("1", "a", -5, "CAFE NERO"), row("2", "a", 6, "CAFE NERO"),
                row("3", "b", -4, "CAFE NERO"), row("4", "a", -14, "Café Nero #22")]
    let ledger = LedgerSnapshot(accounts: [account("a"), account("b")], transactions: rows)
    let edits = LedgerOverlay(rules: rules)
    let counts = try edits.ruleMatchCounts(in: ledger)
    #expect(counts == [4, 1, 3, 0])
    #expect(counts == rules.map { rule in rows.count(where: rule.matches) })
    #expect(ledger.presented(with: edits).snapshot.transactions.allSatisfy { $0.category == "Coffee" })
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

@Test func privateMerchantMasksOriginalAndEditedNamesAndNotesAcrossBothPresentations() {
    let purchase = row("buy", "card", -4, "SQ *JUNIPER COFFEE #0423 OAKLAND CA")
    let split = row("split", "card", -24, "Juniper Coffee")
    let hidden = row("hidden", "card", -99, "JUNIPER COFFEE")
    let pending = row("hold", "bank", -6, "Juniper Coffee", pending: true)
    let publicRow = row("public", "bank", -7, "Juniper Market", category: "Groceries")
    let snapshot = LedgerSnapshot(accounts: [account("card", .credit), account("bank")],
                                  transactions: [purchase, split, hidden, pending, publicRow])
    var overlay = LedgerOverlay(edits: [
        key(purchase): .init(note: "Edited purchase note"),
        key(split): .init(merchant: "Edited merchant", note: "Parent note"),
        key(hidden): .init(merchant: "Hidden merchant", note: "Hidden note", isHidden: true),
        key(pending): .init(note: "Hold note"),
        key(publicRow): .init(note: "Keep this note")
    ], rules: [.init(pattern: "juniper coffee", category: "Coffee", merchant: "Rule merchant")],
       splits: [key(split): [.init(category: "Gifts", amount: -20, note: "Split note"), .init(category: "Coffee", amount: -4)]])
    let unmasked = EconomicLedger(snapshot: snapshot, overlay: overlay)
    #expect(unmasked.presented.snapshot.transactions.first?.merchant == "Rule merchant")
    #expect(unmasked.presented.snapshot.transactions.filter { $0.ledgerKey == key(split) }.compactMap(\.note) == ["Split note", "Parent note"])
    let merchant = MerchantName.key(purchase.merchant)
    #expect(merchant == MerchantName.key(split.merchant))
    overlay.privateMerchants = [merchant]
    let journal = EconomicLedger(snapshot: snapshot, overlay: overlay)
    for view in [snapshot.presented(with: overlay), journal.presented] {
        let masked = (view.snapshot.transactions + view.hidden).filter { $0.ledgerKey != key(publicRow) }
        #expect(masked.count == 5)
        #expect(masked.allSatisfy { $0.merchant == LedgerOverlay.privateLabel && $0.note == nil })
        #expect(view.hidden.map(\.id) == [hidden.id])
        #expect(masked.filter(\.isPending).map(\.id) == [pending.id])
        #expect(masked.filter { $0.ledgerKey == key(split) }.map(\.category) == ["Gifts", "Coffee"])
        #expect(masked.first { $0.id == purchase.id }?.category == "Coffee")
        let untouched = view.snapshot.transactions.first { $0.id == publicRow.id }
        #expect(untouched?.merchant == publicRow.merchant && untouched?.note == "Keep this note")
    }
    let evidence = journal.events.flatMap(\.observed).filter { $0.ledgerKey != key(publicRow) }
    #expect(evidence.count == 3 && evidence.allSatisfy { $0.merchant == LedgerOverlay.privateLabel && $0.note == nil })
    #expect(journal.events.flatMap(\.postings) == unmasked.events.flatMap(\.postings))
    let scope = ReportScope(currency: "USD", through: day)
    #expect(journal.report(scope).flow.netSpending == 35)
    #expect(journal.report(scope).flow.netSavings == unmasked.report(scope).flow.netSavings)

    overlay.privateMerchants.remove(merchant)
    let restored = EconomicLedger(snapshot: snapshot, overlay: overlay)
    #expect(restored.presented == unmasked.presented)
    #expect(restored.events == unmasked.events)
    #expect(snapshot.transactions.first == purchase)
}

@Test func maskedSchedulesKeepDistinctLocalIdentitiesOutsideExports() throws {
    let rows = [-14, -7, 0].flatMap { offset in
        [row("a\(offset)", "card", -10, offset == -7 ? "SQ *JUNIPER COFFEE #0423 OAKLAND CA" : "Juniper Coffee", days: Double(offset)),
         row("b\(offset)", "card", -20, "Juniper Market", days: Double(offset))]
    }
    let snapshot = LedgerSnapshot(accounts: [account("card", .credit)], transactions: rows)
    var overlay = LedgerOverlay()
    overlay.privateMerchants = ["juniper coffee", "juniper market"]
    let masked = EconomicLedger(snapshot: snapshot, overlay: overlay).presented.snapshot
    let payments = LedgerAnalytics(snapshot: masked).recurring(asOf: day)
    #expect(payments.map(\.amount).sorted() == [10, 20])
    #expect(Set(payments.map(\.id)).count == 2)
    for payment in payments {
        #expect(payment.merchant == LedgerOverlay.privateLabel)
        #expect(!payment.merchantKey.lowercased().contains("juniper"))
        let matches = masked.transactions.filter { $0.merchantMatchKey == payment.merchantKey }
        #expect(matches.count == 3 && matches.allSatisfy { $0.amount == -payment.amount })
    }
    let data = try JSONEncoder().encode(masked)
    let text = String(decoding: data, as: UTF8.self)
    #expect(!text.lowercased().contains("juniper"))
    #expect(overlay.privateMerchantIDs.values.allSatisfy { !text.contains($0.uuidString) })
    let exported = try JSONDecoder().decode(LedgerSnapshot.self, from: data)
    #expect(Set(exported.transactions.map(\.merchantMatchKey)).count == rows.count)
}

@Test func maskingTransferEvidenceDoesNotReclassifySavingsAsSpending() {
    let debit = row("out", "bank", -300, "Transfer to HYSA")
    let credit = row("in", "savings", 300, "Deposit")
    let snapshot = LedgerSnapshot(accounts: [account("bank"), account("savings", .savings)], transactions: [debit, credit])
    var overlay = LedgerOverlay(edits: [key(debit): .init(note: "Private destination")])
    overlay.privateMerchants = [MerchantName.key(debit.merchant)]
    let report = EconomicLedger(snapshot: snapshot, overlay: overlay).report(.init(currency: "USD", through: day))
    #expect(report.routes.count == 1 && report.routes.first?.kind == .savings)
    #expect(report.routes.first?.resolution == .paired)
    let evidence = report.routes.first?.observed
    #expect(evidence?.first?.merchant == LedgerOverlay.privateLabel && evidence?.first?.note == nil)
    #expect(evidence?.last?.merchant == credit.merchant)
    #expect(report.grossMovement == 300 && report.cashChange == 0)
    #expect(report.flow.netIncome == 0 && report.flow.netSpending == 0)
}

@Test func localSpendingLabelsYieldToUserChoicesAndLeaveAccountingIntact() {
    let purchase = row("buy", "card", -15, "Example Outlet", category: "Unclassified purchases")
    let snapshot = LedgerSnapshot(accounts: [account("card", .credit)], transactions: [purchase])
    let original = EconomicLedger(snapshot: snapshot)
    var overlay = LedgerOverlay()
    let suggestion = LocalSpendingCategory(row: purchase, category: "Books", engine: "fixture")
    overlay.localCategories[key(purchase)] = suggestion
    let projected = EconomicLedger(snapshot: snapshot, overlay: overlay)
    #expect(overlay.localCategory(for: purchase) == suggestion)
    #expect(snapshot.presented(with: overlay).snapshot.transactions.first?.category == "Books")
    #expect(projected.presented.snapshot.transactions.first?.category == "Books")
    #expect(projected.events.first?.observed.first?.category == "Books")
    #expect(projected.events.first?.kind == .expense)
    #expect(projected.events.first?.postings == original.events.first?.postings)
    #expect(snapshot.transactions.first?.category == "Unclassified purchases")

    func categories(_ choices: LedgerOverlay) -> [String] {
        EconomicLedger(snapshot: snapshot, overlay: choices).presented.snapshot.transactions.map(\.category)
    }
    var edited = overlay
    edited.edits[key(purchase)] = .init(category: "Other")
    #expect(categories(edited) == ["Other"])
    var ruled = overlay
    ruled.rules = [.init(pattern: "example outlet", category: "Gifts")]
    #expect(categories(ruled) == ["Gifts"])
    var split = overlay
    split.splits[key(purchase)] = [.init(category: "Food", amount: -5), .init(category: "Clothing", amount: -10)]
    #expect(categories(split) == ["Food", "Clothing"])
    var renamed = overlay
    renamed.categoryAliases[SpendingCategory.key(purchase.category)] = "Chosen category"
    #expect(categories(renamed) == ["Chosen category"])
    var corrected = overlay
    corrected.evidence.overrides[key(purchase)] = .cardPayment
    #expect(corrected.localCategory(for: purchase) == nil)
    #expect(EconomicLedger(snapshot: snapshot, overlay: corrected).events.first?.kind == .cardPayment)
    overlay.localCategories.removeAll()
    #expect(categories(overlay) == [purchase.category])
}

@Test func localSpendingLabelExpiresWhenBankEvidenceOrIdentityChanges() {
    let label = "Unclassified purchases"
    let purchase = row("buy", "card", -15, "Example Outlet", category: label)
    var overlay = LedgerOverlay()
    overlay.localCategories[key(purchase)] = .init(row: purchase, category: "Books", engine: "fixture")
    let changes = [
        row("buy", "other", -15, purchase.merchant, category: label),
        row("replacement", "card", -15, purchase.merchant, category: label),
        row("buy", "card", -16, purchase.merchant, category: label),
        row("buy", "card", 15, purchase.merchant, category: label),
        row("buy", "card", -15, purchase.merchant, category: label, days: 1),
        row("buy", "card", -15, purchase.merchant, category: label, pending: true),
        row("buy", "card", -15, "Different Store", category: label),
        row("buy", "card", -15, purchase.merchant, category: "Uncategorized"),
        row("buy", "card", -15, purchase.merchant, category: "Groceries"),
        row("buy", "card", -15, purchase.merchant, category: "Credit Card Payment")
    ]
    for changed in changes {
        #expect(overlay.localCategory(for: changed) == nil)
        let snapshot = LedgerSnapshot(accounts: [account(changed.accountID, .credit)], transactions: [changed])
        #expect(EconomicLedger(snapshot: snapshot, overlay: overlay).presented == EconomicLedger(snapshot: snapshot).presented)
    }
    for forbidden in ["Transfer", "Income", "Credit Card Payment", "Mortgage", "Cash & ATM", "Custom label"] {
        let invalid = LocalSpendingCategory(row: purchase, category: forbidden, engine: "fixture")
        #expect(!invalid.matches(purchase))
    }

    // A newly confirmed card payment supersedes a suggestion even if the
    // original debit's ID, date, amount and imported label have not changed.
    let debit = row("debit", "bank", -15, "Issuer", category: label)
    let credit = row("credit", "card", 15, "ACH Credit", category: "Card credit")
    overlay.localCategories[key(debit)] = .init(row: debit, category: "Books", engine: "fixture")
    overlay.linkedTransfers = [.init(outflow: key(debit), inflow: key(credit))]
    let payment = LedgerSnapshot(accounts: [account("bank"), account("card", .credit)], transactions: [debit, credit])
    let journal = EconomicLedger(snapshot: payment, overlay: overlay)
    #expect(journal.events.count == 1 && journal.events.first?.kind == .cardPayment)
    #expect(journal.presented.snapshot.transactions.allSatisfy { $0.category == "Transfer" && $0.transferPeer != nil })
    #expect(journal.report(.init(currency: "USD", through: day)).flow.netSpending == 0)
}
