import Foundation
import GRDB
import FinanceCore

/// The person's changes, stored beside the imported rows so imports never overwrite them.
extension LedgerStore {
    public func overlay() throws -> LedgerOverlay {
        try queue.read { try LedgerEdits.read($0) }
    }

    /// Saves the edit for one transaction. An empty edit removes it.
    public func setEdit(_ edit: TransactionEdit, for key: TransactionKey, now: Date = Date()) throws {
        try queue.write { db in
            try LedgerEdits.requireTransaction(key, db: db)
            guard !edit.isEmpty else {
                try db.execute(sql: "DELETE FROM transactionEdit WHERE accountID = ? AND transactionID = ?",
                               arguments: [key.accountID, key.transactionID])
                return
            }
            try db.execute(sql: """
                INSERT INTO transactionEdit (accountID, transactionID, category, merchant, note, isHidden, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(accountID, transactionID) DO UPDATE SET category = excluded.category, merchant = excluded.merchant,
                    note = excluded.note, isHidden = excluded.isHidden, updatedAt = excluded.updatedAt
                """, arguments: [key.accountID, key.transactionID, LedgerEdits.text(edit.category), LedgerEdits.text(edit.merchant),
                                 LedgerEdits.text(edit.note), edit.isHidden, now.timeIntervalSinceReferenceDate])
        }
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
        try queue.write { db in
            try LedgerEdits.requireTransaction(key, db: db)
            try db.execute(sql: "DELETE FROM transactionSplit WHERE accountID = ? AND transactionID = ?",
                           arguments: [key.accountID, key.transactionID])
            guard let lines else { return }
            let amount = try String.fetchOne(db, sql: "SELECT amount FROM ledgerTransaction WHERE accountID = ? AND id = ?",
                                             arguments: [key.accountID, key.transactionID]).map(LedgerStore.decode)
            guard let amount, SplitLine.isValid(lines, total: amount) else { throw LedgerStoreError.invalidSplit }
            for (position, line) in lines.enumerated() {
                try db.execute(sql: """
                    INSERT INTO transactionSplit (accountID, transactionID, position, category, amount, note) VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [key.accountID, key.transactionID, position, line.category.trimmingCharacters(in: .whitespacesAndNewlines),
                                     try LedgerStore.encode(line.amount), LedgerEdits.text(line.note)])
            }
        }
    }

    /// Confirms a pair as a transfer, rejects it, or with nil forgets the decision.
    /// Confirming a pair releases any other confirmed pair either side belonged to.
    public func setTransfer(_ pair: TransferPair, linked: Bool?, now: Date = Date()) throws {
        try queue.write { db in
            try LedgerEdits.requireTransaction(pair.outflow, db: db)
            try LedgerEdits.requireTransaction(pair.inflow, db: db)
            guard pair.outflow.accountID != pair.inflow.accountID else { throw LedgerStoreError.invalidTransfer }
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
        try queue.write { db in try LedgerEdits.rename(old, to: new, now: now.timeIntervalSinceReferenceDate, db: db) }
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

    // MARK: Reading

    static func read(_ db: Database) throws -> LedgerOverlay {
        var overlay = LedgerOverlay()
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
            overlay.splits[key, default: []].append(SplitLine(category: row["category"], amount: try LedgerStore.decode(row["amount"]),
                                                              note: row["note"]))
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
        return overlay
    }

    // MARK: Writing

    /// Trimmed text, or nil when nothing is left.
    static func text(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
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
