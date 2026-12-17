import CryptoKit
import FinanceCore
import Foundation
import GRDB

/// Encrypted per-link metadata. This is committed with the exact acknowledged cursor.
public struct PlaidReceipt: Codable, Equatable, Sendable {
    public var committed: Date
    public var lastChange: Date?
    public var observedBalance: Date?
    public var bankSuccess: Date?
    public var bankFailure: Date?
    public var statusKnown: Bool
    public var attention: Bool
    public var revision: UUID
    public var added = 0
    public var changed = 0
    public var removed = 0
    public var matched = 0
    public var pending: [PlaidDelta.PendingCredit] = []
    public var accounts: Set<String> = []
    public var historyComplete = false

    public init(at: Date = Date(), success: Date? = nil, failure: Date? = nil, attention: Bool = false) {
        committed = at
        bankSuccess = success
        bankFailure = failure
        statusKnown = success != nil
        self.attention = attention
        revision = UUID()
    }

    static func key(_ link: String) -> String { "bank.sync.receipt." + link }

    static func read(_ link: String, _ db: Database) throws -> Self? {
        guard let bytes = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [key(link)]) else { return nil }
        return try JSONDecoder().decode(Self.self, from: bytes)
    }

    func save(_ link: String, _ db: Database) throws {
        try db.execute(sql: "INSERT INTO setting(name,data) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET data=excluded.data",
                       arguments: [Self.key(link), try JSONEncoder().encode(self)])
    }

    mutating func finish(_ delta: PlaidDelta, _ link: String, _ db: Database, changedLedger: Bool) throws {
        let old = try Self.read(link, db)
        committed = Date()
        revision = changedLedger ? UUID() : old?.revision ?? UUID()
        if bankSuccess == nil { bankSuccess = old?.bankSuccess }
        if bankFailure == nil { bankFailure = old?.bankFailure }
        observedBalance = delta.snapshot.accounts.map(\.asOf).max()
        accounts = Set(delta.snapshot.accounts.map(\.id))
        historyComplete = delta.historyComplete || (old?.historyComplete == true && accounts == old?.accounts)
        lastChange = added + changed + removed > 0 ? committed : old?.lastChange
        var credits = Dictionary((old?.pending ?? []).map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        for row in delta.pendingCredits ?? [] { credits[row.key] = row }
        for key in delta.removed { credits[key] = nil }
        for row in delta.snapshot.transactions { credits[TransactionKey(row)] = nil }
        pending = Array(credits.values.filter { accounts.contains($0.key.accountID) &&
            $0.date > committed.addingTimeInterval(-14 * 86400) }.sorted { $0.date > $1.date }.prefix(128))
        try save(link, db)
    }
}

extension LedgerStore {
    public func plaidReceipt(linkID: String) throws -> PlaidReceipt? {
        try queue.read { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM plaidCursor WHERE linkID = ?)", arguments: [linkID]) == true else { return nil }
            return try PlaidReceipt.read(linkID, db)
        }
    }

    public func clearPlaidReceipt(linkID: String) throws {
        _ = try queue.write { db in try db.execute(sql: "DELETE FROM setting WHERE name = ?", arguments: [PlaidReceipt.key(linkID)]) }
    }

    public func plaidCursor(linkID: String) throws -> String? {
        try queue.read { db in
            try String.fetchOne(db, sql: "SELECT cursor FROM plaidCursor WHERE linkID = ?", arguments: [linkID])
        }
    }

    public func plaidMapping(linkID: String) throws -> [String: String] {
        try queue.read { db in try PlaidStorage.mapping(linkID, db: db) }
    }

    /// The oldest retained posting for this link in each mapped local account.
    /// A statement or another link may contribute earlier rows to the same account.
    /// A reset cursor needs a fresh sync before this can anchor a history estimate.
    public func plaidFirstPostings(linkID: String) throws -> [String: Date] {
        try queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT r.accountID, MIN(t.date) AS firstPosting
                FROM plaidBatch b
                JOIN plaidCursor c ON c.linkID = b.linkID
                JOIN plaidReport r ON r.batchID = b.batchID
                JOIN plaidAccount a ON a.linkID = b.linkID AND a.sourceAccount = r.sourceAccount AND a.accountID = r.accountID
                JOIN ledgerTransaction t ON t.accountID = r.accountID AND t.id = r.id
                WHERE b.linkID = ? AND NOT t.isPending AND NOT EXISTS (
                    SELECT 1 FROM plaidRemoval d
                    WHERE d.priorBatchID = r.batchID AND d.accountID = r.accountID AND d.id = r.id
                )
                GROUP BY r.accountID
                """, arguments: [linkID])
            return Dictionary(uniqueKeysWithValues: rows.map {
                ($0["accountID"] as String, Date(timeIntervalSinceReferenceDate: $0["firstPosting"]))
            })
        }
    }

    /// Local postings backed by at least one active Plaid report. Disconnecting
    /// retains import history. A statement alone does not keep a removed binding.
    public func mappedPlaidKeys(linkID: String? = nil) throws -> Set<TransactionKey> {
        try queue.read { db in
            let reports = try Row.fetchCursor(db, sql: """
                SELECT DISTINCT r.accountID, r.id FROM plaidReport r
                JOIN ledgerTransaction t ON t.accountID = r.accountID AND t.id = r.id
                JOIN plaidBatch b ON r.batchID = b.batchID
                WHERE (? IS NULL OR b.linkID = ?) AND NOT t.isPending AND NOT EXISTS (
                    SELECT 1 FROM plaidRemoval d
                    WHERE d.priorBatchID = r.batchID AND d.accountID = r.accountID AND d.id = r.id
                )
                """, arguments: [linkID, linkID])
            var keys = Set<TransactionKey>()
            while let report = try reports.next() {
                try Task.checkCancellation()
                keys.insert(TransactionKey(accountID: report["accountID"], transactionID: report["id"]))
            }
            return keys
        }
    }

    /// A cursor acknowledges exactly the reports in the same encrypted database transaction.
    /// A previous read can be replayed, but cannot overwrite a later completed sync.
    /// Returns whether the ledger changed. Cursor-only updates need no new projection.
    @discardableResult
    public func applyPlaid(_ delta: PlaidDelta, linkID: String, expectedCursor: String?,
                           accountMapping: [String: String] = [:], categoryHistory: PlaidDelta? = nil, observation: PlaidReceipt = .init()) throws -> Bool {
        try Task.checkCancellation()
        guard !delta.isSandbox, !linkID.isEmpty, !linkID.lowercased().hasPrefix("sandbox:"), !delta.nextCursor.isEmpty else {
            throw PlaidImportError.conflict
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let fingerprint: Data
        do {
            var digest = SHA256()
            digest.update(data: try encoder.encode(delta))
            if let categoryHistory { digest.update(data: try encoder.encode(categoryHistory)) }
            fingerprint = Data(digest.finalize())
        }
        catch { throw PlaidImportError.conflict }
        return try queue.write { db in
            try Task.checkCancellation()
            var receipt = observation
            let prior = try Row.fetchOne(db, sql: "SELECT * FROM plaidCursor WHERE linkID = ?", arguments: [linkID])
            let cursor: String? = prior?["cursor"]
            let previous = prior.flatMap { $0["previous"] as String? }
            let signature: Data? = prior?["fingerprint"]
            if cursor == delta.nextCursor, fingerprint == signature, expectedCursor == previous || expectedCursor == cursor {
                let mapped = try PlaidStorage.mapping(linkID, db: db)
                guard accountMapping.allSatisfy({ mapped[$0.key] == $0.value }) else { throw PlaidImportError.conflict }
                try receipt.finish(delta, linkID, db, changedLedger: false)
                try Task.checkCancellation()
                return false
            }
            guard expectedCursor == cursor else { throw PlaidImportError.staleCursor }
            let changed = try PlaidStorage.apply(delta, link: linkID, requested: accountMapping, categoryHistory: categoryHistory, db: db, receipt: &receipt)
            try Task.checkCancellation()
            try db.execute(sql: """
                INSERT INTO plaidCursor(linkID, cursor, previous, fingerprint) VALUES (?, ?, ?, ?)
                ON CONFLICT(linkID) DO UPDATE SET cursor = excluded.cursor,
                    previous = excluded.previous, fingerprint = excluded.fingerprint
                """, arguments: [linkID, delta.nextCursor, expectedCursor, fingerprint])
            try Task.checkCancellation()
            try receipt.finish(delta, linkID, db, changedLedger: changed)
            try Task.checkCancellation()
            return changed
        }
    }
}

enum PlaidStorage {
    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE plaidCursor (
                linkID TEXT PRIMARY KEY NOT NULL, cursor TEXT NOT NULL, previous TEXT, fingerprint BLOB NOT NULL
            );
            CREATE TABLE plaidAccount (
                linkID TEXT NOT NULL, sourceAccount TEXT NOT NULL,
                accountID TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                PRIMARY KEY(linkID, sourceAccount), UNIQUE(linkID, accountID)
            );
            CREATE TABLE plaidBatch (
                batchID TEXT PRIMARY KEY NOT NULL REFERENCES importBatch(id) ON DELETE CASCADE, linkID TEXT NOT NULL
            );
            CREATE INDEX plaidBatchByLink ON plaidBatch(linkID);
            CREATE TABLE plaidReport (
                batchID TEXT NOT NULL REFERENCES plaidBatch(batchID) ON DELETE CASCADE,
                sourceAccount TEXT NOT NULL, sourceID TEXT NOT NULL,
                accountID TEXT NOT NULL, id TEXT NOT NULL,
                PRIMARY KEY(batchID, sourceAccount, sourceID),
                FOREIGN KEY(batchID, accountID, id) REFERENCES transactionReport(batchID, accountID, id)
                    ON UPDATE CASCADE ON DELETE CASCADE
            );
            CREATE INDEX plaidReportBySource ON plaidReport(sourceAccount, sourceID);
            CREATE TABLE plaidRemoval (
                batchID TEXT NOT NULL REFERENCES plaidBatch(batchID) ON DELETE CASCADE,
                priorBatchID TEXT NOT NULL, accountID TEXT NOT NULL, id TEXT NOT NULL, savedEdits BLOB,
                PRIMARY KEY(priorBatchID, accountID, id, batchID),
                FOREIGN KEY(priorBatchID, accountID, id) REFERENCES transactionReport(batchID, accountID, id)
                    ON UPDATE CASCADE ON DELETE CASCADE
            );
            CREATE INDEX plaidRemovalByBatch ON plaidRemoval(batchID);
            """)
    }

    static func mapping(_ link: String, db: Database) throws -> [String: String] {
        let rows = try Row.fetchAll(db, sql: "SELECT sourceAccount, accountID FROM plaidAccount WHERE linkID = ?", arguments: [link])
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["sourceAccount"] as String, $0["accountID"] as String) })
    }

    /// Older syncs used the same hashed account and transaction IDs. Attach only
    /// reports that predate per-link storage and belong to an exact account ID.
    private static func adoptLegacy(_ ids: Set<String>, link: String, db: Database) throws {
        for id in ids where id.hasPrefix("plaid:") {
            let batches = try String.fetchAll(db, sql: """
                SELECT b.id FROM importBatch b JOIN accountReport a ON a.batchID = b.id
                WHERE b.kind = 'sync' AND b.label = 'Plaid' AND a.id = ?
                  AND NOT EXISTS (SELECT 1 FROM plaidBatch WHERE batchID = b.id)
                """, arguments: [id])
            for batch in batches {
                try db.execute(sql: "INSERT INTO plaidBatch VALUES (?, ?)", arguments: [batch, link])
                try db.execute(sql: """
                    INSERT OR IGNORE INTO plaidAccount
                    SELECT ?, r.id, r.id FROM accountReport r JOIN account a ON a.id = r.id
                    WHERE r.batchID = ? AND r.id LIKE 'plaid:%'
                    """, arguments: [link, batch])
                try db.execute(sql: """
                    INSERT INTO plaidReport
                    SELECT batchID, accountID, id, accountID, id FROM transactionReport
                    WHERE batchID = ? AND accountID LIKE 'plaid:%' AND id LIKE 'plaid-tx:%'
                    """, arguments: [batch])
            }
        }
    }

    static func activeRows(_ link: String, db: Database) throws -> [TransactionKey: TransactionKey] {
        var bindings = [TransactionKey: TransactionKey]()
        for row in try Row.fetchAll(db, sql: """
            SELECT DISTINCT r.sourceAccount, r.sourceID, r.accountID, r.id
            FROM plaidReport r JOIN plaidBatch b ON r.batchID = b.batchID
            WHERE b.linkID = ? AND NOT EXISTS (
                SELECT 1 FROM plaidRemoval d WHERE d.priorBatchID = r.batchID AND d.accountID = r.accountID AND d.id = r.id
            )
            """, arguments: [link]) {
            let key = TransactionKey(accountID: row["sourceAccount"], transactionID: row["sourceID"])
            guard bindings[key] == nil else { throw PlaidImportError.conflict }
            bindings[key] = TransactionKey(accountID: row["accountID"], transactionID: row["id"])
        }
        return bindings
    }

    static func apply(_ delta: PlaidDelta, link: String, requested: [String: String], categoryHistory: PlaidDelta?, db: Database, receipt: inout PlaidReceipt, repair: Bool = false, dryRun: Bool = false) throws -> Bool {
        let ids = Set(delta.snapshot.accounts.map(\.id)).union(delta.removed.map(\.accountID))
        if !repair { try adoptLegacy(ids, link: link, db: db) }
        let mapped = try mapping(link, db: db)
        let bound = try activeRows(link, db: db)
        var stored = try LedgerStore.readSnapshot(db)
        // A previous sync or a hand-entered balance is not independent statement evidence.
        stored.balances = try Row.fetchAll(db, sql: """
            SELECT r.accountID, r.date, r.amount FROM balanceReport r JOIN importBatch b ON r.batchID = b.id
            WHERE b.kind = 'statement'
            UNION SELECT r.id, r.asOf, r.balance FROM accountReport r JOIN importBatch b ON r.batchID = b.id
            WHERE b.kind = 'statement'
            """).map { row in
                AccountBalance(accountID: row["accountID"], date: Date(timeIntervalSinceReferenceDate: row["date"]),
                               amount: try LedgerStore.decode(row["amount"]))
            }
        // Re-linking can change every provider ID. Reuse independently reported
        // postings on the confirmed account, while keeping removal rights per link.
        // The ledger's current category may have come from an earlier Plaid
        // enrichment. Prefer the latest explicit statement label over a sync
        // label. Another Plaid link establishes identity only.
        var independent = [TransactionKey: String]()
        let reports = try Row.fetchCursor(db, sql: """
            SELECT r.accountID, r.id, r.category, b.kind = 'statement' AS isStatement, b.seq AS reportSequence
            FROM transactionReport r JOIN importBatch b ON r.batchID = b.id
            WHERE NOT r.isPending AND (b.kind = 'statement' OR
                (b.kind = 'sync' AND NOT EXISTS (SELECT 1 FROM plaidBatch p WHERE p.batchID = b.id)))
            UNION ALL SELECT r.accountID, r.id, '', 0, 0 FROM plaidReport r JOIN plaidBatch b ON b.batchID = r.batchID
            WHERE b.linkID <> ? AND NOT EXISTS (
                SELECT 1 FROM plaidRemoval d WHERE d.priorBatchID = r.batchID AND d.accountID = r.accountID AND d.id = r.id
            )
            ORDER BY isStatement, reportSequence
            """, arguments: [link])
        while let report = try reports.next() {
            try Task.checkCancellation()
            let key = TransactionKey(accountID: report["accountID"], transactionID: report["id"])
            let category: String = report["category"]
            if independent[key] == nil || !LedgerHealth.isUncategorized(category) { independent[key] = category }
        }
        let linked = Set(try String.fetchAll(db, sql: "SELECT accountID FROM plaidAccount WHERE linkID <> ?", arguments: [link]))
        let overlay = try LedgerEdits.read(db)
        stored.statementIntervals = overlay.evidence.intervals
        let plan = try PlaidImportPlan(delta, stored: stored, suffixes: overlay.accountSuffixes,
                                      statementRows: Set(independent.keys), mappedAccounts: mapped,
                                      mappedRows: bound, requested: requested, categoryHistory: categoryHistory,
                                      independentCategories: independent)
        for account in delta.snapshot.accounts where mapped[account.id] == nil && requested[account.id] == nil {
            if let target = plan.accounts[account.id], linked.contains(target) { throw PlaidImportError.needsReview }
        }
        let removals = Set(delta.removed).filter { bound[$0] != nil }
        let priorRows = Dictionary(stored.transactions.map { (TransactionKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let newBindings = Set(plan.transactions.compactMap { bound[$0.key] == nil ? $0.value : nil })
        receipt.removed = removals.count
        for row in plan.snapshot.transactions {
            let key = TransactionKey(row)
            if let previous = priorRows[key] {
                if newBindings.contains(key) { receipt.matched += 1 }
                else if row != previous { receipt.changed += 1 }
            } else { receipt.added += 1 }
        }
        guard !plan.snapshot.accounts.isEmpty || !removals.isEmpty else { return false }
        if repair {
            guard removals.isEmpty, plan.snapshot.transactions.count == 1,
                  plan.accounts.allSatisfy({ mapped[$0.key] == $0.value }),
                  receipt.added + receipt.matched == 1 else { return false }
            if receipt.added == 1, let addition = plan.snapshot.transactions.first,
               stored.transactions.contains(where: {
                   $0.accountID == addition.accountID && $0.amount == addition.amount &&
                   Calendar.current.isDate($0.date, inSameDayAs: addition.date) && !$0.isPending
               }) { return false }
            if dryRun { return true }
        }
        // An idle refresh can carry a fresh observation time. Retain daily
        // balance history without creating a receipt on every identical poll.
        if removals.isEmpty, plan.snapshot.transactions.isEmpty,
           plan.accounts.allSatisfy({ mapped[$0.key] == $0.value }),
           delta.suffixes.allSatisfy({ item in
               mapped[item.key].flatMap { overlay.accountSuffixes[$0] } == item.value
           }), plan.snapshot.accounts.allSatisfy({ fresh in
               stored.accounts.contains { $0.id == fresh.id && $0.balance == fresh.balance &&
                   Calendar.current.isDate($0.asOf, inSameDayAs: fresh.asOf) }
           }) { return false }
        try Task.checkCancellation()
        let batch = UUID()
        let batchSnapshot = repair ? LedgerSnapshot(transactions: plan.snapshot.transactions) : plan.snapshot
        try LedgerHistory.record(batchSnapshot, id: batch, source: .init(.sync, label: "Plaid"), at: Date(), db: db)
        let batchID = batch.uuidString
        try db.execute(sql: "INSERT INTO plaidBatch VALUES (?, ?)", arguments: [batchID, link])
        for (source, target) in plan.accounts {
            if mapped[source] == nil {
                try db.execute(sql: "INSERT INTO plaidAccount VALUES (?, ?, ?)", arguments: [link, source, target])
            }
            if let suffix = delta.suffixes[source] {
                try db.execute(sql: "INSERT INTO statementSuffix VALUES (?, ?, ?)", arguments: [batchID, target, suffix])
            }
        }
        for (source, target) in plan.transactions {
            try Task.checkCancellation()
            try db.execute(sql: "INSERT INTO plaidReport VALUES (?, ?, ?, ?, ?)",
                           arguments: [batchID, source.accountID, source.transactionID, target.accountID, target.transactionID])
        }
        // Retire every earlier version from this link only. Retain the original
        // reports so undo can restore a removal without touching independent imports.
        for source in removals {
            try Task.checkCancellation()
            guard let key = bound[source] else { continue }
            try db.execute(sql: """
                INSERT INTO plaidRemoval (batchID, priorBatchID, accountID, id)
                SELECT ?, r.batchID, r.accountID, r.id FROM plaidReport r JOIN plaidBatch b ON r.batchID = b.batchID
                WHERE b.linkID = ? AND r.sourceAccount = ? AND r.sourceID = ?
                """, arguments: [batchID, link, source.accountID, source.transactionID])
            if case .removed = try LedgerHistory.resolveTransaction(key, db: db) {
                try PlaidRemovedEdits.save(overlay, key: key, batch: batchID, db: db)
            }
        }
        return true
    }
}

extension LedgerStore {
    public enum DepositReplay: String, Sendable { case absent, alreadyPresent, review, verified, repaired }

    /// Import one previously unseen posted source. The replay cursor and its
    /// balances, account metadata, removals and other rows are never published.
    public func verifyPlaidDeposit(_ replay: PlaidDelta, linkID: String, cursor: String, revision: UUID,
                                   account: String, days: Range<Date>, amount: Decimal? = nil,
                                   payer: String? = nil, commit: Bool) throws -> DepositReplay {
        guard !replay.isSandbox, replay.historyComplete, !cursor.isEmpty else { return .review }
        return try queue.write { db in
            try Task.checkCancellation()
            guard let active = try String.fetchOne(db, sql: "SELECT cursor FROM plaidCursor WHERE linkID = ?", arguments: [linkID]),
                  active == cursor, var receipt = try PlaidReceipt.read(linkID, db), receipt.revision == revision else {
                throw PlaidImportError.staleCursor
            }
            let bindings = try PlaidStorage.mapping(linkID, db: db)
            let sources = replay.snapshot.accounts.map(\.id)
            guard Set(sources) == receipt.accounts, Set(sources).count == sources.count,
                  let source = sources.first(where: { bindings[$0] == account }),
                  let incoming = replay.snapshot.accounts.first(where: { $0.id == source }),
                  let current = try Self.readSnapshot(db).accounts.first(where: { $0.id == account }),
                  incoming.currency.uppercased() == current.currency.uppercased(), incoming.kind == current.kind else { return .review }
            let candidates = replay.snapshot.transactions.filter {
                $0.accountID == source && !$0.isPending && days.contains($0.date) && $0.amount > 0 &&
                    (amount == nil || $0.amount == amount) && (payer == nil || $0.merchantMatchKey == payer)
            }
            guard candidates.count == 1, let row = candidates.first else { return candidates.isEmpty ? .absent : .review }
            let key = TransactionKey(row)
            guard !replay.removed.contains(key), CurrencyPrecision.isExact(row.amount, currency: current.currency) else { return .review }
            if try PlaidStorage.activeRows(linkID, db: db)[key] != nil { return .alreadyPresent }
            // A retired ID, even if absent from the live map, must never be resurrected.
            let historical = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM plaidReport r JOIN plaidBatch b ON b.batchID=r.batchID
                  WHERE b.linkID=? AND r.sourceAccount=? AND r.sourceID=?)
                """, arguments: [linkID, key.accountID, key.transactionID])
            guard historical == false else { return .review }
            let delta = PlaidDelta(snapshot: LedgerSnapshot(accounts: [incoming], transactions: [row]),
                                   suffixes: [:], removed: [], nextCursor: active)
            var change = PlaidReceipt()
            guard try PlaidStorage.apply(delta, link: linkID, requested: [:], categoryHistory: nil,
                    db: db, receipt: &change, repair: true, dryRun: !commit) else { return .review }
            if !commit { return .verified }
            try Task.checkCancellation()
            receipt.added += change.added
            receipt.matched += change.matched
            receipt.revision = UUID()
            receipt.lastChange = Date()
            try receipt.save(linkID, db)
            try Task.checkCancellation()
            return .repaired
        }
    }
}
