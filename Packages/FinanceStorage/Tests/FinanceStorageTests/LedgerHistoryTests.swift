import Foundation
import Testing
import FinanceCore
@testable import FinanceStorage

struct HistoryFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("history-" + UUID().uuidString, isDirectory: true)
    let store: LedgerStore
    static let day = Date(timeIntervalSinceReferenceDate: 815_000_000)

    init() throws {
        store = try LedgerStore(url: folder.appendingPathComponent("ledger.sqlite"), key: Data(repeating: 9, count: 32))
    }

    static func date(_ days: Double) -> Date { day.addingTimeInterval(days * 86_400) }
    static func account(_ id: String = "checking", balance: Decimal, days: Double, kind: AccountKind = .checking) -> FinancialAccount {
        FinancialAccount(id: id, name: id.capitalized, institution: "Bank", kind: kind, currency: "USD", balance: balance, asOf: date(days))
    }
    static func row(_ id: String, _ amount: Decimal, _ merchant: String = "Merchant", account: String = "checking",
                    days: Double = 0, pending: Bool = false, category: String = "Other") -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account, date: date(days), merchant: merchant, amount: amount, category: category, isPending: pending)
    }
    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func undoingAnImportLeavesWhatOtherImportsReported() throws {
    let fixture = try HistoryFixture()
    defer { fixture.remove() }
    let store = fixture.store
    typealias F = HistoryFixture
    let statement = LedgerSnapshot(accounts: [F.account(balance: 100, days: 1)],
                                   transactions: [F.row("a1", -10, "Bakery"), F.row("a2", -20, "Grocer")],
                                   balances: [AccountBalance(accountID: "checking", date: F.date(1), amount: 100)])
    let statementID = try #require(try store.merge(statement, source: ImportSource(.statement, label: "October.pdf"), now: F.date(2)))
    let afterStatement = try store.snapshot()

    let sync = LedgerSnapshot(accounts: [F.account(balance: 150, days: 5)],
                              transactions: [F.row("a2", -20, "GROCER #12"), F.row("b1", -30, "Cinema", days: 4),
                                             F.row("p1", -5, "Coffee", days: 5, pending: true)],
                              balances: [AccountBalance(accountID: "checking", date: F.date(1), amount: 101),
                                         AccountBalance(accountID: "checking", date: F.date(5), amount: 150)])
    let syncID = try #require(try store.merge(sync, source: ImportSource(.sync, label: "SimpleFIN"), now: F.date(5)))
    #expect(try store.merge(LedgerSnapshot(), source: ImportSource(.sync, label: "SimpleFIN")) == nil)

    let history = try store.imports()
    #expect(history.map(\.id) == [syncID, statementID])
    #expect(history.map(\.source.label) == ["SimpleFIN", "October.pdf"])
    #expect(history.map(\.transactionCount) == [3, 2])
    #expect(history.map(\.exclusiveCount) == [2, 1])
    #expect(history[0].firstDate == F.date(0) && history[0].lastDate == F.date(5))

    // Edits to a row only the sync reported go with it.
    try store.setEdit(TransactionEdit(category: "Fun"), for: TransactionKey(accountID: "checking", transactionID: "b1"))
    let summary = try store.undoImport(syncID)
    #expect(summary.removedTransactions == 2)
    #expect(summary.revertedTransactions == 1)
    #expect(summary.removedAccounts == 0)
    #expect(try store.snapshot() == afterStatement)
    #expect(try store.overlay().edits.isEmpty)
    #expect(try store.imports().map(\.id) == [statementID])
    #expect(throws: LedgerStoreError.unknownImport) { try store.undoImport(syncID) }

    let last = try store.undoImport(statementID)
    #expect(last.removedTransactions == 2 && last.removedAccounts == 1)
    #expect(try store.snapshot() == LedgerSnapshot())
    #expect(try store.imports().isEmpty)
}

@Test func undoKeepsPostedTransactionsAheadOfPendingOnes() throws {
    let fixture = try HistoryFixture()
    defer { fixture.remove() }
    typealias F = HistoryFixture
    let account = F.account(balance: 0, days: 0)
    let posted = try #require(try fixture.store.merge(LedgerSnapshot(accounts: [account], transactions: [F.row("x", -12, "Posted")])))
    try fixture.store.merge(LedgerSnapshot(accounts: [account], transactions: [F.row("x", -11, "Pending", pending: true)]))
    #expect(try fixture.store.snapshot().transactions.map(\.merchant) == ["Posted"])
    // Account reports from the same date: the later import's report wins.
    #expect(try fixture.store.undoImport(posted).revertedTransactions == 1)
    #expect(try fixture.store.snapshot().transactions.map(\.isPending) == [true])
}

@Test func handEnteredTransactionsCanChangeAndGoWhileImportedOnesCannot() throws {
    let fixture = try HistoryFixture()
    defer { fixture.remove() }
    typealias F = HistoryFixture
    let store = fixture.store
    try store.merge(LedgerSnapshot(accounts: [F.account(balance: 0, days: 0)], transactions: [F.row("bank", -3)]))
    var cash = F.row("manual-1", -8, "Farmers market", category: "Groceries")
    try store.addTransaction(cash)
    let key = TransactionKey(cash)
    #expect(try store.isManual(key))
    #expect(try !store.isManual(TransactionKey(accountID: "checking", transactionID: "bank")))
    #expect(throws: LedgerStoreError.invalidReference) { try store.addTransaction(cash) }
    #expect(throws: LedgerStoreError.invalidReference) { try store.addTransaction(F.row("m2", -1, account: "nowhere")) }

    cash.amount = -9.5
    cash.date = F.date(-1)
    try store.updateManualTransaction(cash)
    #expect(try store.snapshot().transactions.first { $0.id == "manual-1" } == cash)
    #expect(try store.imports().map(\.source.kind) == [.manual, .statement])
    #expect(throws: LedgerStoreError.notManual) { try store.updateManualTransaction(F.row("bank", -4)) }
    #expect(throws: LedgerStoreError.notManual) { try store.deleteManualTransaction(TransactionKey(accountID: "checking", transactionID: "bank")) }

    try store.deleteManualTransaction(key)
    #expect(try store.snapshot().transactions.map(\.id) == ["bank"])
    #expect(try store.imports().map(\.source.kind) == [.statement])
}

@Test func deletingAnAccountRemovesItsRowsEditsAndHistory() throws {
    let fixture = try HistoryFixture()
    defer { fixture.remove() }
    typealias F = HistoryFixture
    let store = fixture.store
    try store.merge(LedgerSnapshot(accounts: [F.account(balance: 1, days: 0), F.account("card", balance: -5, days: 0, kind: .credit)],
                                   transactions: [F.row("c1", -5, account: "card"), F.row("k1", -1)]))
    let cardOnly = try #require(try store.merge(LedgerSnapshot(accounts: [F.account("card", balance: -6, days: 1, kind: .credit)],
                                                               transactions: [F.row("c2", -1, account: "card")])))
    try store.setEdit(TransactionEdit(note: "lunch"), for: TransactionKey(accountID: "card", transactionID: "c1"))
    try store.renameAccount("card", to: "Travel card")
    try store.saveRules([CategoryRule(pattern: "merchant", accountID: "card", category: "Travel")])

    try store.deleteAccount("card")
    let ledger = try store.snapshot()
    #expect(ledger.accounts.map(\.id) == ["checking"])
    #expect(ledger.transactions.map(\.id) == ["k1"])
    let overlay = try store.overlay()
    #expect(overlay.edits.isEmpty && overlay.accountNames.isEmpty && overlay.rules.isEmpty)
    let history = try store.imports()
    #expect(!history.map(\.id).contains(cardOnly))
    #expect(history.count == 1 && history[0].accountIDs == ["checking"])
    #expect(throws: LedgerStoreError.invalidReference) { try store.deleteAccount("card") }
}
