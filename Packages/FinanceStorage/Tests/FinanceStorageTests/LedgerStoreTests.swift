import Foundation
import GRDB
import Testing
import FinanceCore
@testable import FinanceStorage

private struct LedgerFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var url: URL { folder.appendingPathComponent("test.sqlite") }
    let key = Data(repeating: 31, count: 32)
    let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var account: FinancialAccount {
        FinancialAccount(id: "checking", name: "Test Checking", institution: "Fixture Bank", kind: .checking,
                         currency: "USD", balance: 250, asOf: date)
    }
    var transaction: LedgerTransaction {
        LedgerTransaction(id: "tx", accountID: account.id, date: date, merchant: "Canary Merchant",
                          amount: Decimal(string: "-10000000000.0100000000001")!, category: "Groceries")
    }
}

@Test func encryptedLedgerCanReopenOnlyWithItsKey() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let batch = LedgerSnapshot(accounts: [fixture.account], transactions: [fixture.transaction])
    do {
        let store = try LedgerStore(url: fixture.url, key: fixture.key)
        try store.merge(batch)
        try store.setSetting(Data("month limit".utf8), for: "budget")
    }
    let bytes = try Data(contentsOf: fixture.url)
    #expect(bytes.count > 16)
    #expect(!bytes.starts(with: Data("SQLite format 3".utf8)))
    #expect(bytes.range(of: Data("Canary Merchant".utf8)) == nil)
    #expect(throws: (any Error).self) {
        _ = try LedgerStore(url: fixture.url, key: Data(repeating: 32, count: 32))
    }
    let reopened = try LedgerStore(url: fixture.url, key: fixture.key)
    #expect(try reopened.snapshot() == batch)
    #expect(try reopened.setting("budget") == Data("month limit".utf8))
}

@Test func retriesAndHistoricalStatementsPreserveCurrentBalances() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    let balance = AccountBalance(accountID: fixture.account.id, date: fixture.date, amount: 250)
    let current = LedgerSnapshot(accounts: [fixture.account], transactions: [fixture.transaction], balances: [balance])
    try store.merge(current)
    try store.merge(current)
    var old = fixture.account
    old.asOf = fixture.date.addingTimeInterval(-86_400)
    old.balance = 0
    var pending = fixture.transaction
    pending.amount = -1
    pending.isPending = true
    try store.merge(LedgerSnapshot(accounts: [old], transactions: [pending]))
    #expect(try store.snapshot() == current)
}

@Test func foreignKeyFailureRollsBackEntireImport() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    let orphan = AccountBalance(accountID: "missing", date: fixture.date, amount: 10)
    #expect(throws: (any Error).self) {
        try store.merge(LedgerSnapshot(accounts: [fixture.account], balances: [orphan]))
    }
    #expect(try store.snapshot() == LedgerSnapshot())
}

@Test func newAndExistingLedgerFilesAreOwnerOnly() throws {
    let fixture = LedgerFixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: fixture.folder) }
    func mode(_ url: URL) throws -> Int? {
        (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }
    let snapshot = LedgerSnapshot(accounts: [fixture.account], transactions: [fixture.transaction])
    do {
        let store = try LedgerStore(url: fixture.url, key: fixture.key)
        try store.merge(snapshot)
        #expect(try mode(fixture.folder) == 0o700)
        #expect(try mode(fixture.url) == 0o600)
    }
    // Simulate the mode of a ledger created by an earlier release.
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fixture.url.path)
    let reopened = try LedgerStore(url: fixture.url, key: fixture.key)
    #expect(try reopened.snapshot() == snapshot)
    #expect(try mode(fixture.url) == 0o600)
}

@Test func linkedLedgerOrSidecarIsRefusedWithoutChangingItsTarget() throws {
    let fixture = LedgerFixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: fixture.folder) }
    try fm.createDirectory(at: fixture.folder, withIntermediateDirectories: false)
    let target = fixture.folder.appendingPathComponent("fixture.txt")
    let original = Data("fixture".utf8)
    try original.write(to: target)
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
    for suffix in ["", "-journal", "-wal", "-shm"] {
        let link = URL(fileURLWithPath: fixture.url.path + suffix)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: LedgerStoreError.unsafeFile) {
            _ = try LedgerStore(url: fixture.url, key: fixture.key)
        }
        try fm.removeItem(at: link)
    }
    #expect(try Data(contentsOf: target) == original)
    #expect(try (fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue == 0o644)
}

@Test func recoveryFilesAreRestrictedWithoutDiscardingTheirContents() throws {
    let fixture = LedgerFixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: fixture.folder) }
    try fm.createDirectory(at: fixture.folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
    let files = ["-journal", "-wal", "-shm"].map { URL(fileURLWithPath: fixture.url.path + $0) }
    let contents = Data("fixture recovery bytes".utf8)
    for file in files {
        try contents.write(to: file)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }
    try LedgerFiles.prepare(fixture.url)
    for file in files {
        #expect(try Data(contentsOf: file) == contents)
        #expect(try (fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
    // LedgerStore accepts caller-owned paths, including a shared temporary parent.
    #expect(try (fm.attributesOfItem(atPath: fixture.folder.path)[.posixPermissions] as? NSNumber)?.intValue == 0o755)
}

@Test func largeEncryptedBatchReopensWithAllPostingsIntact() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let postings = (0..<4_000).map { index in
        LedgerTransaction(id: "synthetic-" + String(index), accountID: fixture.account.id,
                          date: fixture.date.addingTimeInterval(-Double(index)), merchant: "Fixture merchant",
                          amount: -Decimal(index + 1) / 100, category: "Groceries")
    }
    let expected = LedgerSnapshot(accounts: [fixture.account], transactions: postings)
    do {
        let store = try LedgerStore(url: fixture.url, key: fixture.key)
        try store.merge(expected)
    }
    let reopened = try LedgerStore(url: fixture.url, key: fixture.key)
    #expect(try reopened.snapshot() == expected)
}

@Test func backupIsAnEncryptedCopyThatOpensOnlyWithTheSameKey() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let batch = LedgerSnapshot(accounts: [fixture.account], transactions: [fixture.transaction])
    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    try store.merge(batch)
    let copy = fixture.folder.appendingPathComponent("copy.sqlite")
    try store.backup(to: copy)
    #expect(throws: (any Error).self) { try store.backup(to: copy) }
    let bytes = try Data(contentsOf: copy)
    #expect(bytes.range(of: Data("Canary Merchant".utf8)) == nil)
    #expect(throws: (any Error).self) { _ = try LedgerStore(url: copy, key: Data(repeating: 1, count: 32)) }
    #expect(try LedgerStore(url: copy, key: fixture.key).snapshot() == batch)
}

@Test func bankCredentialsLiveEncryptedInsideTheLedger() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let address = "https://user:canary-secret@bridge.example/simplefin"
    do {
        let store = try LedgerStore(url: fixture.url, key: fixture.key)
        #expect(try store.bankAccessURL() == nil)
        try store.setBankAccessURL(address)
        store.close()
    }
    let bytes = try Data(contentsOf: fixture.url)
    #expect(bytes.range(of: Data("canary-secret".utf8)) == nil)
    let reopened = try LedgerStore(url: fixture.url, key: fixture.key)
    #expect(try reopened.bankAccessURL() == address)
    try reopened.setBankAccessURL(nil)
    #expect(try reopened.bankAccessURL() == nil)
}

@Test func legacyPlaidCredentialsAreQuarantinedAndExcludedFromBackups() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    #expect(try !store.hasLegacyPlaidConnection())
    try store.setSetting(Data("legacy".utf8), for: "bank.plaid.connection.v1")
    try store.setSetting(Data("retained".utf8), for: "unrelated")
    let destination = fixture.folder.appendingPathComponent("backup.sqlite")
    try store.backup(to: destination)
    let copy = try LedgerStore(url: destination, key: fixture.key)
    #expect(try !copy.hasLegacyPlaidConnection())
    #expect(try copy.setting("unrelated") == Data("retained".utf8))
    #expect(try store.hasLegacyPlaidConnection())
    try store.removeLegacyPlaidConnection()
    #expect(try !store.hasLegacyPlaidConnection())
}

@Test func closingTheStoreZeroesTheKeyAndRefusesFurtherUse() throws {
    let fixture = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let store = try LedgerStore(url: fixture.url, key: fixture.key)
    try store.merge(LedgerSnapshot(accounts: [fixture.account], transactions: [fixture.transaction]))
    store.close()
    #expect(throws: (any Error).self) { _ = try store.snapshot() }
    #expect(throws: (any Error).self) { try store.backup(to: fixture.folder.appendingPathComponent("copy.sqlite")) }
    // The same key still opens the file: closing wipes memory, not the ledger.
    #expect(try LedgerStore(url: fixture.url, key: fixture.key).snapshot().transactions.count == 1)
}

@Test func secretBytesAreZeroAfterWipeAndCannotBeReadAgain() throws {
    let secret = SecretBytes(Data(repeating: 0xA5, count: 32))
    #expect(try secret.withData { $0 } == Data(repeating: 0xA5, count: 32))
    secret.wipe()
    #expect(secret.isWiped)
    #expect(secret.rawBytesForTesting() == Array(repeating: 0, count: 32))
    #expect(throws: SecretBytesError.self) { _ = try secret.withData { $0.count } }
}

@Test func failedSecondDocumentRollsBackRowsCoverageAndProvenanceOnReopen() throws {
    let f = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let initial = LedgerSnapshot(accounts: [f.account])
    // The shared fixture deliberately exercises raw sub-cent persistence.
    // This test must reach the second SQLite write with two valid statements.
    var posting = f.transaction
    posting.amount = try #require(Decimal(string: "-10000000000.01"))
    let doc = LedgerSnapshot(accounts: [f.account], transactions: [posting])
    let valid = StatementEvidence(digest: "valid", snapshot: doc,
                                  intervals: [.init(accountID: f.account.id, firstDay: f.date, lastDay: f.date)])
    let fault = StatementEvidence(digest: "fault", snapshot: doc)
    #expect(valid.validStructure && fault.validStructure)
    do {
        let store = try LedgerStore(url: f.url, key: f.key)
        try store.merge(initial)
        try store.queue.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER stop_write BEFORE INSERT ON statementDocument
                WHEN NEW.digest = 'fault' BEGIN SELECT RAISE(ABORT, 'injected write failure'); END
                """)
        }
        #expect(throws: DatabaseError.self) { try store.importDocuments([valid, fault], group: UUID()) }
        store.close()
    }
    let store = try LedgerStore(url: f.url, key: f.key)
    defer { store.close() }
    try store.verifyIntegrity()
    #expect(try store.snapshot() == initial)
    #expect(try store.documentDigests().isEmpty)
    #expect(try store.overlay().evidence.intervals.isEmpty)
    #expect(try store.imports().count == 1)
    #expect(try store.importDocuments([valid], group: UUID()) == 1)
}

@Test func damagedAmountNeverDecodesAsANumericPrefix() throws {
    for text in ["12abc", "0.95 trailing text", "1e", "1.2.3", "1,234.00", "1\u{0}2"] {
        #expect(throws: LedgerStoreError.corruptLedger) { try LedgerStore.decode(text) }
    }
}

@Test func sqliteFullDuringAnImportLeavesTheLastCommittedSnapshotUsable() throws {
    let f = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let initial = LedgerSnapshot(accounts: [f.account], transactions: [f.transaction])
    do {
        let store = try LedgerStore(url: f.url, key: f.key)
        try store.merge(initial)
        // Limit only this disposable connection. The previous pages still fit.
        try store.queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA max_page_count = 1") }
        var draft = initial
        draft.accounts[0].balance = -1
        draft.transactions[0].merchant = String(repeating: "x", count: 512 * 1024)
        do {
            try store.merge(draft)
            Issue.record("The write exceeded the test page quota")
        } catch let error as DatabaseError {
            #expect(error.resultCode == .SQLITE_FULL)
        }
        #expect(try store.snapshot() == initial)
        store.close()
    }
    let reopened = try LedgerStore(url: f.url, key: f.key)
    defer { reopened.close() }
    try reopened.verifyIntegrity()
    #expect(try reopened.imports().count == 1)
    #expect(try reopened.snapshot() == initial)
}

@Test func encryptedReviewDraftSurvivesReopenAndFailedPostingWithoutChangingReports() throws {
    let f = LedgerFixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let draft = StatementDraft(digest: "source", kind: .checking, institution: "Test", suffix: nil,
                               currency: "USD", start: nil, end: f.date, opening: 300, closing: 250,
                               rows: [.init(date: f.date, merchant: "Private Draft Canary", amount: -49, category: "Other")])
    do {
        let store = try LedgerStore(url: f.url, key: f.key)
        #expect(try store.importDocuments([], group: UUID(), drafts: [draft, draft]) == 0)
        #expect(try store.snapshot() == LedgerSnapshot())
        #expect(try store.imports().isEmpty)
        #expect(try store.documentDigests().isEmpty)
        store.close()
    }
    #expect(try Data(contentsOf: f.url).range(of: Data("Private Draft Canary".utf8)) == nil)
    let store = try LedgerStore(url: f.url, key: f.key)
    #expect(try store.statementDrafts() == [draft])
    let group = UUID()
    let doc = StatementEvidence(digest: draft.id, snapshot: LedgerSnapshot(accounts: [f.account], transactions: [
        LedgerTransaction(id: "corrected", accountID: f.account.id, date: f.date, merchant: "Corrected", amount: -50, category: "Other")
    ]))
    try store.queue.write { db in
        try db.execute(sql: """
            CREATE TEMP TRIGGER fail_resolution BEFORE INSERT ON statementDocument
            BEGIN SELECT RAISE(ABORT, 'injected write failure'); END
            """)
    }
    #expect(throws: (any Error).self) { try store.importDocuments([doc], group: group, resolving: draft.id) }
    #expect(try store.statementDrafts() == [draft])
    #expect(try store.snapshot() == LedgerSnapshot())
    try store.queue.write { db in try db.execute(sql: "DROP TRIGGER fail_resolution") }
    #expect(try store.importDocuments([doc], group: group, resolving: draft.id) == 1)
    #expect(throws: (any Error).self) { try store.importDocuments([doc], group: group, resolving: draft.id) }
    #expect(try store.importDocuments([], group: group, drafts: [draft]) == 0)
    #expect(try store.statementDrafts().isEmpty)
    #expect(try store.imports().count == 1)
    try store.undoDocuments(group)
    #expect(try store.snapshot() == LedgerSnapshot())
    _ = try store.importDocuments([], group: group, drafts: [draft])
    try store.discardDraft(draft.id)
    #expect(try store.statementDrafts().isEmpty)
}
