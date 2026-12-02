import Foundation
import GRDB
import FinanceCore

/// One serialized database queue per open ledger. Each import commits as a single transaction.
public final class LedgerStore: Sendable {
    private let queue: DatabaseQueue

    public init(url: URL, key: Data) throws {
        guard key.count == 32 else { throw LedgerStoreError.invalidKey }
        try LedgerFiles.prepare(url)
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in
            try db.usePassphrase(key)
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
        queue = try DatabaseQueue(path: url.path, configuration: configuration)
        try Self.migrator.migrate(queue)
    }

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
        return migrator
    }

    public func merge(_ snapshot: LedgerSnapshot) throws {
        try queue.write { db in
            for account in snapshot.accounts {
                // An older statement can extend history without rewinding today's balance.
                try db.execute(sql: """
                    INSERT INTO account (id, name, institution, kind, currency, balance, asOf)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        name = excluded.name, institution = excluded.institution, kind = excluded.kind,
                        currency = excluded.currency, balance = excluded.balance, asOf = excluded.asOf
                    WHERE excluded.asOf >= account.asOf
                    """, arguments: [
                        account.id, account.name, account.institution, account.kind.rawValue,
                        account.currency, try Self.encode(account.balance), account.asOf.timeIntervalSinceReferenceDate
                    ])
            }
            for tx in snapshot.transactions {
                try db.execute(sql: """
                    INSERT INTO ledgerTransaction (accountID, id, date, merchant, amount, category, isPending)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(accountID, id) DO UPDATE SET
                        date = excluded.date, merchant = excluded.merchant, amount = excluded.amount,
                        category = excluded.category, isPending = excluded.isPending
                    WHERE ledgerTransaction.isPending OR NOT excluded.isPending
                    """, arguments: [
                        tx.accountID, tx.id, tx.date.timeIntervalSinceReferenceDate, tx.merchant,
                        try Self.encode(tx.amount), tx.category, tx.isPending
                    ])
            }
            for balance in snapshot.balances {
                try db.execute(sql: """
                    INSERT INTO accountBalance (accountID, date, amount) VALUES (?, ?, ?)
                    ON CONFLICT(accountID, date) DO UPDATE SET amount = excluded.amount
                    """, arguments: [balance.accountID, balance.date.timeIntervalSinceReferenceDate, try Self.encode(balance.amount)])
            }
        }
    }

    public func snapshot() throws -> LedgerSnapshot {
        try queue.read { db in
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
    }

    public func setting(_ name: String) throws -> Data? {
        try queue.read { db in
            try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [name])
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
    private static func encode(_ value: Decimal) throws -> String {
        guard !value.isNaN else { throw LedgerStoreError.invalidAmount }
        var decimal = value
        return NSDecimalString(&decimal, Locale(identifier: "en_US_POSIX"))
    }

    private static func decode(_ text: String) throws -> Decimal {
        guard let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else {
            throw LedgerStoreError.corruptLedger
        }
        return value
    }
}

public enum LedgerStoreError: LocalizedError {
    case invalidKey, encryptionUnavailable, invalidAmount, corruptLedger, unsafeFile, memoryProtectionUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidKey: "The database key must contain 32 bytes."
        case .encryptionUnavailable: "SQLCipher encryption is unavailable."
        case .memoryProtectionUnavailable: "SQLCipher memory protection is unavailable."
        case .invalidAmount: "The ledger contains an invalid monetary amount."
        case .corruptLedger: "A stored ledger record could not be read."
        case .unsafeFile: "The ledger and its journal files must be regular files owned by this user."
        }
    }
}
