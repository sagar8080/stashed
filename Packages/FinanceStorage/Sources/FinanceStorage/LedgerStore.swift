import Foundation
import GRDB
import FinanceCore

/// One serialized database queue per open ledger. Each import commits as a single transaction.
public final class LedgerStore: Sendable {
    private let database: DatabaseQueue
    /// Held in memory Stashed can zero, so locking leaves no copy of the key behind.
    private let key: SecretBytes

    /// The open database. Throws once the store is closed, so work that outlives a lock
    /// fails cleanly instead of reading the ledger.
    var queue: DatabaseQueue {
        get throws {
            guard !key.isWiped else { throw LedgerStoreError.closed }
            return database
        }
    }

    public init(url: URL, key: Data) throws {
        guard key.count == 32 else { throw LedgerStoreError.invalidKey }
        try LedgerFiles.prepare(url)
        let secret = SecretBytes(key)
        self.key = secret
        database = try DatabaseQueue(path: url.path, configuration: Self.configuration(key: secret))
        try Self.migrator.migrate(database)
    }

    /// Overwrites the key with zeros and refuses any further use. Locking calls this.
    /// The connection itself closes when the last reference goes, so a read already under way
    /// finishes instead of crashing; SQLCipher's memory security zeroes its own copies.
    public func close() {
        key.wipe()
    }

    private static func configuration(key: SecretBytes) -> Configuration {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in
            try key.withData { try db.usePassphrase($0) }
            try db.execute(sql: "PRAGMA cipher_memory_security = ON")
            guard try Int.fetchOne(db, sql: "PRAGMA cipher_status") == 1 else {
                throw LedgerStoreError.encryptionUnavailable
            }
            guard try Int.fetchOne(db, sql: "PRAGMA cipher_memory_security") == 1 else {
                throw LedgerStoreError.memoryProtectionUnavailable
            }
            // Keep temporary sorting and materialization data in memory. Journaling stays enabled.
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
        }
        return configuration
    }

    public func verifyIntegrity() throws {
        try queue.read { db in
            guard try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"],
                  try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else {
                throw LedgerStoreError.corruptLedger
            }
        }
    }

    /// Copies the ledger to a new file encrypted with the same key, then checks the copy.
    /// The destination must not exist.
    public func backup(to url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw LedgerStoreError.unsafeFile }
        try LedgerFiles.prepare(url)
        let destination = try DatabaseQueue(path: url.path, configuration: Self.configuration(key: key))
        try queue.backup(to: destination)
        // Early builds kept direct Plaid credentials in the ledger. Never
        // carry them to another device, even in a new encrypted backup.
        try destination.write { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
            try db.execute(sql: "DELETE FROM setting WHERE name = ?", arguments: [Self.legacyPlaidSetting])
        }
        try destination.read { db in
            guard try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok" else { throw LedgerStoreError.corruptLedger }
        }
        try destination.close()
    }

    #if DEBUG
    /// Debug verification never migrates the source ledger or writes a copy to disk.
    public init(checkingCopyOf url: URL, key: Data) throws {
        guard key.count == 32 else { throw LedgerStoreError.invalidKey }
        let secret = SecretBytes(key)
        self.key = secret
        var sourceConfig = Self.configuration(key: secret)
        sourceConfig.readonly = true
        let source = try DatabaseQueue(path: url.path, configuration: sourceConfig)
        defer { try? source.close() }
        database = try DatabaseQueue(configuration: Self.configuration(key: secret))
        try source.backup(to: database)
        try Self.migrator.migrate(database)
        try verifyIntegrity()
    }

    /// Opens a ledger at an earlier schema version so tests can prepare migration inputs.
    static func openForTesting(url: URL, key: Data, upTo migration: String) throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: url.path, configuration: configuration(key: SecretBytes(key)))
        try migrator.migrate(queue, upTo: migration)
        return queue
    }
    #endif

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-ledger") { db in
            try db.execute(sql: """
                CREATE TABLE account (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    institution TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    currency TEXT NOT NULL,
                    balance TEXT NOT NULL,
                    asOf REAL NOT NULL
                );
                CREATE TABLE ledgerTransaction (
                    accountID TEXT NOT NULL REFERENCES account(id),
                    id TEXT NOT NULL,
                    date REAL NOT NULL,
                    merchant TEXT NOT NULL,
                    amount TEXT NOT NULL,
                    category TEXT NOT NULL,
                    isPending INTEGER NOT NULL,
                    PRIMARY KEY (accountID, id)
                );
                CREATE INDEX transactionDate ON ledgerTransaction(date, accountID);
                CREATE TABLE accountBalance (
                    accountID TEXT NOT NULL REFERENCES account(id),
                    date REAL NOT NULL,
                    amount TEXT NOT NULL,
                    PRIMARY KEY (accountID, date)
                );
                CREATE TABLE setting (
                    name TEXT PRIMARY KEY NOT NULL,
                    data BLOB NOT NULL
                );
                """)
        }
        // Budgets, goals, cards, category edits and sync state move out of the "workspace.v1" document.
        migrator.registerMigration("v2-workspace") { db in try WorkspaceTables.migrateV2(db) }
        // Import history makes every import undoable; edits, rules, splits and transfers sit on top.
        migrator.registerMigration("v3-history") { db in
            try LedgerHistory.migrateV3(db)
            try LedgerEdits.migrateV3(db)
        }
        migrator.registerMigration("v4-evidence") { db in
            try db.execute(sql: """
                ALTER TABLE transactionSplit ADD COLUMN stableID TEXT;
                UPDATE transactionSplit SET stableID = lower(hex(randomblob(16)));
                CREATE UNIQUE INDEX stableSplit ON transactionSplit(stableID);
                CREATE TABLE statementDocument (
                    digest TEXT PRIMARY KEY, batchID TEXT UNIQUE NOT NULL REFERENCES importBatch(id) ON DELETE CASCADE,
                    groupID TEXT NOT NULL
                );
                CREATE TABLE statementSuffix (
                    batchID TEXT NOT NULL REFERENCES importBatch(id) ON DELETE CASCADE,
                    accountID TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                    suffix TEXT NOT NULL, PRIMARY KEY(batchID, accountID)
                );
                CREATE TABLE statementCoverage (
                    batchID TEXT NOT NULL REFERENCES importBatch(id) ON DELETE CASCADE,
                    accountID TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                    firstDay REAL NOT NULL, lastDay REAL NOT NULL CHECK(firstDay <= lastDay),
                    PRIMARY KEY(batchID, accountID, firstDay)
                );
                CREATE TABLE accountOwnership (
                    accountID TEXT PRIMARY KEY REFERENCES account(id) ON DELETE CASCADE, ownership TEXT NOT NULL
                );
                CREATE TABLE economicOverride (
                    accountID TEXT NOT NULL, transactionID TEXT NOT NULL, splitID TEXT NOT NULL DEFAULT '',
                    kind TEXT NOT NULL, PRIMARY KEY(accountID, transactionID, splitID),
                    FOREIGN KEY(accountID, transactionID) REFERENCES ledgerTransaction(accountID,id) ON DELETE CASCADE
                );
                """)
        }
        migrator.registerMigration("v5-statement-review") { db in
            try db.execute(sql: """
                CREATE TABLE statementDraft (
                    digest TEXT PRIMARY KEY NOT NULL,
                    payload BLOB NOT NULL
                )
                """)
        }
        migrator.registerMigration("v6-plaid-sync") { db in try PlaidStorage.migrate(db) }
        return migrator
    }

    public func snapshot() throws -> LedgerSnapshot {
        try queue.read { db in try Self.readSnapshot(db) }
    }

    static func readSnapshot(_ db: Database) throws -> LedgerSnapshot {
        let accounts = try Row.fetchAll(db, sql: "SELECT * FROM account ORDER BY name, id").map { row in
            guard let kind = AccountKind(rawValue: row["kind"]) else { throw LedgerStoreError.corruptLedger }
            return FinancialAccount(
                id: row["id"], name: row["name"], institution: row["institution"],
                kind: kind, currency: row["currency"], balance: try Self.decode(row["balance"]),
                asOf: Date(timeIntervalSinceReferenceDate: row["asOf"])
            )
        }
        let transactions = try Row.fetchAll(db, sql: "SELECT * FROM ledgerTransaction ORDER BY date DESC, accountID, id").map { row in
            LedgerTransaction(
                id: row["id"], accountID: row["accountID"], date: Date(timeIntervalSinceReferenceDate: row["date"]),
                merchant: row["merchant"], amount: try Self.decode(row["amount"]),
                category: row["category"], isPending: row["isPending"]
            )
        }
        let balances = try Row.fetchAll(db, sql: "SELECT * FROM accountBalance ORDER BY date, accountID").map { row in
            AccountBalance(accountID: row["accountID"], date: Date(timeIntervalSinceReferenceDate: row["date"]), amount: try Self.decode(row["amount"]))
        }
        return LedgerSnapshot(accounts: accounts, transactions: transactions, balances: balances)
    }

    public func setting(_ name: String) throws -> Data? {
        try queue.read { db in
            try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [name])
        }
    }

    /// The SimpleFIN access URL. It carries the bank connection's credentials, so it lives
    /// inside the encrypted ledger and is readable only while the ledger is unlocked.
    public func bankAccessURL() throws -> String? {
        guard let data = try setting(Self.bankAccessSetting) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { throw LedgerStoreError.corruptLedger }
        return text
    }

    public func setBankAccessURL(_ value: String?) throws {
        if let value { try setSetting(Data(value.utf8), for: Self.bankAccessSetting); return }
        try queue.write { db in
            try db.execute(sql: "DELETE FROM setting WHERE name = ?", arguments: [Self.bankAccessSetting])
        }
    }

    private static let bankAccessSetting = "bank.simplefin.accessURL.v1"

    // Legacy credentials are quarantined. The app may check for their
    // existence and remove them, but never uses them to connect or sync.
    private static let legacyPlaidSetting = "bank.plaid.connection.v1"

    public func hasLegacyPlaidConnection() throws -> Bool {
        try queue.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM setting WHERE name = ?)",
                              arguments: [Self.legacyPlaidSetting]) == true
        }
    }

    public func removeLegacyPlaidConnection() throws {
        try queue.write { db in
            try db.execute(sql: "PRAGMA secure_delete = ON")
            try db.execute(sql: "DELETE FROM setting WHERE name = ?", arguments: [Self.legacyPlaidSetting])
        }
    }

    public func setSetting(_ data: Data, for name: String) throws {
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO setting (name, data) VALUES (?, ?)
                ON CONFLICT(name) DO UPDATE SET data = excluded.data
                """, arguments: [name, data])
        }
    }

    // SQLite numeric affinity would round values through binary floating point.
    static func encode(_ value: Decimal) throws -> String {
        guard !value.isNaN else { throw LedgerStoreError.invalidAmount }
        var decimal = value
        return NSDecimalString(&decimal, Locale(identifier: "en_US_POSIX"))
    }

    static func decode(_ text: String) throws -> Decimal {
        // Decimal(string:) accepts valid prefixes. Require every stored character
        // to belong to the exact base-ten representation written by encode.
        guard text.utf8.count <= 180, text.wholeMatch(of: /-?[0-9]+(?:\.[0-9]+)?/) != nil,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else {
            throw LedgerStoreError.corruptLedger
        }
        var normalized = text
        if normalized.contains(".") {
            while normalized.last == "0" { normalized.removeLast() }
            if normalized.last == "." { normalized.removeLast() }
        }
        guard try encode(value) == normalized || (normalized == "-0" && value == 0) else {
            throw LedgerStoreError.corruptLedger
        }
        return value
    }
}

public enum LedgerStoreError: LocalizedError {
    case invalidKey, encryptionUnavailable, invalidAmount, corruptLedger, unsafeFile, memoryProtectionUnavailable, invalidReference, closed
    case unknownImport, notManual, invalidSplit, invalidTransfer, invalidCategory

    public var errorDescription: String? {
        switch self {
        case .invalidKey: "The database key must contain 32 bytes."
        case .closed: "The ledger is locked."
        case .encryptionUnavailable: "SQLCipher encryption is unavailable."
        case .memoryProtectionUnavailable: "SQLCipher memory protection is unavailable."
        case .invalidAmount: "The ledger contains an invalid monetary amount."
        case .corruptLedger: "A stored ledger record could not be read."
        case .unsafeFile: "The ledger and its journal files must be regular files owned by this user."
        case .invalidReference: "That transaction or account isn’t in the ledger."
        case .unknownImport: "That import isn’t in the ledger’s history."
        case .notManual: "Only transactions entered by hand can be changed or deleted this way."
        case .invalidSplit: "A split needs two or more parts that add up exactly to the transaction."
        case .invalidTransfer: "A transfer needs money leaving one account and arriving in another."
        case .invalidCategory: "A category needs a name, and Transfer and Income categories keep theirs."
        }
    }
}
