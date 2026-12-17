import FinanceCore
import Foundation
import GRDB
import Testing
@testable import FinanceStorage

private let bankLink = "production:synthetic"
private let bankAccount = "plaid:one"
private typealias BankFixture = HistoryFixture

private func change(_ cursor: String, rows: [LedgerTransaction] = [], removed: [TransactionKey] = [],
                    account: String = bankAccount, suffix: String = "1234") -> PlaidDelta {
    let card = BankFixture.account(account, balance: -100, days: 2, kind: .credit)
    return PlaidDelta(snapshot: .init(accounts: [card], transactions: rows),
                      suffixes: [account: suffix], removed: removed, nextCursor: cursor)
}

@Test func plaidIdleCursorCommitsWithoutRepublishingTheLedger() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let first = change("first")
    #expect(try store.applyPlaid(first, linkID: bankLink, expectedCursor: nil))
    #expect(try !store.applyPlaid(first, linkID: bankLink, expectedCursor: nil))
    #expect(try !store.applyPlaid(change("next"), linkID: bankLink, expectedCursor: "first"))
    #expect(try store.plaidCursor(linkID: bankLink) == "next")
    #expect(try store.imports().count == 1)
    let activity = change("last", rows: [BankFixture.row("new", -10, account: bankAccount)])
    #expect(try store.applyPlaid(activity, linkID: bankLink, expectedCursor: "next"))
}

@Test func plaidHistoryEnrichesOnlyExistingRowsAndKeepsIncrementalAuthority() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    func row(_ id: String, _ category: String, _ amount: Decimal = -12) -> LedgerTransaction {
        BankFixture.row(id, amount, "Fixture \(id)", account: bankAccount, category: category)
    }
    let prior = ["a", "b", "c", "d", "e"].map { row($0, "Uncategorized") }
    try store.applyPlaid(change("live", rows: prior), linkID: bankLink, expectedCursor: nil)
    try store.setEdit(.init(category: "Education"), for: TransactionKey(prior[4]))
    let history = change("history", rows: [row("a", "Groceries"), row("b", "Groceries"), row("c", "Groceries"),
                                           row("d", "Dining", -70), row("e", "Shopping"), row("unseen", "Gas")])
    let live = change("next", rows: [row("b", "Books", -10)], removed: [TransactionKey(prior[2])])
    try store.applyPlaid(live, linkID: bankLink, expectedCursor: "live", categoryHistory: history)
    try store.applyPlaid(live, linkID: bankLink, expectedCursor: "live", categoryHistory: history)
    let snapshot = try store.snapshot()
    let presented = snapshot.presented(with: try store.overlay())
    let rows = Dictionary(uniqueKeysWithValues: presented.snapshot.transactions.map { ($0.id, $0) })
    #expect(rows.count == 4)
    #expect(rows["a"]?.category == "Groceries")
    #expect(rows["b"]?.category == "Books" && rows["b"]?.amount == -10)
    #expect(rows["c"] == nil && rows["unseen"] == nil)
    #expect(rows["d"]?.amount == -12 && rows["d"]?.category == "Uncategorized")
    #expect(rows["e"]?.category == "Education")
    #expect(try store.plaidCursor(linkID: bankLink) == "next")
    #expect(try store.imports().count == 2)
    let replayBatch = try #require(try store.imports().first?.id)
    try store.undoImport(replayBatch)
    #expect(try store.snapshot().transactions.sorted { $0.id < $1.id } == prior)
}

@Test func plaidCategoryReplayNeverOverridesIndependentStatementCategoriesOrAmounts() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("card", balance: -50, days: 1, kind: .credit)
    let paper = BankFixture.row("paper", -25, "Local", account: card.id, category: "Dining")
    let unclassified = BankFixture.row("paper2", -15, "Store", account: card.id, category: "Uncategorized")
    let statement = StatementEvidence(digest: "test", snapshot: .init(accounts: [card], transactions: [paper, unclassified]),
                                      suffixes: [card.id: "1234"])
    _ = try store.importDocuments([statement], group: UUID())
    let purchase = BankFixture.row("p", -25, "Local", account: bankAccount, category: "Shopping")
    let unknown = BankFixture.row("u", -15, "Store", account: bankAccount, category: "Uncategorized")
    try store.applyPlaid(change("live", rows: [purchase, unknown]), linkID: bankLink, expectedCursor: nil)
    var update = unknown
    update.category = "Groceries"
    try store.applyPlaid(change("live"), linkID: bankLink, expectedCursor: "live",
                         categoryHistory: change("history", rows: [purchase, update]))
    let rows = try store.snapshot().transactions
    #expect(rows.count == 2 && rows.contains(paper))
    #expect(rows.first { $0.id == unclassified.id }?.category == "Groceries")
    try store.applyPlaid(change("removed", removed: [TransactionKey(update)]), linkID: bankLink, expectedCursor: "live")
    #expect(try store.snapshot().transactions.contains(unclassified))
}

@Test func plaidReplayRefinesOnlyPlaidPlaceholdersAndUndoRestoresThePreviousReport() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("card", balance: -50, days: 1, kind: .credit)
    let labels = ["General Services", "Government & Nonprofits", "Unclassified purchases", "Postage & Shipping", "Books"]
    let paper = labels.indices.map { index in
        BankFixture.row("paper-\(index)", -10, "Merchant \(index)", account: card.id,
                        category: index == 4 ? "Other" : "Uncategorized")
    }
    let statement = StatementEvidence(digest: "paper", snapshot: .init(accounts: [card], transactions: paper),
                                      suffixes: [card.id: "1234"])
    _ = try store.importDocuments([statement], group: UUID())
    let old = paper.indices.map { BankFixture.row("bank-\($0)", -10, paper[$0].merchant, account: bankAccount, category: "Other") }
    try store.applyPlaid(change("initial", rows: old), linkID: bankLink, expectedCursor: nil)
    let prior = try store.snapshot()
    #expect(prior.transactions.count == 5 && prior.transactions.allSatisfy { $0.category == "Other" })
    let edited = TransactionKey(paper[3])
    try store.setEdit(.init(category: "Education", note: "Personal correction"), for: edited)
    let overlay = try store.overlay()
    var enriched = old
    for index in labels.indices { enriched[index].category = labels[index] }
    let history = change("history", rows: enriched)
    for _ in 0..<2 {
        try store.applyPlaid(change("next"), linkID: bankLink, expectedCursor: "initial", categoryHistory: history)
    }
    let refreshed = try store.snapshot()
    #expect(refreshed.transactions.count == paper.count)
    for index in paper.indices {
        let expected = index == 4 ? "Other" : labels[index]
        #expect(refreshed.transactions.first { $0.id == paper[index].id }?.category == expected)
    }
    #expect(try store.overlay() == overlay)
    let visible = refreshed.presented(with: overlay).snapshot.transactions
    #expect(visible.first { TransactionKey($0) == edited }?.category == "Education")
    #expect(try store.imports().count == 3)
    let batch = try #require(try store.imports().first?.id)
    try store.undoImport(batch)
    #expect(try store.snapshot() == prior)
    #expect(try store.overlay() == overlay)
    try store.applyPlaid(change("removed", removed: old.map(TransactionKey.init)), linkID: bankLink, expectedCursor: nil)
    #expect(try store.snapshot().transactions.sorted { $0.id < $1.id } == paper)
}

@Test func detailedPlaidExpenseRefinesStatementCatchAllButCannotReplacePersonalChoice() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("card", balance: -50, days: 1, kind: .credit)
    let paper = BankFixture.row("paper", -10, "Fixture Press", account: card.id, category: "Other")
    let statement = StatementEvidence(digest: "paper", snapshot: .init(accounts: [card], transactions: [paper]),
                                      suffixes: [card.id: "1234"])
    _ = try store.importDocuments([statement], group: UUID())
    let posting = BankFixture.row("bank", -10, paper.merchant, account: bankAccount, category: "Books")
    let guess = change("guess", rows: [posting])
    try store.applyPlaid(guess, linkID: bankLink, expectedCursor: nil)
    #expect(try store.snapshot().transactions == [paper])
    try store.setEdit(.init(category: "Other"), for: paper.ledgerKey)
    let confirmed = PlaidDelta(snapshot: guess.snapshot, suffixes: guess.suffixes, removed: [],
                               nextCursor: "history", detailedExpenses: [posting.ledgerKey])
    try store.applyPlaid(change("next"), linkID: bankLink, expectedCursor: "guess", categoryHistory: confirmed)
    let linked = try store.snapshot()
    var refined = paper
    refined.category = "Books"
    #expect(linked.transactions == [refined])
    let visible = linked.presented(with: try store.overlay()).snapshot
    #expect(visible.transactions.first?.category == "Other")
    try store.applyPlaid(change("removed", removed: [posting.ledgerKey]), linkID: bankLink, expectedCursor: "next")
    #expect(try store.snapshot().transactions == [paper])
}

@Test func legacyDictionaryRefreshCannotRewriteAPlaidReportOrItsSourceStatement() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("card", balance: -50, days: 1, kind: .credit)
    let paper = BankFixture.row("paper", -10, "STARBUCKS", account: card.id, category: "Uncategorized")
    let statement = StatementEvidence(digest: "paper", snapshot: .init(accounts: [card], transactions: [paper]),
                                      suffixes: [card.id: "1234"])
    _ = try store.importDocuments([statement], group: UUID())
    let bank = BankFixture.row("bank", -10, paper.merchant, account: bankAccount, category: "Dining")
    try store.applyPlaid(change("initial", rows: [bank]), linkID: bankLink, expectedCursor: nil)
    let linked = try store.snapshot()
    let changes = CategoryRefresh.changes(in: linked.transactions)
    #expect(changes.count == 1 && changes.first?.to == "Coffee")
    #expect(try store.recategorize(changes) == 0)
    #expect(try store.snapshot() == linked)
    try store.applyPlaid(change("removed", removed: [bank.ledgerKey]), linkID: bankLink, expectedCursor: "initial")
    #expect(try store.snapshot().transactions == [paper])
}

@Test func plaidHistoryWithoutDetailsCannotEraseSpecificCategories() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let fallback = ["", "Uncategorized", "Other", "Unclassified purchases", "General Services", "Government & Nonprofits"]
    let original = fallback.indices.map { BankFixture.row("row-\($0)", -10, account: bankAccount, category: "Books") }
    try store.applyPlaid(change("initial", rows: original), linkID: bankLink, expectedCursor: nil)
    var weak = original
    for index in weak.indices { weak[index].category = fallback[index] }
    try store.applyPlaid(change("next"), linkID: bankLink, expectedCursor: "initial", categoryHistory: change("history", rows: weak))
    #expect(try store.snapshot().transactions == original)
    #expect(try store.plaidCursor(linkID: bankLink) == "next")
    #expect(try store.imports().count == 1)
}

@Test func plaidHistoryStartsWithTheEarliestRemainingBankPosting() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let first = BankFixture.row("old", -30, account: bankAccount, days: -40)
    let recent = BankFixture.row("recent", -12, account: bankAccount, days: -4)
    try store.applyPlaid(change("first", rows: [recent, first]), linkID: bankLink, expectedCursor: nil)
    try store.addTransaction(BankFixture.row("manual", -42, account: bankAccount, days: -180))
    #expect(try store.plaidFirstPostings(linkID: bankLink) == [bankAccount: first.date])
    try store.applyPlaid(change("second", removed: [TransactionKey(first)]), linkID: bankLink, expectedCursor: "first")
    #expect(try store.plaidFirstPostings(linkID: bankLink) == [bankAccount: recent.date])
}

@Test func plaidCursorAndVersionsSurviveReplaysAndUndoOfClosedAccountRemoval() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let purchase = BankFixture.row("plaid-tx:one", -10, account: bankAccount)
    let first = change("first", rows: [purchase, purchase])
    try store.applyPlaid(first, linkID: bankLink, expectedCursor: nil)
    try store.applyPlaid(first, linkID: bankLink, expectedCursor: nil)
    #expect(try store.imports().count == 1)
    #expect(try store.snapshot().transactions == [purchase])
    var corrected = purchase
    corrected.amount = -20
    let next = change("second", rows: [corrected])
    #expect(throws: PlaidImportError.staleCursor) {
        try store.applyPlaid(next, linkID: bankLink, expectedCursor: nil)
    }
    try store.applyPlaid(next, linkID: bankLink, expectedCursor: "first")
    #expect(try store.snapshot().transactions == [corrected])
    #expect(throws: PlaidImportError.staleCursor) {
        try store.applyPlaid(first, linkID: bankLink, expectedCursor: nil)
    }
    let closed = PlaidDelta(snapshot: .init(), suffixes: [:], removed: [TransactionKey(purchase)], nextCursor: "third")
    try store.applyPlaid(closed, linkID: bankLink, expectedCursor: "second")
    #expect(try store.snapshot().transactions.isEmpty)
    #expect(try store.plaidCursor(linkID: bankLink) == "third")
    let removal = try #require(try store.imports().first?.id)
    try store.undoImport(removal)
    #expect(try store.snapshot().transactions == [corrected])
    #expect(try store.plaidCursor(linkID: bankLink) == nil)
    #expect(try store.plaidFirstPostings(linkID: bankLink).isEmpty)
    try store.applyPlaid(next, linkID: bankLink, expectedCursor: nil)
    #expect(try store.snapshot().transactions == [corrected])
}

@Test func plaidKeepsIndependentStatementAndManualReportsAndPersistsMapping() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("card", balance: -10, days: 1, kind: .credit)
    let reported = BankFixture.row("statement", -10, "POS Purchase Bakery", account: "card")
    let manual = BankFixture.row("manual", -10, "Bakery", account: "card")
    let statement = StatementEvidence(digest: "fixture", snapshot: .init(accounts: [card], transactions: [reported]),
                                      suffixes: ["card": "1234"])
    _ = try store.importDocuments([statement], group: UUID())
    try store.addTransaction(manual)
    let purchase = BankFixture.row("plaid-tx:one", -10, "Bakery", account: bankAccount)
    try store.applyPlaid(change("first", rows: [purchase]), linkID: bankLink, expectedCursor: nil)
    let reopened = try LedgerStore(url: fixture.folder.appendingPathComponent("ledger.sqlite"), key: Data(repeating: 9, count: 32))
    #expect(try reopened.plaidMapping(linkID: bankLink) == [bankAccount: "card"])
    #expect(try reopened.plaidCursor(linkID: bankLink) == "first")
    #expect(try reopened.snapshot().accounts.map(\.id) == ["card"])
    #expect(try reopened.snapshot().transactions.count == 2)
    #expect(try reopened.mappedPlaidKeys() == [TransactionKey(reported)])
    #expect(try reopened.plaidFirstPostings(linkID: bankLink) == ["card": reported.date])
    #expect(try reopened.plaidFirstPostings(linkID: "unrelated").isEmpty)
    var altered = purchase
    altered.amount = -20
    #expect(throws: PlaidImportError.conflict) {
        try reopened.applyPlaid(change("second", rows: [altered]), linkID: bankLink, expectedCursor: "first")
    }
    #expect(throws: PlaidImportError.conflict) {
        try reopened.applyPlaid(change("second", suffix: "9876"), linkID: bankLink, expectedCursor: "first")
    }
    try reopened.applyPlaid(change("second", removed: [TransactionKey(purchase)]), linkID: bankLink, expectedCursor: "first")
    #expect(try reopened.snapshot().transactions.map(\.id).sorted() == ["manual", "statement"])
    #expect(try reopened.mappedPlaidKeys().isEmpty)
    #expect(try reopened.plaidFirstPostings(linkID: bankLink).isEmpty)
    #expect(try reopened.isManual(TransactionKey(manual)))
}

@Test(arguments: [false, true])
func plaidReplacesASourceIDWithoutLosingStatementEvidenceOrEdits(verified: Bool) throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("card", balance: -10, days: 1, kind: .credit)
    let paper = BankFixture.row("paper", -10, "POS Purchase Bakery", account: card.id)
    let coverage = StatementInterval(accountID: card.id, firstDay: BankFixture.date(-1), lastDay: BankFixture.date(1))
    let document = StatementEvidence(digest: "paper", snapshot: .init(accounts: [card], transactions: [paper]),
                                     intervals: verified ? [coverage] : [], suffixes: [card.id: "1234"])
    _ = try store.importDocuments([document], group: UUID())
    let first = BankFixture.row("old", -10, "Bakery", account: bankAccount)
    let next = BankFixture.row("new", -10, "Bakery", account: bankAccount, category: "Dining")
    try store.applyPlaid(change("one", rows: [first]), linkID: bankLink, expectedCursor: nil)
    let key = TransactionKey(paper)
    try store.setEdit(.init(category: "Food", note: "Keep my note"), for: key)
    try store.setSplit([.init(category: "Food", amount: -8), .init(category: "Gifts", amount: -2)], for: key)
    let edits = try store.overlay()

    let replacement = change("two", rows: [next], removed: [TransactionKey(first)])
    try store.applyPlaid(replacement, linkID: bankLink, expectedCursor: "one")
    try store.applyPlaid(replacement, linkID: bankLink, expectedCursor: "one")
    #expect(try store.snapshot().transactions == [paper])
    #expect(try store.overlay() == edits)
    #expect(try store.imports().count == 3)
    #expect(try store.plaidCursor(linkID: bankLink) == "two")

    // Undo restores the first binding and invalidates the acknowledged cursor.
    let batch = try #require(try store.imports().first?.id)
    try store.undoImport(batch)
    #expect(try store.plaidCursor(linkID: bankLink) == nil)
    #expect(try store.snapshot().transactions == [paper])
    #expect(try store.overlay() == edits)
    try store.applyPlaid(replacement, linkID: bankLink, expectedCursor: nil)

    // The new source is bound to the independent posting. A correction
    // to that source must still respect the statement, even without dates.
    var altered = next
    altered.amount = -15
    let disagreement: PlaidImportError = verified ? .statementConflict : .conflict
    #expect(throws: disagreement) {
        try store.applyPlaid(change("three", rows: [altered]), linkID: bankLink, expectedCursor: "two")
    }
    #expect(try store.plaidCursor(linkID: bankLink) == "two")
    try store.applyPlaid(change("three", removed: [TransactionKey(next)]), linkID: bankLink, expectedCursor: "two")
    #expect(try store.snapshot().transactions == [paper])
    #expect(try store.overlay() == edits)
    try store.verifyIntegrity()
}

@Test func plaidRelinkNeedsConfirmationAndNeverCountsTheSamePurchaseTwice() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let purchase = BankFixture.row("plaid-tx:one", -10, account: bankAccount)
    try store.applyPlaid(change("first", rows: [purchase]), linkID: bankLink, expectedCursor: nil)
    let other = "production:replacement", account = "plaid:replacement"
    let duplicate = BankFixture.row("plaid-tx:two", -10, account: account)
    let relink = change("next", rows: [duplicate], account: account)
    #expect(throws: PlaidImportError.needsReview) {
        try store.applyPlaid(relink, linkID: other, expectedCursor: nil)
    }
    #expect(try store.plaidCursor(linkID: other) == nil)
    try store.applyPlaid(relink, linkID: other, expectedCursor: nil, accountMapping: [account: bankAccount])
    #expect(try store.snapshot().transactions == [purchase])
    #expect(try store.snapshot().accounts.count == 1)
    let removal = change("removed", removed: [TransactionKey(duplicate)], account: account)
    try store.applyPlaid(removal, linkID: other, expectedCursor: "next")
    #expect(try store.snapshot().transactions == [purchase])
    #expect(try store.mappedPlaidKeys() == [TransactionKey(purchase)])
    try store.undoImport(try #require(try store.imports().first?.id))
    #expect(try store.plaidCursor(linkID: other) == nil)
    #expect(try store.plaidCursor(linkID: bankLink) == "first")
    #expect(try store.snapshot().transactions == [purchase])
}

@Test func plaidFailsAtomicallyEvenWhenTheLastCursorWriteFails() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    try store.queue.write { db in
        try db.execute(sql: "CREATE TEMP TRIGGER fail_cursor BEFORE INSERT ON plaidCursor BEGIN SELECT RAISE(ABORT, 'fixture'); END")
    }
    let purchase = BankFixture.row("plaid-tx:one", -10, account: bankAccount)
    #expect(throws: DatabaseError.self) {
        try store.applyPlaid(change("first", rows: [purchase]), linkID: bankLink, expectedCursor: nil)
    }
    #expect(try store.plaidCursor(linkID: bankLink) == nil)
    #expect(try store.plaidMapping(linkID: bankLink).isEmpty)
    #expect(try store.snapshot() == LedgerSnapshot())
    #expect(try store.imports().isEmpty)
}

@Test func plaidRemovalsAdoptOnlyLegacyBankReports() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let purchase = BankFixture.row("plaid-tx:one", -10, account: bankAccount)
    try store.merge(change("first", rows: [purchase]).snapshot, source: .init(.sync, label: "Plaid"))
    try store.applyPlaid(change("removed", removed: [TransactionKey(purchase)]), linkID: bankLink, expectedCursor: nil)
    #expect(try store.snapshot().transactions.isEmpty)
    #expect(try store.snapshot().accounts.count == 1)
}

@Test func plaidSandboxDataCannotEnterTheLedgerWithAProductionLink() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let sandbox = PlaidDelta(snapshot: change("next").snapshot, suffixes: [:], removed: [], nextCursor: "next", isSandbox: true)
    #expect(throws: PlaidImportError.conflict) {
        try store.applyPlaid(sandbox, linkID: bankLink, expectedCursor: nil)
    }
    #expect(throws: PlaidImportError.conflict) {
        try store.applyPlaid(change("next"), linkID: "sandbox:key", expectedCursor: nil)
    }
    #expect(try store.snapshot() == LedgerSnapshot())
    #expect(try store.plaidCursor(linkID: bankLink) == nil)
    #expect(try store.imports().isEmpty)
}

@Test func plaidBankCorrectionsFollowAnAccountMergeWithoutErasingAStatement() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let purchase = BankFixture.row("plaid-tx:one", -10, account: bankAccount)
    try store.applyPlaid(change("first", rows: [purchase]), linkID: bankLink, expectedCursor: nil)
    let local = BankFixture.account("card", balance: -10, days: 1, kind: .credit)
    let statement = BankFixture.row("statement", -10, account: "card")
    try store.merge(LedgerSnapshot(accounts: [local], transactions: [statement]))
    try store.mergeAccount(bankAccount, into: "card")
    #expect(try store.plaidMapping(linkID: bankLink) == [bankAccount: "card"])
    try store.applyPlaid(change("second", removed: [TransactionKey(purchase)]), linkID: bankLink, expectedCursor: "first")
    #expect(try store.snapshot().transactions == [statement])
    try store.deleteAccount("card")
    #expect(try store.plaidCursor(linkID: bankLink) == nil)
    #expect(try store.plaidMapping(linkID: bankLink).isEmpty)
}

@Test func plaidUnexpectedChargeWithinVerifiedStatementCoverageStopsTheWholeUpdate() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("card", balance: -10, days: 1, kind: .credit)
    let reported = BankFixture.row("paper", -10, "Bakery", account: "card")
    let coverage = StatementInterval(accountID: "card", firstDay: BankFixture.date(-10), lastDay: BankFixture.date(1))
    let evidence = StatementEvidence(digest: "verified", snapshot: .init(accounts: [card], transactions: [reported]),
                                     intervals: [coverage], suffixes: ["card": "1234"])
    _ = try store.importDocuments([evidence], group: UUID())
    let original = try store.snapshot()
    let known = BankFixture.row("plaid-tx:one", -10, "Bakery", account: bankAccount)
    let unexpected = BankFixture.row("plaid-tx:two", -20, "Books", account: bankAccount, days: 1)
    #expect(throws: PlaidImportError.statementConflict) {
        try store.applyPlaid(change("first", rows: [known, unexpected]), linkID: bankLink, expectedCursor: nil)
    }
    #expect(try store.snapshot() == original)
    #expect(try store.plaidCursor(linkID: bankLink) == nil)
    #expect(try store.plaidMapping(linkID: bankLink).isEmpty)
    let later = BankFixture.row("plaid-tx:three", -20, "Books", account: bankAccount, days: 2)
    try store.applyPlaid(change("first", rows: [known, later]), linkID: bankLink, expectedCursor: nil)
    #expect(try store.snapshot().transactions.map(\.id) == ["plaid-tx:three", "paper"])
}

@Test func plaidAutomaticallyReusesActivityFromACardLinkedByAnotherProviderAfterConfirmation() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let card = BankFixture.account("prior", balance: -10, days: 1, kind: .credit)
    let prior = BankFixture.row("old", -10, "Books", account: card.id)
    try store.merge(.init(accounts: [card], transactions: [prior]), source: .init(.sync, label: "SimpleFIN"))
    let bank = BankFixture.row("fresh", -10, "Books", account: bankAccount)
    try store.applyPlaid(change("one", rows: [bank]), linkID: bankLink, expectedCursor: nil,
                         accountMapping: [bankAccount: card.id])
    #expect(try store.snapshot().transactions == [prior])
    try store.applyPlaid(change("two", removed: [TransactionKey(bank)]), linkID: bankLink, expectedCursor: "one")
    #expect(try store.snapshot().transactions == [prior])
}

@Test func plaidRemovalUndoRestoresPersonalEditsSplitsAndTransferDecisions() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let purchase = BankFixture.row("plaid-tx:one", -10, account: bankAccount)
    let key = TransactionKey(purchase)
    let other = BankFixture.row("other", 10)
    try store.merge(.init(accounts: [BankFixture.account(balance: 10, days: 1)], transactions: [other]))
    try store.applyPlaid(change("first", rows: [purchase]), linkID: bankLink, expectedCursor: nil)
    try store.setEdit(.init(category: "Books", note: "Keep this correction"), for: key)
    try store.setSplit([.init(category: "Books", amount: -8), .init(category: "Food", amount: -2)], for: key)
    let split = try #require(try store.overlay().splits[key]?.first?.identity)
    try store.setEconomicKind(.expense, for: key, splitID: split)
    try store.setTransfer(.init(outflow: key, inflow: TransactionKey(other)), linked: false)
    let edited = try store.overlay()
    try store.applyPlaid(change("second", removed: [key]), linkID: bankLink, expectedCursor: "first")
    #expect(try store.overlay().edits[key] == nil)
    #expect(try store.snapshot().transactions == [other])
    try store.undoImport(try #require(try store.imports().first?.id))
    #expect(try store.overlay() == edited)
    try store.verifyIntegrity()
}

@Test func plaidIdleRefreshAdvancesItsCursorWithoutAddingRepeatedReceipts() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    try store.applyPlaid(change("first"), linkID: bankLink, expectedCursor: nil)
    try store.applyPlaid(change("second"), linkID: bankLink, expectedCursor: "first")
    #expect(try store.imports().count == 1)
    #expect(try store.plaidCursor(linkID: bankLink) == "second")
    var changed = change("third").snapshot
    changed.accounts[0].balance = -120
    let update = PlaidDelta(snapshot: changed, suffixes: [:], removed: [], nextCursor: "third")
    try store.applyPlaid(update, linkID: bankLink, expectedCursor: "second")
    #expect(try store.snapshot().accounts.first?.balance == -120)
    #expect(try store.imports().count == 2)
}

@Test func invalidCashPrecisionCannotAdvanceTheCursorOrChangeEarlierCents() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let amount = try #require(Decimal(string: "-90071992547409.93"))
    let purchase = BankFixture.row("debit", amount, "Fixture", account: bankAccount)
    try store.applyPlaid(change("valid", rows: [purchase]), linkID: bankLink, expectedCursor: nil)
    let before = try store.snapshot()
    #expect(before.transactions.first?.amount == amount)
    let fraction = BankFixture.row("fraction", Decimal(-1) / 1000, "Fixture two", account: bankAccount)
    #expect(throws: PlaidImportError.conflict) {
        try store.applyPlaid(change("invalid", rows: [fraction]), linkID: bankLink, expectedCursor: "valid")
    }
    #expect(try store.snapshot() == before)
    #expect(try store.plaidCursor(linkID: bankLink) == "valid")
    let draft = StatementDraft(digest: "precision", kind: .credit, institution: "Fixture", suffix: "1122",
        currency: "USD", start: nil, end: purchase.date, opening: nil, closing: amount,
        rows: [.init(date: fraction.date, merchant: fraction.merchant, amount: fraction.amount, category: fraction.category)])
    #expect(try store.importDocuments([], group: UUID(), drafts: [draft]) == 0)
    #expect(try store.statementDrafts() == [draft])
    #expect(try store.snapshot() == before)
}

@Test func undoRestoresOnlyTransfersWhoseOtherLegStillAgrees() throws {
    for revise in [false, true] {
        let fixture = try BankFixture()
        defer { fixture.remove() }
        let store = fixture.store
        let credit = BankFixture.row("payment", 10, account: bankAccount)
        var debit = BankFixture.row("manual-payment", -10)
        try store.merge(.init(accounts: [BankFixture.account(balance: 50, days: 1)]))
        try store.addTransaction(debit)
        try store.applyPlaid(change("one", rows: [credit]), linkID: bankLink, expectedCursor: nil)
        let pair = TransferPair(outflow: debit.ledgerKey, inflow: credit.ledgerKey)
        try store.setTransfer(pair, linked: true)
        try store.applyPlaid(change("two", removed: [credit.ledgerKey]), linkID: bankLink, expectedCursor: "one")
        let removal = try #require(try store.imports().first?.id)
        #expect(try store.overlay().linkedTransfers.isEmpty)
        if revise {
            debit.amount = -11
            try store.updateManualTransaction(debit)
        }
        try store.undoImport(removal)
        #expect(try store.overlay().linkedTransfers.contains(pair) == !revise)
        #expect(try store.snapshot().transactions.contains(debit))
        try store.verifyIntegrity()
    }
}

@Test func missingPayReplayPreservesLiveCursorBalanceAndRevision() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let date = Date().addingTimeInterval(-86400)
    let pay = BankFixture.row("pay", 234.56, "Fixture Payroll", account: bankAccount, category: "Income")
    let live = change("live")
    try store.applyPlaid(live, linkID: bankLink, expectedCursor: nil, observation: .init(success: date))
    let before = try #require(try store.plaidReceipt(linkID: bankLink))
    #expect(try !store.applyPlaid(live, linkID: bankLink, expectedCursor: "live"))
    let idle = try #require(try store.plaidReceipt(linkID: bankLink))
    #expect(idle.bankSuccess == date && !idle.statusKnown && idle.added == 0 && before.revision == idle.revision)
    let history = change("unused", rows: [pay])
    let days = pay.date..<pay.date.addingTimeInterval(86400)
    func verify(_ receipt: PlaidReceipt, write: Bool, delta: PlaidDelta) throws -> LedgerStore.DepositReplay {
        try store.verifyPlaidDeposit(delta, linkID: bankLink, cursor: "live", revision: receipt.revision,
                                     account: bankAccount, days: days, commit: write)
    }
    #expect(try verify(idle, write: false, delta: history) == .verified)
    #expect(try store.snapshot().transactions.isEmpty)
    let other = BankFixture.row("second", 234.56, "Fixture Payroll", account: bankAccount, category: "Income")
    #expect(try verify(idle, write: true, delta: change("other", rows: [pay, other])) == .review)
    let prior = try store.snapshot()
    #expect(try verify(idle, write: true, delta: history) == .repaired)
    let repaired = try #require(try store.plaidReceipt(linkID: bankLink))
    #expect(repaired.revision != idle.revision)
    #expect(throws: PlaidImportError.staleCursor) { try verify(idle, write: true, delta: history) }
    #expect(try verify(repaired, write: true, delta: history) == .alreadyPresent)
    #expect(try store.plaidCursor(linkID: bankLink) == "live")
    #expect(try store.snapshot().accounts == prior.accounts)
    try store.applyPlaid(change("later", rows: [pay]), linkID: bankLink, expectedCursor: "live")
    #expect(try store.snapshot().transactions.map(\.amount) == [234.56])
}

@Test func pendingCreditIsNeverIncomeAndExpiresAfterReplacement() throws {
    let fixture = try BankFixture()
    defer { fixture.remove() }
    let store = fixture.store
    let key = TransactionKey(accountID: bankAccount, transactionID: "pending")
    let start = change("first")
    let pending = PlaidDelta(snapshot: start.snapshot, suffixes: start.suffixes, removed: [], nextCursor: "first",
                             pendingCredits: [.init(key: key, amount: 123.45, date: Date())])
    try store.applyPlaid(pending, linkID: bankLink, expectedCursor: nil)
    #expect(try store.plaidReceipt(linkID: bankLink)?.pending.count == 1)
    #expect(try store.snapshot().transactions.isEmpty)
    let pay = BankFixture.row("posted", 123.45, "Fixture Payroll", account: bankAccount, category: "Income")
    try store.applyPlaid(change("second", rows: [pay], removed: [key]), linkID: bankLink, expectedCursor: "first")
    #expect(try store.plaidReceipt(linkID: bankLink)?.pending.isEmpty == true)
    #expect(try store.snapshot().transactions.map(\.amount) == [123.45])
    try store.clearPlaidReceipt(linkID: bankLink)
    #expect(try store.plaidReceipt(linkID: bankLink) == nil)
    #expect(try store.plaidCursor(linkID: bankLink) == "second")
}
