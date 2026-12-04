import Foundation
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
