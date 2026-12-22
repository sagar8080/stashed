import Foundation
import GRDB
import FinanceCore

/// The person's changes, stored beside the imported rows so imports never overwrite them.
extension LedgerStore {
    public func overlay() throws -> LedgerOverlay {
        try queue.read { try LedgerEdits.read($0) }
    }

    /// MerchantName keys and on-device results stay inside the encrypted ledger.
    @discardableResult
    public func setPrivateMerchants(_ keys: Set<String>) throws -> [String: UUID] {
        try queue.write { db in
            let current = try LedgerEdits.privateMerchantIDs(db)
            let identities = Dictionary(uniqueKeysWithValues: keys.map { ($0, current[$0] ?? UUID()) })
            try LedgerEdits.save(identities.mapValues(\.uuidString), as: LedgerEdits.privateMerchantSetting, db: db)
            return identities
        }
    }

    public func setLocalCategories(_ categories: [TransactionKey: LocalSpendingCategory]) throws {
        try setSetting(JSONEncoder().encode(categories), for: LedgerEdits.localCategorySetting)
    }

    /// Saves the edit for one transaction. An empty edit removes it.
    public func setEdit(_ edit: TransactionEdit, for key: TransactionKey, now: Date = Date()) throws {
        try setEdits([key: edit], now: now)
    }

    /// One encrypted transaction for the entire action, including releasing
    /// a confirmed transfer when a person gives one side a different purpose.
    /// Return exactly what was saved so the caller need not reload every table. `splits` replaces whole splits
    /// in the same write; an empty one makes its transaction whole again.
    @discardableResult
    public func setEdits(_ edits: [TransactionKey: TransactionEdit], unlinking pair: TransferPair? = nil,
                         splits: [TransactionKey: [SplitLine]] = [:], now: Date = Date()) throws -> [TransactionKey: TransactionEdit] {
        guard !edits.isEmpty || !splits.isEmpty || pair != nil else { return [:] }
        let saved = edits.mapValues { edit in
            TransactionEdit(category: LedgerEdits.text(edit.category), merchant: LedgerEdits.text(edit.merchant),
                            note: LedgerEdits.text(edit.note), isHidden: edit.isHidden)
        }
        try queue.write { db in
            let exists = try db.cachedStatement(sql: "SELECT EXISTS (SELECT 1 FROM ledgerTransaction WHERE accountID = ? AND id = ?)")
            let remove = try db.cachedStatement(sql: "DELETE FROM transactionEdit WHERE accountID = ? AND transactionID = ?")
            let upsert = try db.cachedStatement(sql: """
                INSERT INTO transactionEdit (accountID, transactionID, category, merchant, note, isHidden, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(accountID, transactionID) DO UPDATE SET category = excluded.category, merchant = excluded.merchant,
                    note = excluded.note, isHidden = excluded.isHidden, updatedAt = excluded.updatedAt
                """)
            for (key, edit) in saved {
                let arguments: StatementArguments = [key.accountID, key.transactionID]
                guard try Bool.fetchOne(exists, arguments: arguments) == true else { throw LedgerStoreError.invalidReference }
                if edit.isEmpty {
                    try remove.execute(arguments: arguments)
                } else {
                    try upsert.execute(arguments: arguments + [edit.category, edit.merchant, edit.note, edit.isHidden, now.timeIntervalSinceReferenceDate])
                }
            }
            if let pair {
                guard saved[pair.outflow] != nil || saved[pair.inflow] != nil else { throw LedgerStoreError.invalidTransfer }
                try db.execute(sql: """
                    DELETE FROM transferDecision WHERE isLinked AND outAccountID = ? AND outID = ? AND inAccountID = ? AND inID = ?
                    """, arguments: [pair.outflow.accountID, pair.outflow.transactionID, pair.inflow.accountID, pair.inflow.transactionID])
                guard db.changesCount == 1 else { throw LedgerStoreError.invalidTransfer }
            }
            for (key, lines) in splits { try LedgerEdits.saveSplit(lines.isEmpty ? nil : lines, for: key, db: db) }
        }
        return saved
    }

    /// Replaces the rules with these, in this order.
    public func saveRules(_ rules: [CategoryRule], now: Date = Date()) throws {
        try queue.write { db in
            let stamp = now.timeIntervalSinceReferenceDate
            let kept = Set(rules.map(\.id.uuidString))
            for id in try String.fetchAll(db, sql: "SELECT id FROM categoryRule") where !kept.contains(id) {
                try db.execute(sql: "DELETE FROM categoryRule WHERE id = ?", arguments: [id])
            }
            for (position, rule) in rules.enumerated() {
                guard LedgerEdits.text(rule.category) != nil, LedgerEdits.text(rule.pattern) != nil else { throw LedgerStoreError.invalidCategory }
                try db.execute(sql: """
                    INSERT INTO categoryRule (id, position, pattern, match, accountID, direction, minimum, maximum, category, merchant, updatedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET position = excluded.position, pattern = excluded.pattern, match = excluded.match,
                        accountID = excluded.accountID, direction = excluded.direction, minimum = excluded.minimum,
                        maximum = excluded.maximum, category = excluded.category, merchant = excluded.merchant, updatedAt = excluded.updatedAt
                    """, arguments: [rule.id.uuidString, position, rule.pattern, rule.match.rawValue, rule.accountID,
                                     rule.direction?.rawValue, try rule.minimum.map(LedgerStore.encode),
                                     try rule.maximum.map(LedgerStore.encode), rule.category, LedgerEdits.text(rule.merchant), stamp])
            }
        }
    }

    /// Splits a transaction into parts, or with nil makes it whole again.
    public func setSplit(_ lines: [SplitLine]?, for key: TransactionKey) throws {
        try queue.write { db in try LedgerEdits.saveSplit(lines, for: key, db: db) }
    }

    /// Confirms a pair as a transfer, rejects it, or with nil forgets the decision.
    /// Confirming a pair releases any other confirmed pair either side belonged to.
    public func setTransfer(_ pair: TransferPair, linked: Bool?, now: Date = Date()) throws {
        try queue.write { db in
            try LedgerEdits.requireTransaction(pair.outflow, db: db)
            try LedgerEdits.requireTransaction(pair.inflow, db: db)
            guard pair.outflow.accountID != pair.inflow.accountID else { throw LedgerStoreError.invalidTransfer }
            if linked == true, try !LedgerEdits.canConfirmTransfer(pair, db: db) { throw LedgerStoreError.invalidTransfer }
            let sides: StatementArguments = [pair.outflow.accountID, pair.outflow.transactionID, pair.inflow.accountID, pair.inflow.transactionID]
            try db.execute(sql: "DELETE FROM transferDecision WHERE outAccountID = ? AND outID = ? AND inAccountID = ? AND inID = ?",
                           arguments: sides)
            guard let linked else { return }
            if linked {
                for side in [pair.outflow, pair.inflow] {
                    try db.execute(sql: """
                        DELETE FROM transferDecision WHERE isLinked AND ((outAccountID = ?1 AND outID = ?2) OR (inAccountID = ?1 AND inID = ?2))
                        """, arguments: [side.accountID, side.transactionID])
                }
            }
            try db.execute(sql: """
                INSERT INTO transferDecision (outAccountID, outID, inAccountID, inID, isLinked, updatedAt) VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: sides + [linked, now.timeIntervalSinceReferenceDate])
        }
    }

    /// Adds a category for the person to choose before any transaction uses it.
    public func addCategory(_ name: String, now: Date = Date()) throws {
        try queue.write { db in
            guard let name = LedgerEdits.text(name) else { throw LedgerStoreError.invalidCategory }
            let existing = try String.fetchAll(db, sql: "SELECT name FROM customCategory").map(SpendingCategory.key)
            guard !existing.contains(SpendingCategory.key(name)) else { return }
            let position = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position) + 1, 0) FROM customCategory") ?? 0
            try db.execute(sql: "INSERT INTO customCategory (name, position, updatedAt) VALUES (?, ?, ?)",
                           arguments: [name, position, now.timeIntervalSinceReferenceDate])
        }
    }

    /// Renames a category everywhere it appears: imported rows, edits, splits, rules, budgets and cards.
    /// Renaming onto a category that already exists merges the two.
    public func renameCategory(_ old: String, to new: String, now: Date = Date()) throws {
        try queue.write { db in
            var overlay = LedgerOverlay()
            overlay.categoryGroups = try LedgerEdits.table(LedgerEdits.categoryGroupSetting, db: db)
            try LedgerEdits.rename(old, to: new, now: now.timeIntervalSinceReferenceDate, db: db)
            if let new = LedgerEdits.text(new) { overlay.carryGroup(from: old, to: new) }
            try LedgerEdits.save(overlay.categoryGroups, as: LedgerEdits.categoryGroupSetting, db: db)
        }
    }

    /// Puts a category in a group. Nil returns it to its built-in group.
    public func setGroup(_ group: String?, of category: String) throws {
        try queue.write { db in
            guard LedgerEdits.text(category) != nil else { throw LedgerStoreError.invalidCategory }
            var table = try LedgerEdits.table(LedgerEdits.categoryGroupSetting, db: db)
            table[SpendingCategory.key(category)] = LedgerEdits.text(group)
            try LedgerEdits.save(table, as: LedgerEdits.categoryGroupSetting, db: db)
        }
    }

    /// Removes a category the person made. Rows, rules and budgets that use it are untouched, so it stays listed while in use.
    public func removeCategory(_ name: String) throws {
        try queue.write { db in
            let key = SpendingCategory.key(name)
            for stored in try String.fetchAll(db, sql: "SELECT name FROM customCategory") where SpendingCategory.key(stored) == key {
                try db.execute(sql: "DELETE FROM customCategory WHERE name = ?", arguments: [stored])
            }
            var table = try LedgerEdits.table(LedgerEdits.categoryGroupSetting, db: db)
            table[key] = nil
            try LedgerEdits.save(table, as: LedgerEdits.categoryGroupSetting, db: db)
        }
    }

    /// Remembers that two accounts are not one account, so merging them is not suggested again.
    public func setDistinct(_ pair: String) throws {
        try queue.write { db in
            var table = try LedgerEdits.table(LedgerEdits.distinctAccountSetting, db: db)
            table[pair] = "1"
            try LedgerEdits.save(table, as: LedgerEdits.distinctAccountSetting, db: db)
        }
    }

    /// Puts a category away, or brings it back. Reserved names stay, because totals depend on them.
    public func setHidden(_ hidden: Bool, category: String) throws {
        try queue.write { db in
            guard let name = LedgerEdits.text(category), !(hidden && SpendingCategory.isReserved(name)) else { throw LedgerStoreError.invalidCategory }
            var table = try LedgerEdits.table(LedgerEdits.hiddenCategorySetting, db: db)
            table[SpendingCategory.key(name)] = hidden ? name : nil
            try LedgerEdits.save(table, as: LedgerEdits.hiddenCategorySetting, db: db)
        }
    }

    /// The legacy dictionary must never rewrite a Plaid report or a matching
    /// statement, including after the bank has been disconnected.
    @discardableResult
    public func recategorize(_ changes: [CategoryRefresh.Change]) throws -> Int {
        try queue.write { db in
            var protected = Set<TransactionKey>()
            let reports = try Row.fetchCursor(db, sql: "SELECT DISTINCT accountID, id FROM plaidReport")
            while let row = try reports.next() {
                protected.insert(TransactionKey(accountID: row["accountID"], transactionID: row["id"]))
            }
            var updated = 0
            for change in changes where !protected.contains(change.key) {
                guard let category = LedgerEdits.text(change.to) else { throw LedgerStoreError.invalidCategory }
                let args: StatementArguments = [category, change.key.accountID, change.key.transactionID]
                try db.execute(sql: "UPDATE ledgerTransaction SET category = ? WHERE accountID = ? AND id = ? AND category = ?",
                               arguments: args + [change.from])
                guard db.changesCount == 1 else { continue }
                try db.execute(sql: "UPDATE transactionReport SET category = ? WHERE accountID = ? AND id = ?", arguments: args)
                updated += 1
            }
            return updated
        }
    }

    /// Merges `source` into `target`. Transactions only `source` has move across with their edits; ones both have,
    /// by identity or by amount and day, are kept once as `target` has them. `source` is then gone.
    ///
    /// `follow` rewrites one setting that names transactions, in the same write: it gets what is saved and, for each
    /// transaction that was in `source`, the one that stands for it now.
    @discardableResult
    public func mergeAccount(_ source: String, into target: String, calendar: Calendar = .current,
                             following setting: String? = nil, _ follow: (Data, [TransactionKey: TransactionKey]) throws -> Data = { data, _ in data }) throws -> MergeSummary {
        try queue.write { db in
            func rows(_ account: String) throws -> [LedgerTransaction] {
                try Row.fetchAll(db, sql: "SELECT * FROM ledgerTransaction WHERE accountID = ? ORDER BY date, id", arguments: [account]).map { row in
                    LedgerTransaction(id: row["id"], accountID: target, date: Date(timeIntervalSinceReferenceDate: row["date"]),
                                      merchant: row["merchant"], amount: try LedgerStore.decode(row["amount"]), category: row["category"],
                                      isPending: row["isPending"])
                }
            }
            let currencies = try String.fetchAll(db, sql: "SELECT currency FROM account WHERE id IN (?, ?)", arguments: [source, target])
            guard source != target, currencies.count == 2, currencies[0].caseInsensitiveCompare(currencies[1]) == .orderedSame else {
                throw LedgerStoreError.invalidReference
            }
            let overlap = ImportOverlap.sort(incoming: try rows(source), existing: try rows(target), calendar: calendar)
            // A linked account must continue to receive its own corrections
            // after a merge. Two different accounts on one connection cannot
            // safely be collapsed onto the same target.
            if try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM plaidAccount a JOIN plaidAccount b ON a.linkID = b.linkID
                              WHERE a.accountID = ? AND b.accountID = ?)
                """, arguments: [source, target]) == true { throw LedgerStoreError.invalidReference }
            try db.execute(sql: "UPDATE plaidAccount SET accountID = ? WHERE accountID = ?", arguments: [target, source])

            // An edit made on the copy that goes is kept on the copy that stays, unless that one has its own.
            func carryEdit(from id: String, to kept: String) throws {
                // The cascading report key also moves bank bindings and removals.
                try db.execute(sql: """
                    UPDATE transactionReport SET accountID = ?, id = ?
                    WHERE accountID = ? AND id = ? AND batchID IN (SELECT batchID FROM plaidBatch)
                    """, arguments: [target, kept, source, id])
                try db.execute(sql: """
                    INSERT OR IGNORE INTO transactionEdit (accountID, transactionID, category, merchant, note, isHidden, updatedAt)
                    SELECT ?, ?, category, merchant, note, isHidden, updatedAt FROM transactionEdit WHERE accountID = ? AND transactionID = ?
                    """, arguments: [target, kept, source, id])
            }
            for row in overlap.known { try carryEdit(from: row.id, to: row.id) }
            for pair in overlap.repeats { try carryEdit(from: pair.incoming.id, to: pair.existing.id) }

            for row in overlap.new {
                try db.execute(sql: """
                    INSERT INTO ledgerTransaction (accountID, id, date, merchant, amount, category, isPending)
                    SELECT ?, id, date, merchant, amount, category, isPending FROM ledgerTransaction WHERE accountID = ? AND id = ?
                    """, arguments: [target, source, row.id])
                let moved: StatementArguments = [target, source, row.id]
                try db.execute(sql: "UPDATE transactionEdit SET accountID = ? WHERE accountID = ? AND transactionID = ?", arguments: moved)
                try db.execute(sql: "UPDATE economicOverride SET accountID = ? WHERE accountID = ? AND transactionID = ?", arguments: moved)
                try db.execute(sql: "UPDATE transactionSplit SET accountID = ? WHERE accountID = ? AND transactionID = ?", arguments: moved)
                try db.execute(sql: "UPDATE transactionReport SET accountID = ? WHERE accountID = ? AND id = ?", arguments: moved)
                // A transfer decision between the two accounts no longer describes two accounts.
                try db.execute(sql: "DELETE FROM transferDecision WHERE (outAccountID = ?1 AND outID = ?2 AND inAccountID = ?3) OR (inAccountID = ?1 AND inID = ?2 AND outAccountID = ?3)",
                               arguments: [source, row.id, target])
                try db.execute(sql: "UPDATE transferDecision SET outAccountID = ? WHERE outAccountID = ? AND outID = ?", arguments: moved)
                try db.execute(sql: "UPDATE transferDecision SET inAccountID = ? WHERE inAccountID = ? AND inID = ?", arguments: moved)
            }
            // What is left under the old account is held by the kept one already.
            try db.execute(sql: "DELETE FROM transactionReport WHERE accountID = ?", arguments: [source])
            try db.execute(sql: "DELETE FROM ledgerTransaction WHERE accountID = ?", arguments: [source])

            try db.execute(sql: "INSERT OR IGNORE INTO accountBalance (accountID, date, amount) SELECT ?, date, amount FROM accountBalance WHERE accountID = ?",
                           arguments: [target, source])
            try db.execute(sql: "DELETE FROM accountBalance WHERE accountID = ?", arguments: [source])
            try db.execute(sql: "UPDATE OR IGNORE balanceReport SET accountID = ? WHERE accountID = ?", arguments: [target, source])
            try db.execute(sql: "DELETE FROM balanceReport WHERE accountID = ?", arguments: [source])
            try db.execute(sql: "UPDATE OR IGNORE statementSuffix SET accountID = ? WHERE accountID = ?", arguments: [target, source])
            try db.execute(sql: "UPDATE OR IGNORE statementCoverage SET accountID = ? WHERE accountID = ?", arguments: [target, source])
            try db.execute(sql: "UPDATE OR IGNORE accountOwnership SET accountID = ? WHERE accountID = ?", arguments: [target, source])
            try db.execute(sql: "UPDATE categoryRule SET accountID = ? WHERE accountID = ?", arguments: [target, source])
            try db.execute(sql: "UPDATE rewardCard SET accountID = ? WHERE accountID = ?", arguments: [target, source])
            try db.execute(sql: """
                UPDATE accountReport SET id = ?1, name = (SELECT name FROM account WHERE id = ?1),
                    institution = (SELECT institution FROM account WHERE id = ?1)
                WHERE id = ?2 AND batchID IN (SELECT batchID FROM plaidBatch)
                """, arguments: [target, source])
            try db.execute(sql: "DELETE FROM accountReport WHERE id = ?", arguments: [source])
            try db.execute(sql: "DELETE FROM accountEdit WHERE accountID = ?", arguments: [source])
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [source])

            var suffixes = try LedgerEdits.table(LedgerEdits.accountSuffixSetting, db: db)
            if suffixes[target] == nil { suffixes[target] = suffixes[source] }
            suffixes[source] = nil
            try LedgerEdits.save(suffixes, as: LedgerEdits.accountSuffixSetting, db: db)
            // The account that stays keeps its own type.
            var kinds = try LedgerEdits.table(LedgerEdits.accountKindSetting, db: db)
            kinds[source] = nil
            try LedgerEdits.save(kinds, as: LedgerEdits.accountKindSetting, db: db)
            if let setting, let saved = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [setting]) {
                func key(_ account: String, _ id: String) -> TransactionKey { TransactionKey(accountID: account, transactionID: id) }
                var moves: [TransactionKey: TransactionKey] = [:]
                for row in overlap.known + overlap.new { moves[key(source, row.id)] = key(target, row.id) }
                for pair in overlap.repeats { moves[key(source, pair.incoming.id)] = key(target, pair.existing.id) }
                try db.execute(sql: "UPDATE setting SET data = ? WHERE name = ?", arguments: [try follow(saved, moves), setting])
            }
            try LedgerHistory.dropEmptyBatches(db)
            return MergeSummary(moved: overlap.new.count, shared: overlap.known.count + overlap.repeats.count)
        }
    }

    /// Records the last four digits of an account's number. Nil forgets them.
    public func setAccountSuffix(_ suffix: String?, for accountID: String) throws {
        try queue.write { db in
            var table = try LedgerEdits.table(LedgerEdits.accountSuffixSetting, db: db)
            table[accountID] = LedgerEdits.text(suffix)
            try LedgerEdits.save(table, as: LedgerEdits.accountSuffixSetting, db: db)
        }
    }

    /// Corrects an account's type. Nil goes back to the type its source reports.
    public func setAccountKind(_ kind: AccountKind?, for id: String) throws {
        try queue.write { db in
            guard let reported = try String.fetchOne(db, sql: "SELECT kind FROM account WHERE id = ?", arguments: [id]) else {
                throw LedgerStoreError.invalidReference
            }
            var table = try LedgerEdits.table(LedgerEdits.accountKindSetting, db: db)
            table[id] = kind?.rawValue == reported ? nil : kind?.rawValue
            try LedgerEdits.save(table, as: LedgerEdits.accountKindSetting, db: db)
        }
    }

    /// Names an account the person's way. Nil restores the imported name.
    public func renameAccount(_ id: String, to name: String?, now: Date = Date()) throws {
        try queue.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM account WHERE id = ?)", arguments: [id]) == true else {
                throw LedgerStoreError.invalidReference
            }
            if let name = LedgerEdits.text(name) {
                try db.execute(sql: """
                    INSERT INTO accountEdit (accountID, name, updatedAt) VALUES (?, ?, ?)
                    ON CONFLICT(accountID) DO UPDATE SET name = excluded.name, updatedAt = excluded.updatedAt
                    """, arguments: [id, name, now.timeIntervalSinceReferenceDate])
            } else {
                try db.execute(sql: "DELETE FROM accountEdit WHERE accountID = ?", arguments: [id])
            }
        }
    }
}

enum LedgerEdits {
    // MARK: Schema v3

    static func migrateV3(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE transactionEdit (
                accountID TEXT NOT NULL,
                transactionID TEXT NOT NULL,
                category TEXT,
                merchant TEXT,
                note TEXT,
                isHidden INTEGER NOT NULL DEFAULT 0,
                updatedAt REAL NOT NULL,
                PRIMARY KEY (accountID, transactionID),
                FOREIGN KEY (accountID, transactionID) REFERENCES ledgerTransaction(accountID, id) ON DELETE CASCADE
            );
            INSERT INTO transactionEdit (accountID, transactionID, category, updatedAt)
                SELECT accountID, transactionID, category, updatedAt FROM transactionOverride;
            DROP TABLE transactionOverride;
            CREATE TABLE transactionSplit (
                accountID TEXT NOT NULL,
                transactionID TEXT NOT NULL,
                position INTEGER NOT NULL,
                category TEXT NOT NULL,
                amount TEXT NOT NULL,
                note TEXT,
                PRIMARY KEY (accountID, transactionID, position),
                FOREIGN KEY (accountID, transactionID) REFERENCES ledgerTransaction(accountID, id) ON DELETE CASCADE
            );
            CREATE TABLE transferDecision (
                outAccountID TEXT NOT NULL,
                outID TEXT NOT NULL,
                inAccountID TEXT NOT NULL,
                inID TEXT NOT NULL,
                isLinked INTEGER NOT NULL,
                updatedAt REAL NOT NULL,
                PRIMARY KEY (outAccountID, outID, inAccountID, inID),
                FOREIGN KEY (outAccountID, outID) REFERENCES ledgerTransaction(accountID, id) ON DELETE CASCADE,
                FOREIGN KEY (inAccountID, inID) REFERENCES ledgerTransaction(accountID, id) ON DELETE CASCADE
            );
            CREATE INDEX transferDecisionInflow ON transferDecision(inAccountID, inID);
            CREATE TABLE categoryRule (
                id TEXT PRIMARY KEY NOT NULL,
                position INTEGER NOT NULL,
                pattern TEXT NOT NULL,
                match TEXT NOT NULL,
                accountID TEXT REFERENCES account(id) ON DELETE CASCADE,
                direction TEXT,
                minimum TEXT,
                maximum TEXT,
                category TEXT NOT NULL,
                merchant TEXT,
                updatedAt REAL NOT NULL
            );
            CREATE TABLE customCategory (
                name TEXT PRIMARY KEY NOT NULL,
                position INTEGER NOT NULL,
                updatedAt REAL NOT NULL
            );
            CREATE TABLE categoryAlias (
                fromKey TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                updatedAt REAL NOT NULL
            );
            CREATE TABLE accountEdit (
                accountID TEXT PRIMARY KEY NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                name TEXT,
                updatedAt REAL NOT NULL
            );
            """)
    }

    // MARK: Splits

    static func saveSplit(_ lines: [SplitLine]?, for key: TransactionKey, db: Database) throws {
        guard let posting = try postingAmount(key, db: db) else { throw LedgerStoreError.invalidReference }
        if let lines, !SplitLine.isValid(lines, total: posting.amount, currency: posting.currency) {
            throw LedgerStoreError.invalidSplit
        }
        try db.execute(sql: "DELETE FROM transactionSplit WHERE accountID = ? AND transactionID = ?",
                       arguments: [key.accountID, key.transactionID])
        let retained = Set((lines ?? []).compactMap { $0.identity })
        let overrides = try String.fetchAll(db, sql: "SELECT splitID FROM economicOverride WHERE accountID = ? AND transactionID = ? AND splitID != ''",
                                            arguments: [key.accountID, key.transactionID])
        for split in overrides where !retained.contains(split) {
            try db.execute(sql: "DELETE FROM economicOverride WHERE accountID = ? AND transactionID = ? AND splitID = ?",
                           arguments: [key.accountID, key.transactionID, split])
        }
        guard let lines else { return }
        for (position, line) in lines.enumerated() {
            try db.execute(sql: """
                INSERT INTO transactionSplit (accountID, transactionID, position, category, amount, note, stableID) VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [key.accountID, key.transactionID, position, line.category.trimmingCharacters(in: .whitespacesAndNewlines),
                                 try LedgerStore.encode(line.amount), text(line.note), line.identity ?? UUID().uuidString])
        }
    }

    // MARK: Reading

    static func read(_ db: Database) throws -> LedgerOverlay {
        var overlay = LedgerOverlay()
        overlay.privateMerchantIDs = try privateMerchantIDs(db)
        overlay.localCategories = try decodedSetting(localCategorySetting, db: db) ?? [:]
        for row in try Row.fetchAll(db, sql: "SELECT * FROM transactionEdit") {
            overlay.edits[TransactionKey(accountID: row["accountID"], transactionID: row["transactionID"])] =
                TransactionEdit(category: row["category"], merchant: row["merchant"], note: row["note"], isHidden: row["isHidden"])
        }
        overlay.rules = try Row.fetchAll(db, sql: "SELECT * FROM categoryRule ORDER BY position, id").map { row in
            guard let id = UUID(uuidString: row["id"]), let match = CategoryRule.Match(rawValue: row["match"]) else {
                throw LedgerStoreError.corruptLedger
            }
            let directionText: String? = row["direction"]
            let direction = directionText.flatMap(CategoryRule.Direction.init(rawValue:))
            guard (directionText == nil) == (direction == nil) else { throw LedgerStoreError.corruptLedger }
            let minimum: String? = row["minimum"]
            let maximum: String? = row["maximum"]
            return CategoryRule(id: id, pattern: row["pattern"], match: match, accountID: row["accountID"], direction: direction,
                                minimum: try minimum.map(LedgerStore.decode), maximum: try maximum.map(LedgerStore.decode),
                                category: row["category"], merchant: row["merchant"])
        }
        for row in try Row.fetchAll(db, sql: "SELECT * FROM transactionSplit ORDER BY accountID, transactionID, position") {
            let key = TransactionKey(accountID: row["accountID"], transactionID: row["transactionID"])
            var line = SplitLine(category: row["category"], amount: try LedgerStore.decode(row["amount"]), note: row["note"])
            line.identity = row["stableID"]
            overlay.splits[key, default: []].append(line)
        }
        for row in try Row.fetchAll(db, sql: "SELECT * FROM transferDecision") {
            let pair = TransferPair(outflow: TransactionKey(accountID: row["outAccountID"], transactionID: row["outID"]),
                                    inflow: TransactionKey(accountID: row["inAccountID"], transactionID: row["inID"]))
            if row["isLinked"] as Bool { overlay.linkedTransfers.insert(pair) } else { overlay.rejectedTransfers.insert(pair) }
        }
        for row in try Row.fetchAll(db, sql: "SELECT fromKey, name FROM categoryAlias") {
            overlay.categoryAliases[row["fromKey"]] = row["name"]
        }
        overlay.customCategories = try String.fetchAll(db, sql: "SELECT name FROM customCategory ORDER BY position, name")
        for row in try Row.fetchAll(db, sql: "SELECT accountID, name FROM accountEdit WHERE name IS NOT NULL") {
            overlay.accountNames[row["accountID"]] = row["name"]
        }
        overlay.categoryGroups = try table(categoryGroupSetting, db: db)
        overlay.accountSuffixes = try table(accountSuffixSetting, db: db)
        overlay.accountKinds = try accountKinds(db)
        // Manual corrections take precedence. Never guess between conflicting statements.
        for row in try Row.fetchAll(db, sql: """
            SELECT accountID, MIN(suffix) AS suffix FROM statementSuffix
            GROUP BY accountID HAVING COUNT(DISTINCT suffix) = 1
            """) {
            let id: String = row["accountID"]
            if overlay.accountSuffixes[id] == nil { overlay.accountSuffixes[id] = row["suffix"] }
        }
        overlay.hiddenCategories = try table(hiddenCategorySetting, db: db)
        overlay.distinctAccounts = Set(try table(distinctAccountSetting, db: db).keys)
        for row in try Row.fetchAll(db, sql: "SELECT * FROM statementCoverage ORDER BY accountID, firstDay") {
            overlay.evidence.intervals.append(.init(accountID: row["accountID"],
                firstDay: Date(timeIntervalSinceReferenceDate: row["firstDay"]),
                lastDay: Date(timeIntervalSinceReferenceDate: row["lastDay"])))
        }
        for row in try Row.fetchAll(db, sql: "SELECT * FROM accountOwnership") {
            overlay.evidence.ownership[row["accountID"]] = Ownership(rawValue: row["ownership"])
        }
        for row in try Row.fetchAll(db, sql: "SELECT * FROM economicOverride") {
            let split: String = row["splitID"]
            let key = TransactionKey(accountID: row["accountID"], transactionID: split.isEmpty ? row["transactionID"] : split)
            overlay.evidence.overrides[key] = EconomicKind(rawValue: row["kind"])
        }
        return overlay
    }

    static let categoryGroupSetting = "category.groups.v1"
    static let accountSuffixSetting = "account.suffixes.v1"
    static let accountKindSetting = "account.kinds.v1"
    static let hiddenCategorySetting = "category.hidden.v1"
    static let distinctAccountSetting = "account.distinct.v1"
    static let privateMerchantSetting = "merchant.private.v1"
    static let localCategorySetting = "category.local.v1"

    static func privateMerchantIDs(_ db: Database) throws -> [String: UUID] {
        let ids: [String: UUID] = try decodedSetting(privateMerchantSetting, db: db) ?? [:]
        guard Set(ids.values).count == ids.count else { throw LedgerStoreError.corruptLedger }
        return ids
    }

    /// Only an absent setting means the workspace has no saved choices.
    private static func decodedSetting<Value: Decodable>(_ name: String, db: Database) throws -> Value? {
        guard let data = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [name]) else {
            return nil
        }
        do { return try JSONDecoder().decode(Value.self, from: data) }
        catch { throw LedgerStoreError.corruptLedger }
    }

    /// A small name-to-name table kept as one setting.
    static func accountKinds(_ db: Database) throws -> [String: AccountKind] {
        try table(accountKindSetting, db: db).mapValues { value in
            guard let kind = AccountKind(rawValue: value) else { throw LedgerStoreError.corruptLedger }
            return kind
        }
    }

    static func table(_ name: String, db: Database) throws -> [String: String] {
        guard let data = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [name]) else { return [:] }
        guard let table = try? JSONDecoder().decode([String: String].self, from: data) else { throw LedgerStoreError.corruptLedger }
        return table
    }

    static func save(_ table: [String: String], as name: String, db: Database) throws {
        if table.isEmpty {
            try db.execute(sql: "DELETE FROM setting WHERE name = ?", arguments: [name])
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            try db.execute(sql: "INSERT INTO setting (name, data) VALUES (?, ?) ON CONFLICT(name) DO UPDATE SET data = excluded.data",
                           arguments: [name, try encoder.encode(table)])
        }
    }

    // MARK: Writing

    /// Trimmed text, or nil when nothing is left.
    static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func postingAmount(_ key: TransactionKey, db: Database) throws -> (amount: Decimal, currency: String)? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT t.amount, a.currency FROM ledgerTransaction t JOIN account a ON a.id = t.accountID
            WHERE t.accountID = ? AND t.id = ?
            """, arguments: [key.accountID, key.transactionID]) else { return nil }
        return (try LedgerStore.decode(row["amount"]), row["currency"])
    }

    /// Check the two current postings under the same lock as the decision.
    /// Rejecting or forgetting a stale pair remains possible.
    static func canConfirmTransfer(_ pair: TransferPair, db: Database) throws -> Bool {
        func leg(_ key: TransactionKey) throws -> Row? {
            try Row.fetchOne(db, sql: """
                SELECT t.amount, a.currency, a.kind, e.category, p.kind AS purpose
                FROM ledgerTransaction t JOIN account a ON a.id = t.accountID
                LEFT JOIN accountOwnership o ON o.accountID = a.id
                LEFT JOIN transactionEdit e ON e.accountID = t.accountID AND e.transactionID = t.id
                LEFT JOIN economicOverride p ON p.accountID = t.accountID AND p.transactionID = t.id AND p.splitID = ''
                WHERE t.accountID = ? AND t.id = ? AND NOT t.isPending AND NOT COALESCE(e.isHidden, 0)
                    AND COALESCE(o.ownership, 'owned') = 'owned'
                    AND NOT EXISTS (SELECT 1 FROM transactionSplit s WHERE s.accountID = t.accountID AND s.transactionID = t.id)
                """, arguments: [key.accountID, key.transactionID])
        }
        guard pair.outflow.accountID != pair.inflow.accountID,
              let debit = try leg(pair.outflow), let credit = try leg(pair.inflow) else { return false }
        let code = (debit["currency"] as String).uppercased()
        let amount = try LedgerStore.decode(debit["amount"])
        guard code == (credit["currency"] as String).uppercased(), amount < 0,
              CurrencyPrecision.isExact(amount, currency: code),
              try LedgerStore.decode(credit["amount"]) == -amount else { return false }
        let kinds = try accountKinds(db)
        let purpose = EconomicKind.paired(from: kinds[pair.outflow.accountID] ?? AccountKind(rawValue: debit["kind"]),
                                          to: kinds[pair.inflow.accountID] ?? AccountKind(rawValue: credit["kind"]))
        for row in [debit, credit] {
            if let override: String = row["purpose"], override != purpose.rawValue { return false }
            if let category: String = row["category"] {
                guard SpendingCategory.isTransfer(category) else { return false }
                if SpendingCategory.isSavingsTransfer(category), purpose != .savings { return false }
                if SpendingCategory.key(category).contains("card"), purpose != .cardPayment { return false }
            }
        }
        return true
    }

    static func requireTransaction(_ key: TransactionKey, db: Database) throws {
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM ledgerTransaction WHERE accountID = ? AND id = ?)",
                                arguments: [key.accountID, key.transactionID]) == true else {
            throw LedgerStoreError.invalidReference
        }
    }

    static func rename(_ old: String, to new: String, now: Double, db: Database) throws {
        // Transfer and income names decide how totals count a row, so renaming them away would miscount it.
        guard let new = text(new), text(old) != nil, !SpendingCategory.isReserved(old) else { throw LedgerStoreError.invalidCategory }
        let oldKey = SpendingCategory.key(old)
        let newKey = SpendingCategory.key(new)
        func matches(_ name: String?) -> Bool { name.map { SpendingCategory.key($0) == oldKey } ?? false }

        // Imported rows keep their own category text, so an alias renames them where they're shown.
        // Earlier renames that ended at the old name now end at the new one.
        var aliases = Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT fromKey, name FROM categoryAlias")
            .map { ($0["fromKey"] as String, $0["name"] as String) })
        for (from, name) in aliases where matches(name) { aliases[from] = new }
        if oldKey != newKey { aliases[newKey] = nil }
        aliases[oldKey] = new
        try db.execute(sql: "DELETE FROM categoryAlias")
        for (from, name) in aliases where from != name {
            try db.execute(sql: "INSERT INTO categoryAlias (fromKey, name, updatedAt) VALUES (?, ?, ?)", arguments: [from, name, now])
        }

        for row in try Row.fetchAll(db, sql: "SELECT accountID, transactionID, category FROM transactionEdit WHERE category IS NOT NULL")
        where matches(row["category"]) {
            try db.execute(sql: "UPDATE transactionEdit SET category = ?, updatedAt = ? WHERE accountID = ? AND transactionID = ?",
                           arguments: [new, now, row["accountID"], row["transactionID"]])
        }
        for row in try Row.fetchAll(db, sql: "SELECT accountID, transactionID, position, category FROM transactionSplit") where matches(row["category"]) {
            try db.execute(sql: "UPDATE transactionSplit SET category = ? WHERE accountID = ? AND transactionID = ? AND position = ?",
                           arguments: [new, row["accountID"], row["transactionID"], row["position"]])
        }
        for table in ["categoryRule", "budget", "rewardCard"] {
            for row in try Row.fetchAll(db, sql: "SELECT id, category FROM \(table)") where matches(row["category"]) {
                try db.execute(sql: "UPDATE \(table) SET category = ?, updatedAt = ? WHERE id = ?", arguments: [new, now, row["id"]])
            }
        }
        let programs = try WorkspaceTables.cardPrograms(db)
        let followed = programs.mapValues { program in
            var program = program
            program.rename(old, to: new)
            return program
        }
        if followed != programs { try WorkspaceTables.saveCardPrograms(followed, db: db) }
        let custom = try Row.fetchAll(db, sql: "SELECT name, position FROM customCategory")
        if let renamed = custom.first(where: { matches($0["name"]) }) {
            try db.execute(sql: "DELETE FROM customCategory WHERE name = ?", arguments: [renamed["name"] as String])
            if !custom.contains(where: { SpendingCategory.key($0["name"]) == newKey }) {
                try db.execute(sql: "INSERT INTO customCategory (name, position, updatedAt) VALUES (?, ?, ?)",
                               arguments: [new, renamed["position"] as Int, now])
            }
        }
    }
}
