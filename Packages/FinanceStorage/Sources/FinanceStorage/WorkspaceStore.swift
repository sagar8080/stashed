import Foundation
import GRDB
import FinanceCore

extension LedgerStore {
    /// Budgets, goals, cards and sync state, in the order the person arranged them.
    public func workspace() throws -> WorkspacePreferences {
        try queue.read { try WorkspaceTables.read($0) }
    }

    /// Writes only what changed since the stored state, in one transaction.
    public func saveWorkspace(_ preferences: WorkspacePreferences, now: Date = Date()) throws {
        try queue.write { try WorkspaceTables.write(preferences, db: $0, now: now.timeIntervalSinceReferenceDate) }
    }
}

enum WorkspaceTables {
    static let syncSource = "simplefin"
    static let menuBalanceSetting = "menu.showBalance"
    static let cardProgramSetting = "card.programs.v1"

    /// Cards with several earning rules, by card ID.
    static func cardPrograms(_ db: Database) throws -> [String: CardProgram] {
        guard let data = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [cardProgramSetting]) else { return [:] }
        return try JSONDecoder().decode([String: CardProgram].self, from: data)
    }

    static func saveCardPrograms(_ programs: [String: CardProgram], db: Database) throws {
        guard !programs.isEmpty else {
            try db.execute(sql: "DELETE FROM setting WHERE name = ?", arguments: [cardProgramSetting])
            return
        }
        try db.execute(sql: "INSERT INTO setting (name, data) VALUES (?, ?) ON CONFLICT(name) DO UPDATE SET data = excluded.data",
                       arguments: [cardProgramSetting, try JSONEncoder().encode(programs)])
    }

    // MARK: Schema v2

    static func migrateV2(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE budget (
                id TEXT PRIMARY KEY NOT NULL,
                category TEXT NOT NULL,
                amount TEXT NOT NULL,
                currency TEXT NOT NULL,
                position INTEGER NOT NULL,
                updatedAt REAL NOT NULL
            );
            CREATE TABLE savingsGoal (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                target TEXT NOT NULL,
                saved TEXT NOT NULL,
                monthly TEXT NOT NULL,
                currency TEXT NOT NULL,
                position INTEGER NOT NULL,
                updatedAt REAL NOT NULL
            );
            CREATE TABLE rewardCard (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                baseRate TEXT NOT NULL,
                category TEXT NOT NULL,
                bonusRate TEXT NOT NULL,
                accountID TEXT REFERENCES account(id) ON DELETE SET NULL,
                annualFee TEXT NOT NULL,
                currency TEXT,
                position INTEGER NOT NULL,
                updatedAt REAL NOT NULL
            );
            CREATE TABLE transactionOverride (
                accountID TEXT NOT NULL,
                transactionID TEXT NOT NULL,
                category TEXT NOT NULL,
                updatedAt REAL NOT NULL,
                PRIMARY KEY (accountID, transactionID),
                FOREIGN KEY (accountID, transactionID) REFERENCES ledgerTransaction(accountID, id) ON DELETE CASCADE
            );
            CREATE TABLE syncState (
                source TEXT PRIMARY KEY NOT NULL,
                lastSync REAL,
                updatedAt REAL NOT NULL
            );
            """)
        guard let document = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = 'workspace.v1'") else { return }
        guard let legacy = try? JSONDecoder().decode(LegacyWorkspace.self, from: document) else {
            // Keep an unreadable document for diagnosis instead of blocking the ledger.
            try db.execute(sql: "UPDATE setting SET name = 'workspace.v1.unreadable' WHERE name = 'workspace.v1'")
            return
        }
        var preferences = legacy.preferences
        let accounts = try Set(String.fetchAll(db, sql: "SELECT id FROM account"))
        for index in preferences.cards.indices where preferences.cards[index].accountID.map({ !accounts.contains($0) }) ?? false {
            preferences.cards[index].accountID = nil
        }
        let now = Date().timeIntervalSinceReferenceDate
        try write(preferences, db: db, now: now)
        for (key, category) in legacy.categories ?? [:] {
            // An edit for a transaction that isn't in the ledger can never apply.
            guard let reference = TransactionKey(rowKey: key),
                  try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM ledgerTransaction WHERE accountID = ? AND id = ?)",
                                    arguments: [reference.accountID, reference.transactionID]) == true else { continue }
            try db.execute(sql: "INSERT INTO transactionOverride (accountID, transactionID, category, updatedAt) VALUES (?, ?, ?, ?)",
                           arguments: [reference.accountID, reference.transactionID, category, now])
        }
        try db.execute(sql: "DELETE FROM setting WHERE name = 'workspace.v1'")
    }

    // MARK: Reading

    static func read(_ db: Database) throws -> WorkspacePreferences {
        var result = WorkspacePreferences()
        result.budgets = try Row.fetchAll(db, sql: "SELECT * FROM budget ORDER BY position, id").map { row in
            BudgetLimit(id: try uuid(row["id"]), category: row["category"], limit: try LedgerStore.decode(row["amount"]),
                        currency: row["currency"])
        }
        result.goals = try Row.fetchAll(db, sql: "SELECT * FROM savingsGoal ORDER BY position, id").map { row in
            SavingsPlan(id: try uuid(row["id"]), name: row["name"], target: try LedgerStore.decode(row["target"]),
                        saved: try LedgerStore.decode(row["saved"]), monthly: try LedgerStore.decode(row["monthly"]),
                        currency: row["currency"])
        }
        result.cards = try Row.fetchAll(db, sql: "SELECT * FROM rewardCard ORDER BY position, id").map { row in
            CardPreference(id: try uuid(row["id"]), name: row["name"], baseRate: try LedgerStore.decode(row["baseRate"]),
                           category: row["category"], bonusRate: try LedgerStore.decode(row["bonusRate"]),
                           accountID: row["accountID"], annualFee: try LedgerStore.decode(row["annualFee"]),
                           currency: row["currency"])
        }
        if let data = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = 'card.bonuses.v1'") {
            let terms = try JSONDecoder().decode([String:BonusTerms].self, from: data)
            for index in result.cards.indices {
                let key = result.cards[index].id.uuidString
                result.cards[index].terms = terms[key]
            }
        }
        for (key, program) in try cardPrograms(db) {
            guard let index = result.cards.firstIndex(where: { $0.id.uuidString == key }) else { continue }
            result.cards[index].setProgram(program)
        }
        if let seconds = try Double?.fetchOne(db, sql: "SELECT lastSync FROM syncState WHERE source = ?", arguments: [syncSource]) {
            result.lastSync = seconds.map(Date.init(timeIntervalSinceReferenceDate:))
        }
        if let flag = try Data.fetchOne(db, sql: "SELECT data FROM setting WHERE name = ?", arguments: [menuBalanceSetting]) {
            guard flag.count == 1, flag[flag.startIndex] <= 1 else { throw LedgerStoreError.corruptLedger }
            result.showMenuBalance = flag[flag.startIndex] == 1
        }
        return result
    }

    private static func uuid(_ text: String) throws -> UUID {
        guard let value = UUID(uuidString: text) else { throw LedgerStoreError.corruptLedger }
        return value
    }

    // MARK: Writing

    static func write(_ new: WorkspacePreferences, db: Database, now: Double) throws {
        let old = try read(db)

        try reconcile(old: old.budgets, new: new.budgets, table: "budget", db: db) { item, position in
            try db.execute(sql: """
                INSERT INTO budget (id, category, amount, currency, position, updatedAt) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET category = excluded.category, amount = excluded.amount,
                    currency = excluded.currency, position = excluded.position, updatedAt = excluded.updatedAt
                """, arguments: [item.id.uuidString, item.category, try LedgerStore.encode(item.limit), item.currency, position, now])
        }
        try reconcile(old: old.goals, new: new.goals, table: "savingsGoal", db: db) { item, position in
            try db.execute(sql: """
                INSERT INTO savingsGoal (id, name, target, saved, monthly, currency, position, updatedAt) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, target = excluded.target, saved = excluded.saved,
                    monthly = excluded.monthly, currency = excluded.currency, position = excluded.position, updatedAt = excluded.updatedAt
                """, arguments: [item.id.uuidString, item.name, try LedgerStore.encode(item.target), try LedgerStore.encode(item.saved),
                                 try LedgerStore.encode(item.monthly), item.currency, position, now])
        }
        try reconcile(old: old.cards, new: new.cards, table: "rewardCard", db: db) { item, position in
            try db.execute(sql: """
                INSERT INTO rewardCard (id, name, baseRate, category, bonusRate, accountID, annualFee, currency, position, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, baseRate = excluded.baseRate, category = excluded.category,
                    bonusRate = excluded.bonusRate, accountID = excluded.accountID, annualFee = excluded.annualFee,
                    currency = excluded.currency, position = excluded.position, updatedAt = excluded.updatedAt
                """, arguments: [item.id.uuidString, item.name, try LedgerStore.encode(item.baseRate), item.category,
                                 try LedgerStore.encode(item.bonusRate), item.accountID, try LedgerStore.encode(item.annualFee),
                                 item.currency, position, now])
        }

        if old.cards != new.cards {
            let terms = Dictionary(uniqueKeysWithValues: new.cards.compactMap { card in card.terms.map { (card.id.uuidString, $0) } })
            if terms.isEmpty {
                try db.execute(sql: "DELETE FROM setting WHERE name = 'card.bonuses.v1'")
            } else {
                try db.execute(sql: "INSERT INTO setting (name, data) VALUES ('card.bonuses.v1', ?) ON CONFLICT(name) DO UPDATE SET data = excluded.data",
                               arguments: [try JSONEncoder().encode(terms)])
            }
            try saveCardPrograms(Dictionary(uniqueKeysWithValues: new.cards.compactMap { card in card.program.map { (card.id.uuidString, $0) } }), db: db)
        }

        if old.lastSync != new.lastSync {
            try db.execute(sql: """
                INSERT INTO syncState (source, lastSync, updatedAt) VALUES (?, ?, ?)
                ON CONFLICT(source) DO UPDATE SET lastSync = excluded.lastSync, updatedAt = excluded.updatedAt
                """, arguments: [syncSource, new.lastSync?.timeIntervalSinceReferenceDate, now])
        }
        if old.showMenuBalance != new.showMenuBalance {
            if let enabled = new.showMenuBalance {
                try db.execute(sql: """
                    INSERT INTO setting (name, data) VALUES (?, ?) ON CONFLICT(name) DO UPDATE SET data = excluded.data
                    """, arguments: [menuBalanceSetting, Data([enabled ? 1 : 0])])
            } else {
                try db.execute(sql: "DELETE FROM setting WHERE name = ?", arguments: [menuBalanceSetting])
            }
        }
    }

    /// Deletes removed items, then writes items that are new, changed or moved.
    private static func reconcile<Item: Identifiable & Equatable>(old: [Item], new: [Item], table: String, db: Database,
                                                                  upsert: (Item, Int) throws -> Void) throws where Item.ID == UUID {
        let kept = Set(new.map(\.id))
        for item in old where !kept.contains(item.id) {
            try db.execute(sql: "DELETE FROM \(table) WHERE id = ?", arguments: [item.id.uuidString])
        }
        let previous = Dictionary(old.enumerated().map { ($1.id, ($0, $1)) }, uniquingKeysWith: { first, _ in first })
        for (position, item) in new.enumerated() {
            if let (oldPosition, oldItem) = previous[item.id], oldPosition == position, oldItem == item { continue }
            try upsert(item, position)
        }
    }
}

/// The preferences document that schema v1 stored in the `workspace.v1` setting.
/// Fields that later releases added are optional here so any v1 document decodes.
private struct LegacyWorkspace: Decodable {
    struct Budget: Decodable { let id: UUID; let category: String; let limit: Decimal; let currency: String }
    struct Goal: Decodable { let id: UUID; let name: String; let target: Decimal; let saved: Decimal; let monthly: Decimal; let currency: String }
    struct Card: Decodable {
        let id: UUID; let name: String; let baseRate: Decimal; let category: String; let bonusRate: Decimal
        let accountID: String?; let annualFee: Decimal?; let currency: String?
    }

    let budgets: [Budget]?
    let goals: [Goal]?
    let cards: [Card]?
    let categories: [String: String]?
    let lastSync: Date?
    let showMenuBalance: Bool?

    var preferences: WorkspacePreferences {
        WorkspacePreferences(
            budgets: (budgets ?? []).map { BudgetLimit(id: $0.id, category: $0.category, limit: $0.limit, currency: $0.currency) },
            goals: (goals ?? []).map { SavingsPlan(id: $0.id, name: $0.name, target: $0.target, saved: $0.saved,
                                                   monthly: $0.monthly, currency: $0.currency) },
            cards: (cards ?? []).map { CardPreference(id: $0.id, name: $0.name, baseRate: $0.baseRate, category: $0.category,
                                                      bonusRate: $0.bonusRate, accountID: $0.accountID,
                                                      annualFee: $0.annualFee ?? 0, currency: $0.currency) },
            lastSync: lastSync, showMenuBalance: showMenuBalance)
    }
}
