import Foundation
import Testing
import FinanceCore
@testable import FinanceStorage

private struct MigratedFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("v1-" + UUID().uuidString, isDirectory: true)
    let key = Data(repeating: 0x2A, count: 32)
    var url: URL { folder.appendingPathComponent("ledger.sqlite") }

    init() throws {
        let source = try #require(Bundle.module.url(forResource: "Fixtures/ledger-v1", withExtension: "sqlite"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

private func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }

@Test func version1PreferencesMoveIntoTablesWithoutLosingAnything() throws {
    let fixture = try MigratedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url: fixture.url, key: fixture.key)

    let ledger = try store.snapshot()
    #expect(Set(ledger.accounts.map(\.id)) == ["card", "café·checking"])
    #expect(ledger.transactions.count == 4)
    #expect(ledger.balances.count == 2)

    let workspace = try store.workspace()
    #expect(workspace.budgets == [BudgetLimit(id: id(1), category: "Groceries", limit: 650, currency: "USD"),
                                  BudgetLimit(id: id(2), category: "Dining", limit: Decimal(string: "120.50")!, currency: "USD")])
    #expect(workspace.goals == [SavingsPlan(id: id(3), name: "Emergency fund", target: 15000,
                                            saved: Decimal(string: "10800.25")!, monthly: 450, currency: "USD")])
    #expect(workspace.cards == [
        CardPreference(id: id(4), name: "Everyday Cash", baseRate: 2, category: "Other", bonusRate: 2,
                       accountID: "card", annualFee: 95, currency: "USD"),
        CardPreference(id: id(5), name: "Market Rewards", baseRate: 1, category: "Groceries", bonusRate: 3),
    ])
    // The edit for a missing transaction is dropped; the multibyte account ID survives the key round trip.
    #expect(try store.overlay().edits == [
        TransactionKey(accountID: "card", transactionID: "cafe-1"): TransactionEdit(category: "Dining"),
        TransactionKey(accountID: "café·checking", transactionID: "rent-1"): TransactionEdit(category: "Rent"),
    ])
    // Rows from before import history form one earlier import, so later imports stay undoable.
    let history = try store.imports()
    #expect(history.map(\.source.kind) == [.earlier])
    #expect(history.first?.transactionCount == 4)
    #expect(Set(history.first?.accountIDs ?? []) == ["card", "café·checking"])
    #expect(workspace.lastSync == Date(timeIntervalSinceReferenceDate: 815_000_000 + 29 * 86_400))
    #expect(workspace.showMenuBalance == true)
    #expect(try store.setting("workspace.v1") == nil)

    // Reopening runs no migration twice and returns the same state.
    let reopened = try LedgerStore(url: fixture.url, key: fixture.key)
    #expect(try reopened.workspace() == workspace)
}

@Test func unreadablePreferencesDocumentIsKeptAsideWithoutBlockingTheLedger() throws {
    let fixture = try MigratedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    // Replace the document while still at v1 by migrating a copy only up to v1.
    let queue = try LedgerStore.openForTesting(url: fixture.url, key: fixture.key, upTo: "v1-ledger")
    try queue.write { try $0.execute(sql: "UPDATE setting SET data = ? WHERE name = 'workspace.v1'", arguments: [Data("{".utf8)]) }
    try queue.close()

    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    #expect(try store.workspace() == WorkspacePreferences())
    #expect(try store.setting("workspace.v1.unreadable") == Data("{".utf8))
    #expect(try store.snapshot().transactions.count == 4)
}

@Test func savingWritesOnlyChangesAndRollsBackAFailedSave() throws {
    let fixture = try MigratedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    var workspace = try store.workspace()
    let later = Date(timeIntervalSinceReferenceDate: 900_000_000)

    workspace.budgets.swapAt(0, 1)
    workspace.budgets[0].limit = 99
    workspace.goals = []
    workspace.cards[1].accountID = "café·checking"
    workspace.lastSync = later
    workspace.showMenuBalance = nil
    try store.saveWorkspace(workspace, now: later)
    #expect(try store.workspace() == workspace)
    let unchanged = try store.queue.read { db in
        try Double.fetchOne(db, sql: "SELECT updatedAt FROM rewardCard WHERE id = ?", arguments: [id(4).uuidString])
    }
    #expect(unchanged != later.timeIntervalSinceReferenceDate)

    // A card linked to an account that isn't in the ledger fails the whole save.
    var invalid = workspace
    invalid.budgets[1].limit = 1
    invalid.cards[0].accountID = "missing"
    #expect(throws: (any Error).self) { try store.saveWorkspace(invalid) }
    #expect(try store.workspace() == workspace)
}

@Test func versionsTwoAndThreeGainStableIdentitiesWithoutSyntheticCoverage() throws {
    for version in ["v2-workspace", "v3-history"] {
        let fixture = try MigratedFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let db = try LedgerStore.openForTesting(url: fixture.url, key: fixture.key, upTo: version)
        if version == "v3-history" {
            try db.write { db in
                try db.execute(sql: """
                    INSERT INTO transactionSplit (accountID, transactionID, position, category, amount)
                    VALUES ('card', 'cafe-1', 0, 'Food', '-1'), ('card', 'cafe-1', 1, 'Dining', '-2')
                    """)
            }
        }
        try db.close()
        let store = try LedgerStore(url: fixture.url, key: fixture.key)
        let before = try store.overlay()
        #expect(before.evidence.intervals.isEmpty)
        #expect(try store.snapshot().transactions.count == 4)
        if version == "v3-history" {
            let ids = Set(before.splits.values.flatMap { $0.compactMap(\.identity) })
            #expect(ids.count == 2)
        }
        store.close()
        let reopened = try LedgerStore(url: fixture.url, key: fixture.key)
        #expect(try reopened.overlay() == before)
        reopened.close()
    }
}

@Test func olderCardsReadAsOneRuleAndNewTermsSurviveReloadAndRename() throws {
    let fixture = try MigratedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    var book = try store.workspace()
    book.cards[0].terms = BonusTerms(monthlySpendCap: 125, from: Date(timeIntervalSinceReferenceDate: 100), through: Date(timeIntervalSinceReferenceDate: 200))
    let old = book.cards[0], read = old.earning
    #expect(old.program == nil && read.rules.count == 1 && read.rules[0].categories == [old.category] && read.rules[0].rate == old.bonusRate)
    #expect(read.caps.map(\.amount) == [125] && read.caps.map(\.period) == [.month] && read.rules[0].capID == read.caps[0].id)
    #expect(read.rules[0].from == old.terms?.from && read.rules[0].through == old.terms?.through)

    let cap = EarningCap(amount: 2500, period: .quarter)
    book.cards[0].setProgram(CardProgram(rules: [EarningRule(categories: ["Dining"], rate: 3, capID: cap.id),
        EarningRule(categories: ["Groceries"], rate: 2, included: ["Costco"], capID: cap.id)], caps: [cap], catalogID: "test"))
    try store.saveWorkspace(book)
    #expect(try store.workspace().cards == book.cards)
    try store.renameCategory("Dining", to: "Eating out")
    #expect(try store.workspace().cards[0].program?.rules.map(\.categories) == [["Eating out"], ["Groceries"]])
}

@Test func cardPromotionSurvivesEncryptedReloadAndRemoval() throws {
    let fixture = try MigratedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url:fixture.url,key:fixture.key)
    var book = try store.workspace()
    book.cards[0].terms = BonusTerms(monthlySpendCap:125,from:Date(timeIntervalSinceReferenceDate:100),through:Date(timeIntervalSinceReferenceDate:200))
    try store.saveWorkspace(book)
    #expect(try store.workspace().cards == book.cards)
    book.cards[0].terms = nil
    try store.saveWorkspace(book)
    #expect(try store.workspace().cards[0].terms == nil)
}
