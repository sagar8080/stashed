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

@Test func privateMerchantAndLocalCategorySettingsSurviveReopenAndRejectCorruption() throws {
    let fixture = try HistoryFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let row = F.row("purchase", -10, "Example Store", category: "Unclassified purchases")
    try store.merge(.init(accounts: [F.account(balance: 90, days: 1)], transactions: [row]))
    let pristine = try store.overlay()
    #expect(pristine.privateMerchants.isEmpty && pristine.localCategories.isEmpty)
    let merchants: Set<String> = [MerchantName.key(row.merchant)]
    let local = [TransactionKey(row): LocalSpendingCategory(row: row, category: "Books", engine: "fixture")]
    let savedIDs = try store.setPrivateMerchants(merchants)
    try store.setLocalCategories(local)
    let reopened = try LedgerStore(url: fixture.folder.appendingPathComponent("ledger.sqlite"), key: Data(repeating: 9, count: 32))
    let saved = try reopened.overlay()
    #expect(saved.privateMerchants == merchants)
    #expect(saved.privateMerchantIDs == savedIDs)
    let identity = try #require(saved.privateMerchantIDs[MerchantName.key(row.merchant)])
    #expect(try store.overlay().privateMerchantIDs == saved.privateMerchantIDs)
    try reopened.setPrivateMerchants(merchants.union(["another store"]))
    let expanded = try reopened.overlay()
    #expect(expanded.privateMerchantIDs[MerchantName.key(row.merchant)] == identity)
    #expect(Set(expanded.privateMerchantIDs.values).count == 2)
    let setting = LedgerEdits.privateMerchantSetting
    let good = try #require(try reopened.setting(setting))
    try reopened.setSetting(JSONEncoder().encode(["a": identity, "b": identity]), for: setting)
    #expect(throws: LedgerStoreError.corruptLedger) { try reopened.overlay() }
    try reopened.setSetting(good, for: setting)
    #expect(saved.localCategories == local)
    #expect(try reopened.snapshot().transactions == [row])

    for name in [LedgerEdits.privateMerchantSetting, LedgerEdits.localCategorySetting] {
        let original = try #require(try reopened.setting(name))
        try reopened.setSetting(Data("null".utf8), for: name)
        #expect(throws: LedgerStoreError.corruptLedger) { try reopened.overlay() }
        try reopened.setSetting(original, for: name)
    }
    try reopened.setPrivateMerchants([])
    try reopened.setLocalCategories([:])
    #expect(try reopened.overlay() == pristine)
}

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

@Test func batchedEditsMatchTheStoredOverlayAndRollbackTogether() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    let cafe = key("cafe"), market = key("costco")
    let pair = TransferPair(outflow: key("out"), inflow: key("in", "savings"))
    try store.setTransfer(pair, linked: true)
    try store.setEdit(.init(category: "Food"), for: market)
    let initial = try store.overlay()
    #expect(throws: LedgerStoreError.invalidReference) {
        try store.setEdits([cafe: .init(isHidden: true), market: .init(), key("missing"): .init(note: "invalid")], unlinking: pair)
    }
    #expect(try store.overlay() == initial)
    let changes = [cafe: TransactionEdit(category: "  Coffee ", note: " Lunch\n"),
                   market: TransactionEdit(category: "   "), pair.outflow: TransactionEdit(category: "Utilities")]
    let result = try store.setEdits(changes, unlinking: pair)
    #expect(result[cafe] == TransactionEdit(category: "Coffee", note: "Lunch"))
    #expect(result[market]?.isEmpty == true)
    var expected = initial
    expected.linkedTransfers.remove(pair)
    for (key, edit) in result { expected.edits[key] = edit.isEmpty ? nil : edit }
    #expect(try store.overlay() == expected)

    // A stale unlink fails after the other changes. Neither edit may escape.
    #expect(throws: LedgerStoreError.invalidTransfer) {
        try store.setEdits([cafe: .init(), pair.outflow: .init(note: "stale")], unlinking: pair)
    }
    #expect(try store.overlay() == expected)
}

@Test func bulkEditsKeepStoredSplitIdentitiesAndPurposeOverrides() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    let market = key("costco")
    try store.setSplit([.init(category: "Groceries", amount: -120), .init(category: "Books", amount: -30)], for: market)
    let split = try #require(try store.overlay().splits[market])
    let id = try #require(split.last?.identity)
    try store.setEconomicKind(.expense, for: market, splitID: id)
    try store.setEdits([market: .init(note: "Parent note"), key("cafe"): .init(isHidden: true)])
    let after = try store.overlay()
    #expect(after.splits[market] == split)
    #expect(after.evidence.overrides[key(id)] == .expense)
}

@Test func confirmingATransferReleasesAnyEarlierPairOfEitherSide() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    try store.addTransaction(F.row("replacement", -200))
    let first = TransferPair(outflow: key("out"), inflow: key("in", "savings"))
    let second = TransferPair(outflow: key("replacement"), inflow: key("in", "savings"))
    try store.setTransfer(first, linked: true)
    try store.setTransfer(second, linked: true)
    #expect(try store.overlay().linkedTransfers == [second])
    try store.setTransfer(second, linked: nil)
    #expect(try store.overlay().linkedTransfers.isEmpty)
    #expect(throws: LedgerStoreError.invalidTransfer) { try store.setTransfer(TransferPair(outflow: key("out"), inflow: key("cafe")), linked: true) }
}

@Test func confirmingAnInvalidTransferCannotReleaseAGoodDecision() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    var foreign = F.account("foreign", balance: 200, days: 1)
    foreign.currency = "EUR"
    let fraction = Decimal(1) / 1000
    try store.merge(.init(accounts: [foreign], transactions: [
        F.row("euro", 200, account: foreign.id), F.row("hold", -200, pending: true),
        F.row("fraction", -fraction), F.row("fraction", fraction, account: "savings"),
        F.row("masked", -200), F.row("split", -200), F.row("edited", -200)
    ]))
    try store.setEdit(.init(isHidden: true), for: key("masked"))
    try store.setSplit([.init(category: "Books", amount: -70), .init(category: "Food", amount: -130)], for: key("split"))
    try store.setEconomicKind(.expense, for: key("edited"))
    let confirmed = TransferPair(outflow: key("out"), inflow: key("in", "savings"))
    try store.setTransfer(confirmed, linked: true)
    let invalid: [TransferPair] = [
        .init(outflow: key("cafe"), inflow: confirmed.inflow),
        .init(outflow: confirmed.outflow, inflow: key("euro", "foreign")),
        .init(outflow: confirmed.inflow, inflow: confirmed.outflow),
        .init(outflow: key("fraction"), inflow: key("fraction", "savings")),
        .init(outflow: key("hold"), inflow: confirmed.inflow),
        .init(outflow: key("masked"), inflow: confirmed.inflow),
        .init(outflow: key("split"), inflow: confirmed.inflow),
        .init(outflow: key("edited"), inflow: confirmed.inflow)
    ]
    for pair in invalid {
        #expect(throws: LedgerStoreError.invalidTransfer) { try store.setTransfer(pair, linked: true) }
    }
    #expect(try store.overlay().linkedTransfers == [confirmed])
    try store.setTransfer(invalid[0], linked: false)
    #expect(try store.overlay().rejectedTransfers == [invalid[0]])
    try store.setTransfer(invalid[0], linked: nil)
    #expect(try store.overlay().rejectedTransfers.isEmpty)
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

@Test func aCorrectedAccountTypeSurvivesLaterSyncs() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    try store.setAccountKind(.investment, for: "savings")
    // The bank still reports it as savings.
    try store.merge(LedgerSnapshot(accounts: [F.account("savings", balance: 510, days: 3, kind: .savings)]))
    let shown = try store.snapshot().presented(with: try store.overlay()).snapshot
    #expect(shown.accounts.first { $0.id == "savings" }?.kind == .investment)
    #expect(try store.snapshot().accounts.first { $0.id == "savings" }?.kind == .savings)
    // Choosing the reported type again leaves nothing to keep.
    try store.setAccountKind(.savings, for: "savings")
    #expect(try store.overlay().accountKinds.isEmpty)
    #expect(throws: LedgerStoreError.invalidReference) { try store.setAccountKind(.loan, for: "nowhere") }
}

@Test func categoryGroupsAndAccountDigitsSurviveAReloadAndFollowARename() throws {
    let fixture = try seeded()
    defer { fixture.remove() }
    let store = fixture.store
    try store.addCategory("Climbing")
    try store.setGroup("Health", of: "Climbing")
    try store.setAccountSuffix(" 4411 ", for: "checking")
    #expect(try store.overlay().group(of: "climbing") == "Health")
    #expect(try store.overlay().accountSuffixes == ["checking": "4411"])
    try store.renameCategory("Climbing", to: "Bouldering")
    #expect(try store.overlay().categoryGroups == ["bouldering": "Health"])
    try store.setGroup(nil, of: "Bouldering")
    try store.setAccountSuffix(nil, for: "checking")
    try store.removeCategory("Bouldering")
    let overlay = try store.overlay()
    #expect(overlay.categoryGroups.isEmpty && overlay.accountSuffixes.isEmpty && !overlay.customCategories.contains("Bouldering"))
}

@Test func mergingAnAccountKeepsSharedRowsOnceAndCarriesEditsBalancesAndHistory() throws {
    let fixture = try HistoryFixture()
    defer { fixture.remove() }
    let store = fixture.store
    // The connected account, then a statement of the same real account under its own descriptions.
    try store.merge(LedgerSnapshot(accounts: [F.account("bank", balance: 900, days: 9)],
        transactions: [F.row("b1", -24.5, "NORTH BOOKS SEATTLE WA", account: "bank", days: 3), F.row("b2", -7.5, "JUNIPER CAFE #32", account: "bank", days: 5)],
        balances: [AccountBalance(accountID: "bank", date: F.date(9), amount: 900)]), source: ImportSource(.sync, label: "Bank sync"))
    let statement = try store.merge(LedgerSnapshot(accounts: [F.account("stmt", balance: 950, days: 6), F.account("savings", balance: 0, days: 0, kind: .savings)],
        transactions: [F.row("s1", -24.5, "North Books", account: "stmt", days: 3), F.row("s2", -7.5, "Juniper Cafe", account: "stmt", days: 5),
                       F.row("s3", -35, "City Transit", account: "stmt", days: 1), F.row("s4", -50, "Transfer out", account: "stmt", days: 2),
                       F.row("in", 50, "Transfer in", account: "savings", days: 2)],
        balances: [AccountBalance(accountID: "stmt", date: F.date(6), amount: 950)]), source: ImportSource(.statement, label: "november.csv"))!
    try store.setEdit(TransactionEdit(category: "Books"), for: key("s1", "stmt"))
    try store.setEdit(TransactionEdit(note: "bus pass"), for: key("s3", "stmt"))
    try store.setTransfer(TransferPair(outflow: key("s4", "stmt"), inflow: key("in", "savings")), linked: true)
    try store.setAccountSuffix("4411", for: "stmt")
    try store.saveRules([CategoryRule(pattern: "transit", accountID: "stmt", category: "Public Transit")])

    // A setting that names transactions is rewritten in the same write, and one that fails to be stops the merge.
    try store.setSetting(Data("before".utf8), for: "fixture.keys")
    #expect(throws: LedgerStoreError.corruptLedger) {
        try store.mergeAccount("stmt", into: "bank", following: "fixture.keys") { _, _ in throw LedgerStoreError.corruptLedger }
    }
    #expect(try store.snapshot().accounts.contains { $0.id == "stmt" })
    var moves: [TransactionKey: TransactionKey] = [:]
    let summary = try store.mergeAccount("stmt", into: "bank", following: "fixture.keys") { data, found in
        moves = found
        return data + Data(" after".utf8)
    }
    #expect(summary == MergeSummary(moved: 2, shared: 2))
    #expect(try store.setting("fixture.keys") == Data("before after".utf8))
    #expect(moves.count == 4 && moves[key("s3", "stmt")] == key("s3", "bank") && moves[key("s4", "stmt")] == key("s4", "bank"))
    #expect(Set(moves.values.map(\.transactionID)) == ["b1", "b2", "s3", "s4"])
    let ledger = try store.snapshot(), overlay = try store.overlay()
    #expect(ledger.accounts.map(\.id) == ["bank", "savings"])
    #expect(Set(ledger.transactions.filter { $0.accountID == "bank" }.map(\.id)) == ["b1", "b2", "s3", "s4"])
    #expect(ledger.accounts.first?.balance == 900)
    #expect(ledger.balances.filter { $0.accountID == "bank" }.map(\.amount) == [950, 900])
    #expect(overlay.edits[key("b1", "bank")]?.category == "Books" && overlay.edits[key("s3", "bank")]?.note == "bus pass")
    #expect(overlay.linkedTransfers == [TransferPair(outflow: key("s4", "bank"), inflow: key("in", "savings"))])
    #expect(overlay.accountSuffixes == ["bank": "4411"] && overlay.rules.first?.accountID == "bank")
    // Undoing the statement now removes only what it alone brought to the kept account.
    #expect(try store.undoImport(statement).removedTransactions == 3)
    #expect(Set(try store.snapshot().transactions.map(\.id)) == ["b1", "b2"])
    #expect(throws: LedgerStoreError.invalidReference) { try store.mergeAccount("bank", into: "bank") }
}

@Test func refreshedCategoriesReachTheLedgerAndItsImportHistoryAndHiddenCategoriesPersist() throws {
    let fixture = try HistoryFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let first = try store.merge(LedgerSnapshot(accounts: [F.account(balance: 100, days: 0)], transactions: [
        F.row("coffee", -5, "STARBUCKS STORE 0412", category: "Dining"), F.row("zelle", 40, "ZELLE FROM ALEX", category: "Income"),
        F.row("pay", 3200, "HARBOR PAYROLL", category: "Income"), F.row("bank", -9, "STARBUCKS", category: "Food & Drink"),
        F.row("xfer", -100, "MOVE TO VAULT", category: "Transfer"), F.row("shop", -20, "CORNER STORE", category: "Shopping")]))
    let second = try store.merge(LedgerSnapshot(accounts: [F.account(balance: 100, days: 0)],
                                                transactions: [F.row("coffee", -5, "STARBUCKS STORE 0412", category: "Dining")]))!
    let changes = CategoryRefresh.changes(in: try store.snapshot().transactions)
    #expect(Dictionary(uniqueKeysWithValues: changes.map { ($0.key.transactionID, $0.to) }) == ["coffee": "Coffee", "zelle": "Uncategorized", "pay": "Paycheck"])
    #expect(CategoryRefresh.summary(changes).count == 3)
    try store.recategorize(changes)
    _ = try store.undoImport(second)
    #expect(try store.snapshot().transactions.first { $0.id == "coffee" }?.category == "Coffee")
    #expect(CategoryRefresh.changes(in: try store.snapshot().transactions).isEmpty)
    _ = first

    try store.setHidden(true, category: "Bars")
    #expect(try store.overlay().hiddenCategories == ["bars": "Bars"])
    #expect(!(try store.overlay().visibleCategoryNames(in: LedgerSnapshot()).contains("Bars")))
    #expect(throws: LedgerStoreError.invalidCategory) { try store.setHidden(true, category: "Transfer") }
    try store.setHidden(false, category: "bars")
    #expect(try store.overlay().hiddenCategories.isEmpty)
}

@Test func documentGroupPreservesExistingEvidenceAndRollsBackInvalidCoverage() throws {
    let f = try seeded()
    defer { f.remove() }
    let snapshot = try f.store.snapshot()
    let group = UUID()
    let item = StatementEvidence(digest: "first", snapshot: snapshot,
        intervals: [.init(accountID: "checking", firstDay: F.date(-1), lastDay: F.date(0))], suffixes: ["checking": "0101"])
    let invalid = StatementEvidence(digest: "second", snapshot: snapshot,
        intervals: [.init(accountID: "checking", firstDay: F.date(2), lastDay: F.date(0))])
    #expect(throws: (any Error).self) { try f.store.importDocuments([item, invalid], group: group) }
    #expect(try f.store.documentDigests().isEmpty)
    #expect(try f.store.importDocuments([item, item], group: group) == 1)
    #expect(try f.store.overlay().accountSuffixes == item.suffixes)
    #expect(try f.store.overlay().evidence.intervals == item.intervals)
    try f.store.setSplit([.init(category: "Fees", amount: -1), .init(category: "Transfer", amount: -149)], for: key("costco"))
    let lines = try #require(f.store.overlay().splits[key("costco")])
    let id = try #require(lines[0].identity)
    try f.store.setEconomicKind(.expense, for: key("costco"), splitID: id)
    try f.store.setSplit(Array(lines.reversed()), for: key("costco"))
    try f.store.undoDocuments(group)
    let overlay = try f.store.overlay()
    #expect(overlay.accountSuffixes.isEmpty)
    #expect(overlay.evidence.intervals.isEmpty)
    #expect(overlay.evidence.overrides[key(id)] == .expense)
    #expect(overlay.splits[key("costco")]?.last?.identity == id)
    #expect(try f.store.snapshot() == snapshot)
}

@Test func splitPrecisionComesFromTheStoredAccountAndFailedWritesPreserveOverrides() throws {
    let f = try seeded()
    defer { f.remove() }
    let store = f.store
    let original = key("costco")
    try store.setSplit([.init(category: "Books", amount: -149), .init(category: "Food", amount: -1)], for: original)
    let first = try #require(try store.overlay().splits[original]?.first?.identity)
    try store.setEconomicKind(.expense, for: original, splitID: first)
    let before = try store.overlay()
    let fraction = Decimal(1) / 1000
    let parts = [SplitLine(category: "Books", amount: -150 + fraction), SplitLine(category: "Food", amount: -fraction)]
    #expect(throws: LedgerStoreError.invalidSplit) { try store.setSplit(parts, for: original) }
    #expect(try store.overlay() == before)

    var account = F.account("foreign", balance: 175, days: 0)
    account.currency = "KWD"
    let row = F.row("kwd", -150, account: account.id)
    try store.merge(.init(accounts: [account], transactions: [row]))
    try store.setSplit(parts, for: row.ledgerKey)
    #expect(try store.overlay().splits[row.ledgerKey]?.map(\.amount) == parts.map(\.amount))
}

@Test func invalidManualAmountsNeverEnterHistoryOrOverwriteAValidRow() throws {
    let f = try seeded()
    defer { f.remove() }
    let store = f.store
    let fraction = Decimal(1) / 1000
    let manual = ImportSource(.manual, label: "Fixture")
    let before = try store.imports()
    #expect(throws: LedgerStoreError.invalidAmount) {
        try store.merge(.init(accounts: [F.account("bad", balance: fraction, days: 0)]), source: manual)
    }
    #expect(throws: LedgerStoreError.invalidAmount) {
        try store.merge(.init(balances: [.init(accountID: "checking", date: F.date(1), amount: fraction)]), source: manual)
    }
    let invalid = F.row("manual", -fraction)
    #expect(throws: LedgerStoreError.invalidAmount) { try store.addTransaction(invalid) }
    #expect(try store.imports() == before)
    var corrected = invalid
    corrected.amount = Decimal(-1) / 100
    try store.addTransaction(corrected)
    #expect(throws: LedgerStoreError.invalidAmount) { try store.updateManualTransaction(invalid) }
    #expect(try store.snapshot().transactions.contains(corrected))
}

@Test func reviewedDocumentsCannotBypassTheDraftCurrencyOrAmountPrecision() throws {
    let f = try HistoryFixture()
    defer { f.remove() }
    let store = f.store
    let fraction = Decimal(-1) / 1000
    let account = F.account(balance: 50, days: 1)
    let source = StatementDraft(digest: "review", kind: .checking, institution: account.institution, suffix: nil,
        currency: "USD", start: nil, end: account.asOf, opening: nil, closing: 50,
        rows: [.init(date: F.date(0), merchant: "Store", amount: fraction, category: "Books")])
    _ = try store.importDocuments([], group: UUID(), drafts: [source])
    var lines = source.rows
    lines[0].amount = fraction * 2
    #expect(throws: LedgerStoreError.invalidAmount) { try store.saveDraftRows(lines, digest: source.id) }
    func post(_ target: FinancialAccount, _ amount: Decimal) throws -> Int {
        let snapshot = LedgerSnapshot(accounts: [target], transactions: [F.row("review", amount)])
        return try store.importDocuments([.init(digest: source.id, snapshot: snapshot)], group: UUID(), resolving: source.id)
    }
    #expect(throws: LedgerStoreError.invalidReference) { try post(account, fraction) }
    var substituted = account
    substituted.currency = "KWD"
    #expect(throws: LedgerStoreError.invalidReference) { try post(substituted, fraction) }
    substituted = account
    substituted.balance = 51
    #expect(throws: LedgerStoreError.invalidReference) { try post(substituted, -1) }
    #expect(try store.statementDrafts() == [source])
    #expect(try store.snapshot() == LedgerSnapshot())
    lines[0].amount = -1
    try store.saveDraftRows(lines, digest: source.id)
    #expect(try post(account, -1) == 1)
    #expect(try store.statementDrafts().isEmpty)
}
