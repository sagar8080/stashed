import Foundation
import FinanceCore
import GRDB

/// Deleting the last report cascades through the edit tables. Keep those
/// corrections with the retirement record so undo can restore them too.
struct PlaidRemovedEdits: Codable {
    let edit: TransactionEdit?
    let splits: [SplitLine]
    let purposes: [String: EconomicKind]
    let transfers: [TransferPair: Bool]

    static func save(_ overlay: LedgerOverlay, key: TransactionKey, batch: String, db: Database) throws {
        let lines = overlay.splits[key] ?? []
        var kinds = [String: EconomicKind]()
        kinds[""] = overlay.evidence.overrides[key]
        for id in lines.compactMap(\.identity) {
            kinds[id] = overlay.evidence.overrides[TransactionKey(accountID: key.accountID, transactionID: id)]
        }
        var pairs = [TransferPair: Bool]()
        for pair in overlay.linkedTransfers where pair.outflow == key || pair.inflow == key { pairs[pair] = true }
        for pair in overlay.rejectedTransfers where pair.outflow == key || pair.inflow == key { pairs[pair] = false }
        let edit = overlay.edits[key]
        guard edit != nil || !lines.isEmpty || !kinds.isEmpty || !pairs.isEmpty else { return }
        let data = try JSONEncoder().encode(Self(edit: edit, splits: lines, purposes: kinds, transfers: pairs))
        try db.execute(sql: "UPDATE plaidRemoval SET savedEdits = ? WHERE batchID = ? AND accountID = ? AND id = ?",
                       arguments: [data, batch, key.accountID, key.transactionID])
    }

    static func pending(_ batch: String, db: Database) throws -> [(TransactionKey, Self)] {
        // Never overwrite a newer posting or its edits.
        try Row.fetchAll(db, sql: """
            SELECT DISTINCT accountID, id, savedEdits FROM plaidRemoval d
            WHERE batchID = ? AND savedEdits IS NOT NULL AND NOT EXISTS (
                SELECT 1 FROM ledgerTransaction t WHERE t.accountID = d.accountID AND t.id = d.id
            )
            """, arguments: [batch]).map {
                (TransactionKey(accountID: $0["accountID"], transactionID: $0["id"]),
                 try JSONDecoder().decode(Self.self, from: $0["savedEdits"] as Data))
            }
    }

    func restore(_ key: TransactionKey, db: Database) throws {
        let args: StatementArguments = [key.accountID, key.transactionID]
        guard let posting = try LedgerEdits.postingAmount(key, db: db) else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if let edit {
            try db.execute(sql: """
                INSERT INTO transactionEdit (accountID, transactionID, category, merchant, note, isHidden, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: args + [edit.category, edit.merchant, edit.note, edit.isHidden, now])
        }
        if SplitLine.isValid(splits, total: posting.amount, currency: posting.currency) {
            for (position, line) in splits.enumerated() {
                try db.execute(sql: """
                    INSERT INTO transactionSplit (accountID, transactionID, position, category, amount, note, stableID)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: args + [position, line.category, try LedgerStore.encode(line.amount), line.note, line.identity])
            }
        }
        for (id, purpose) in purposes {
            try db.execute(sql: """
                INSERT INTO economicOverride SELECT ?1, ?2, ?3, ?4 WHERE ?3 = '' OR EXISTS (
                    SELECT 1 FROM transactionSplit WHERE accountID = ?1 AND transactionID = ?2 AND stableID = ?3
                )
                """, arguments: args + [id, purpose.rawValue])
        }
    }

    func restoreTransfers(db: Database) throws {
        let now = Date().timeIntervalSinceReferenceDate
        for (pair, linked) in transfers {
            if linked, try !LedgerEdits.canConfirmTransfer(pair, db: db) { continue }
            try db.execute(sql: """
                INSERT OR IGNORE INTO transferDecision SELECT ?1, ?2, ?3, ?4, ?5, ?6
                WHERE EXISTS (SELECT 1 FROM ledgerTransaction WHERE accountID = ?1 AND id = ?2)
                  AND EXISTS (SELECT 1 FROM ledgerTransaction WHERE accountID = ?3 AND id = ?4)
                  AND (NOT ?5 OR NOT EXISTS (
                      SELECT 1 FROM transferDecision WHERE isLinked AND (
                          (outAccountID, outID) IN ((?1, ?2), (?3, ?4)) OR (inAccountID, inID) IN ((?1, ?2), (?3, ?4))
                      )
                  ))
                """, arguments: [pair.outflow.accountID, pair.outflow.transactionID,
                                 pair.inflow.accountID, pair.inflow.transactionID, linked, now])
        }
    }
}
