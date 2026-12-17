import Foundation
import GRDB
import FinanceCore

/// The ledger's rows are derived from what each import reported, so any import can be undone exactly.
///
/// For every key, the row shown is the one the import rules choose among the remaining reports:
/// an account's latest report by date, a posted transaction over a pending one, and otherwise
/// the most recent import. Merging applies the same rules one import at a time.
extension LedgerStore {
    /// Records an import and merges it into the ledger as one transaction. Returns the import's ID,
    /// or nil when the snapshot is empty.
    @discardableResult
    public func merge(_ snapshot: LedgerSnapshot, source: ImportSource = ImportSource(.statement, label: "Import"),
                      now: Date = Date()) throws -> UUID? {
        guard !snapshot.accounts.isEmpty || !snapshot.transactions.isEmpty || !snapshot.balances.isEmpty else { return nil }
        let id = UUID()
        try queue.write { db in try LedgerHistory.record(snapshot, id: id, source: source, at: now, db: db) }
        return id
    }

    /// Every import, most recent first.
    public func imports() throws -> [ImportRecord] {
        try queue.read { db in try LedgerHistory.records(db) }
    }

    /// Removes what only this import reported and shows the rest as other imports reported it.
    public func undoImport(_ id: UUID) throws -> UndoSummary {
        try queue.write { db in try LedgerHistory.undo(id.uuidString, db: db) }
    }

    /// Adds a transaction the person entered by hand to an account already in the ledger.
    public func addTransaction(_ transaction: LedgerTransaction, now: Date = Date()) throws {
        try queue.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM account WHERE id = ?)", arguments: [transaction.accountID]) == true,
                  try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM ledgerTransaction WHERE accountID = ? AND id = ?)",
                                    arguments: [transaction.accountID, transaction.id]) == false else {
                throw LedgerStoreError.invalidReference
            }
            try LedgerHistory.record(LedgerSnapshot(transactions: [transaction]), id: UUID(),
                                     source: ImportSource(.manual, label: "Added by hand"), at: now, db: db)
        }
    }

    /// Whether only the person, and no import, reported this transaction.
    public func isManual(_ key: TransactionKey) throws -> Bool {
        try queue.read { db in try LedgerHistory.manualBatches(of: key, db: db) != nil }
    }

    /// Changes a hand-entered transaction. Imported transactions take edits instead, so a later import can't undo them.
    public func updateManualTransaction(_ transaction: LedgerTransaction) throws {
        try queue.write { db in
            let key = TransactionKey(transaction)
            guard let batches = try LedgerHistory.manualBatches(of: key, db: db) else { throw LedgerStoreError.notManual }
            try LedgerHistory.requireManualAmount(transaction.amount, accountID: key.accountID, db: db)
            for batch in batches {
                try db.execute(sql: """
                    UPDATE transactionReport SET date = ?, merchant = ?, amount = ?, category = ?, isPending = ?
                    WHERE batchID = ? AND accountID = ? AND id = ?
                    """, arguments: [transaction.date.timeIntervalSinceReferenceDate, transaction.merchant,
                                     try Self.encode(transaction.amount), transaction.category, transaction.isPending,
                                     batch, key.accountID, key.transactionID])
            }
            _ = try LedgerHistory.resolveTransaction(key, db: db)
        }
    }

    /// Deletes a hand-entered transaction with its edits.
    public func deleteManualTransaction(_ key: TransactionKey) throws {
        try queue.write { db in
            guard let batches = try LedgerHistory.manualBatches(of: key, db: db) else { throw LedgerStoreError.notManual }
            for batch in batches { _ = try LedgerHistory.undo(batch, db: db) }
        }
    }

    /// Deletes an account with its transactions, balances, edits and import history.
    /// A later import that includes the account adds it again.
    public func deleteAccount(_ id: String) throws {
        try queue.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM account WHERE id = ?)", arguments: [id]) == true else {
                throw LedgerStoreError.invalidReference
            }
            try db.execute(sql: "DELETE FROM plaidCursor WHERE linkID IN (SELECT linkID FROM plaidAccount WHERE accountID = ?)",
                           arguments: [id])
            for statement in ["DELETE FROM transactionReport WHERE accountID = ?", "DELETE FROM balanceReport WHERE accountID = ?",
                              "DELETE FROM accountReport WHERE id = ?", "DELETE FROM ledgerTransaction WHERE accountID = ?",
                              "DELETE FROM accountBalance WHERE accountID = ?", "DELETE FROM account WHERE id = ?"] {
                try db.execute(sql: statement, arguments: [id])
            }
            try LedgerHistory.dropEmptyBatches(db)
        }
    }
}

enum LedgerHistory {
    // MARK: Schema v3

    static func migrateV3(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE importBatch (
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                kind TEXT NOT NULL,
                label TEXT NOT NULL,
                importedAt REAL NOT NULL
            );
            CREATE TABLE accountReport (
                batchID TEXT NOT NULL REFERENCES importBatch(id) ON DELETE CASCADE,
                id TEXT NOT NULL,
                name TEXT NOT NULL,
                institution TEXT NOT NULL,
                kind TEXT NOT NULL,
                currency TEXT NOT NULL,
                balance TEXT NOT NULL,
                asOf REAL NOT NULL,
                PRIMARY KEY (batchID, id)
            );
            CREATE INDEX accountReportByAccount ON accountReport(id);
            CREATE TABLE transactionReport (
                batchID TEXT NOT NULL REFERENCES importBatch(id) ON DELETE CASCADE,
                accountID TEXT NOT NULL,
                id TEXT NOT NULL,
                date REAL NOT NULL,
                merchant TEXT NOT NULL,
                amount TEXT NOT NULL,
                category TEXT NOT NULL,
                isPending INTEGER NOT NULL,
                PRIMARY KEY (batchID, accountID, id)
            );
            CREATE INDEX transactionReportByRow ON transactionReport(accountID, id);
            CREATE TABLE balanceReport (
                batchID TEXT NOT NULL REFERENCES importBatch(id) ON DELETE CASCADE,
                accountID TEXT NOT NULL,
                date REAL NOT NULL,
                amount TEXT NOT NULL,
                PRIMARY KEY (batchID, accountID, date)
            );
            CREATE INDEX balanceReportByRow ON balanceReport(accountID, date);
            """)
        // Rows from before import history belong to one earlier import, so later imports stay undoable.
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM account)") == true else { return }
        let batch = UUID().uuidString
        try db.execute(sql: "INSERT INTO importBatch (id, kind, label, importedAt) VALUES (?, ?, 'Before import history', ?)",
                       arguments: [batch, ImportSource.Kind.earlier.rawValue, Date().timeIntervalSinceReferenceDate])
        for statement in ["INSERT INTO accountReport SELECT ?, id, name, institution, kind, currency, balance, asOf FROM account",
                          "INSERT INTO transactionReport SELECT ?, accountID, id, date, merchant, amount, category, isPending FROM ledgerTransaction",
                          "INSERT INTO balanceReport SELECT ?, accountID, date, amount FROM accountBalance"] {
            try db.execute(sql: statement, arguments: [batch])
        }
    }

    // MARK: Recording

    static func requireManualAmount(_ amount: Decimal, accountID: String, db: Database) throws {
        guard let code = try String.fetchOne(db, sql: "SELECT currency FROM account WHERE id = ?", arguments: [accountID]) else {
            throw LedgerStoreError.invalidReference
        }
        guard CurrencyPrecision.isExact(amount, currency: code) else { throw LedgerStoreError.invalidAmount }
    }

    static func record(_ snapshot: LedgerSnapshot, id: UUID, source: ImportSource, at date: Date, db: Database) throws {
        let batch = id.uuidString
        try db.execute(sql: "INSERT INTO importBatch (id, kind, label, importedAt) VALUES (?, ?, ?, ?)",
                       arguments: [batch, source.kind.rawValue, source.label, date.timeIntervalSinceReferenceDate])
        for account in snapshot.accounts {
            if source.kind == .manual {
                guard CurrencyPrecision.isExact(account.balance, currency: account.currency) else {
                    throw LedgerStoreError.invalidAmount
                }
                if let prior = try String.fetchOne(db, sql: "SELECT currency FROM account WHERE id = ?", arguments: [account.id]),
                   prior.uppercased() != account.currency.uppercased() { throw LedgerStoreError.invalidReference }
            }
            let values: [(any DatabaseValueConvertible)?] = [batch, account.id, account.name, account.institution, account.kind.rawValue,
                                              account.currency, try LedgerStore.encode(account.balance),
                                              account.asOf.timeIntervalSinceReferenceDate]
            // An older statement can extend history without rewinding today's balance.
            try db.execute(sql: """
                INSERT INTO accountReport (batchID, id, name, institution, kind, currency, balance, asOf) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(batchID, id) DO UPDATE SET name = excluded.name, institution = excluded.institution, kind = excluded.kind,
                    currency = excluded.currency, balance = excluded.balance, asOf = excluded.asOf
                WHERE excluded.asOf >= accountReport.asOf
                """, arguments: StatementArguments(values))
            try db.execute(sql: """
                INSERT INTO account (id, name, institution, kind, currency, balance, asOf) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, institution = excluded.institution, kind = excluded.kind,
                    currency = excluded.currency, balance = excluded.balance, asOf = excluded.asOf
                WHERE excluded.asOf >= account.asOf
                """, arguments: StatementArguments(values.dropFirst()))
        }
        // Preserve only intervals explicitly supplied with the source. A sync
        // request's date range says nothing about what the bank actually returned.
        for interval in snapshot.statementIntervals ?? [] {
            guard snapshot.accounts.contains(where: { $0.id == interval.accountID }) else { throw LedgerStoreError.invalidReference }
            try db.execute(sql: "INSERT INTO statementCoverage VALUES (?, ?, ?, ?)",
                           arguments: [batch, interval.accountID, interval.firstDay.timeIntervalSinceReferenceDate,
                                       interval.lastDay.timeIntervalSinceReferenceDate])
        }
        for row in snapshot.transactions {
            if source.kind == .manual { try requireManualAmount(row.amount, accountID: row.accountID, db: db) }
            let values: [(any DatabaseValueConvertible)?] = [batch, row.accountID, row.id, row.date.timeIntervalSinceReferenceDate, row.merchant,
                                              try LedgerStore.encode(row.amount), row.category, row.isPending]
            // A pending transaction never replaces the posted one.
            try db.execute(sql: """
                INSERT INTO transactionReport (batchID, accountID, id, date, merchant, amount, category, isPending) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(batchID, accountID, id) DO UPDATE SET date = excluded.date, merchant = excluded.merchant,
                    amount = excluded.amount, category = excluded.category, isPending = excluded.isPending
                WHERE transactionReport.isPending OR NOT excluded.isPending
                """, arguments: StatementArguments(values))
            try db.execute(sql: """
                INSERT INTO ledgerTransaction (accountID, id, date, merchant, amount, category, isPending) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(accountID, id) DO UPDATE SET date = excluded.date, merchant = excluded.merchant, amount = excluded.amount,
                    category = excluded.category, isPending = excluded.isPending
                WHERE ledgerTransaction.isPending OR NOT excluded.isPending
                """, arguments: StatementArguments(values.dropFirst()))
        }
        for balance in snapshot.balances {
            if source.kind == .manual { try requireManualAmount(balance.amount, accountID: balance.accountID, db: db) }
            let values: [(any DatabaseValueConvertible)?] = [batch, balance.accountID, balance.date.timeIntervalSinceReferenceDate,
                                              try LedgerStore.encode(balance.amount)]
            try db.execute(sql: """
                INSERT INTO balanceReport (batchID, accountID, date, amount) VALUES (?, ?, ?, ?)
                ON CONFLICT(batchID, accountID, date) DO UPDATE SET amount = excluded.amount
                """, arguments: StatementArguments(values))
            try db.execute(sql: """
                INSERT INTO accountBalance (accountID, date, amount) VALUES (?, ?, ?)
                ON CONFLICT(accountID, date) DO UPDATE SET amount = excluded.amount
                """, arguments: StatementArguments(values.dropFirst()))
        }
    }

    // MARK: Reading

    static func records(_ db: Database) throws -> [ImportRecord] {
        var accounts: [String: [String]] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT batchID, id FROM accountReport UNION SELECT batchID, accountID FROM transactionReport ORDER BY 1, 2
            """) {
            accounts[row[0], default: []].append(row[1])
        }
        return try Row.fetchAll(db, sql: """
            SELECT b.id, b.kind, b.label, b.importedAt,
                (SELECT COUNT(*) FROM transactionReport r WHERE r.batchID = b.id) AS total,
                (SELECT COUNT(*) FROM transactionReport r WHERE r.batchID = b.id AND NOT EXISTS (
                    SELECT 1 FROM transactionReport o WHERE o.accountID = r.accountID AND o.id = r.id AND o.batchID <> r.batchID
                )) AS exclusive,
                (SELECT MIN(date) FROM transactionReport r WHERE r.batchID = b.id) AS firstDate,
                (SELECT MAX(date) FROM transactionReport r WHERE r.batchID = b.id) AS lastDate
            FROM importBatch b ORDER BY b.seq DESC
            """).map { row in
            guard let id = UUID(uuidString: row["id"]), let kind = ImportSource.Kind(rawValue: row["kind"]) else {
                throw LedgerStoreError.corruptLedger
            }
            let first: Double? = row["firstDate"]
            let last: Double? = row["lastDate"]
            return ImportRecord(id: id, source: ImportSource(kind, label: row["label"]),
                                importedAt: Date(timeIntervalSinceReferenceDate: row["importedAt"]),
                                accountIDs: accounts[row["id"]] ?? [], transactionCount: row["total"], exclusiveCount: row["exclusive"],
                                firstDate: first.map(Date.init(timeIntervalSinceReferenceDate:)),
                                lastDate: last.map(Date.init(timeIntervalSinceReferenceDate:)))
        }
    }

    /// The hand-entry batches that reported this transaction, when nothing else did.
    static func manualBatches(of key: TransactionKey, db: Database) throws -> [String]? {
        let rows = try Row.fetchAll(db, sql: """
            SELECT b.id, b.kind FROM transactionReport r JOIN importBatch b ON b.id = r.batchID WHERE r.accountID = ? AND r.id = ?
            """, arguments: [key.accountID, key.transactionID])
        guard !rows.isEmpty, rows.allSatisfy({ ($0["kind"] as String) == ImportSource.Kind.manual.rawValue }) else { return nil }
        return rows.map { $0["id"] }
    }

    // MARK: Undo

    static func undo(_ batch: String, db: Database) throws -> UndoSummary {
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM importBatch WHERE id = ?)", arguments: [batch]) == true else {
            throw LedgerStoreError.unknownImport
        }
        let accounts = try String.fetchAll(db, sql: """
            SELECT id FROM accountReport WHERE batchID = ?1 UNION SELECT accountID FROM transactionReport WHERE batchID = ?1
            UNION SELECT accountID FROM balanceReport WHERE batchID = ?1
            """, arguments: [batch])
        let transactions = try Row.fetchAll(db, sql: """
            SELECT accountID, id FROM transactionReport WHERE batchID = ?1
            UNION SELECT accountID, id FROM plaidRemoval WHERE batchID = ?1
            """, arguments: [batch])
            .map { TransactionKey(accountID: $0["accountID"], transactionID: $0["id"]) }
        let balances = try Row.fetchAll(db, sql: "SELECT accountID, date FROM balanceReport WHERE batchID = ?", arguments: [batch])
            .map { (account: $0["accountID"] as String, date: $0["date"] as Double) }
        let removedEdits = try PlaidRemovedEdits.pending(batch, db: db)
        // Removing any acknowledged update makes a later incremental cursor unsafe.
        try db.execute(sql: "DELETE FROM plaidCursor WHERE linkID IN (SELECT linkID FROM plaidBatch WHERE batchID = ?)",
                       arguments: [batch])
        try db.execute(sql: "DELETE FROM importBatch WHERE id = ?", arguments: [batch])

        var summary = UndoSummary()
        for key in transactions {
            switch try resolveTransaction(key, db: db) {
            case .removed: summary.removedTransactions += 1
            case .changed: summary.revertedTransactions += 1
            case .unchanged: break
            }
        }
        for balance in balances {
            if let amount = try String.fetchOne(db, sql: """
                SELECT r.amount FROM balanceReport r JOIN importBatch b ON b.id = r.batchID
                WHERE r.accountID = ? AND r.date = ? ORDER BY b.seq DESC LIMIT 1
                """, arguments: [balance.account, balance.date]) {
                try db.execute(sql: "UPDATE accountBalance SET amount = ? WHERE accountID = ? AND date = ?",
                               arguments: [amount, balance.account, balance.date])
            } else {
                try db.execute(sql: "DELETE FROM accountBalance WHERE accountID = ? AND date = ?", arguments: [balance.account, balance.date])
            }
        }
        for account in accounts {
            if let report = try Row.fetchOne(db, sql: """
                SELECT r.* FROM accountReport r JOIN importBatch b ON b.id = r.batchID
                WHERE r.id = ? ORDER BY r.asOf DESC, b.seq DESC LIMIT 1
                """, arguments: [account]) {
                try db.execute(sql: """
                    UPDATE account SET name = ?, institution = ?, kind = ?, currency = ?, balance = ?, asOf = ? WHERE id = ?
                    """, arguments: [report["name"], report["institution"], report["kind"], report["currency"],
                                     report["balance"], report["asOf"], account])
            } else if try Bool.fetchOne(db, sql: """
                SELECT NOT EXISTS (SELECT 1 FROM ledgerTransaction WHERE accountID = ?1)
                   AND NOT EXISTS (SELECT 1 FROM accountBalance WHERE accountID = ?1)
                """, arguments: [account]) == true {
                // An account another import still has rows for stays, as it was last reported.
                try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [account])
                summary.removedAccounts += 1
            }
        }
        // Revalidate transfers only after undo has restored both postings,
        // their account currencies, splits and personal corrections.
        for (key, edits) in removedEdits { try edits.restore(key, db: db) }
        for (_, edits) in removedEdits { try edits.restoreTransfers(db: db) }
        return summary
    }

    enum Resolution { case unchanged, changed, removed }

    static func resolveTransaction(_ key: TransactionKey, db: Database) throws -> Resolution {
        let arguments: StatementArguments = [key.accountID, key.transactionID]
        let current = try Row.fetchOne(db, sql: "SELECT date, merchant, amount, category, isPending FROM ledgerTransaction WHERE accountID = ? AND id = ?",
                                       arguments: arguments)
        guard let report = try Row.fetchOne(db, sql: """
            SELECT r.date, r.merchant, r.amount, r.category, r.isPending FROM transactionReport r JOIN importBatch b ON b.id = r.batchID
            WHERE r.accountID = ? AND r.id = ? AND NOT EXISTS (
                SELECT 1 FROM plaidRemoval d WHERE d.priorBatchID = r.batchID AND d.accountID = r.accountID AND d.id = r.id
            ) ORDER BY r.isPending, b.seq DESC LIMIT 1
            """, arguments: arguments) else {
            try db.execute(sql: "DELETE FROM ledgerTransaction WHERE accountID = ? AND id = ?", arguments: arguments)
            return current == nil ? .unchanged : .removed
        }
        guard current != report else { return .unchanged }
        try db.execute(sql: """
            INSERT INTO ledgerTransaction(accountID, id, date, merchant, amount, category, isPending)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(accountID, id) DO UPDATE SET date = excluded.date, merchant = excluded.merchant,
                amount = excluded.amount, category = excluded.category, isPending = excluded.isPending
            """, arguments: [key.accountID, key.transactionID, report["date"], report["merchant"], report["amount"],
                             report["category"], report["isPending"]])
        return .changed
    }

    static func dropEmptyBatches(_ db: Database) throws {
        try db.execute(sql: """
            DELETE FROM importBatch WHERE NOT EXISTS (SELECT 1 FROM accountReport WHERE batchID = importBatch.id)
                AND NOT EXISTS (SELECT 1 FROM transactionReport WHERE batchID = importBatch.id)
                AND NOT EXISTS (SELECT 1 FROM balanceReport WHERE batchID = importBatch.id)
                AND NOT EXISTS (SELECT 1 FROM plaidRemoval WHERE batchID = importBatch.id)
            """)
    }
}
