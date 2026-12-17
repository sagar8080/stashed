import FinanceCore
import Foundation
import GRDB

extension LedgerStore {
    public func setOwnership(_ value: Ownership, accountID: String) throws {
        try queue.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO accountOwnership VALUES (?, ?)", arguments: [accountID, value.rawValue])
        }
    }

    public func setEconomicKind(_ kind: EconomicKind?, for key: TransactionKey, splitID: String = "") throws {
        try queue.write { db in
            try LedgerEdits.requireTransaction(key, db: db)
            if !splitID.isEmpty {
                guard try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM transactionSplit WHERE accountID = ? AND transactionID = ? AND stableID = ?)
                    """, arguments: [key.accountID, key.transactionID, splitID]) == true else { throw LedgerStoreError.invalidSplit }
            }
            try db.execute(sql: "DELETE FROM economicOverride WHERE accountID = ? AND transactionID = ? AND splitID = ?",
                           arguments: [key.accountID, key.transactionID, splitID])
            if let kind {
                try db.execute(sql: "INSERT INTO economicOverride VALUES (?, ?, ?, ?)",
                               arguments: [key.accountID, key.transactionID, splitID, kind.rawValue])
            }
        }
    }

    public func documentDigests() throws -> Set<String> {
        try queue.read { db in Set(try String.fetchAll(db, sql: "SELECT digest FROM statementDocument")) }
    }

    public func statementDrafts() throws -> [StatementDraft] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT digest, payload FROM statementDraft ORDER BY rowid").map { row in
                let draft = try JSONDecoder().decode(StatementDraft.self, from: row["payload"] as Data)
                guard draft.id == row["digest"] as String else { throw LedgerStoreError.corruptLedger }
                return draft
            }
        }
    }

    /// Only the editable rows change. Preserve the source balances and account identity.
    public func saveDraftRows(_ rows: [StatementDraft.Entry], digest: String) throws {
        try queue.write { db in
            guard !rows.isEmpty, let data = try Data.fetchOne(db, sql: "SELECT payload FROM statementDraft WHERE digest = ?",
                                                             arguments: [digest]) else { throw LedgerStoreError.invalidReference }
            var draft = try JSONDecoder().decode(StatementDraft.self, from: data)
            guard draft.id == digest, Set(rows.map(\.id)).count == rows.count else { throw LedgerStoreError.invalidReference }
            // Unedited source errors can stay in a draft while another row
            // is corrected. Never introduce a new inexact value by editing.
            let original = Dictionary(draft.rows.map { ($0.id, $0.amount) }, uniquingKeysWith: { first, _ in first })
            for row in rows {
                guard !row.amount.isNaN else { throw LedgerStoreError.invalidAmount }
                if let currency = draft.currency, original[row.id] != row.amount,
                   !CurrencyPrecision.isExact(row.amount, currency: currency) { throw LedgerStoreError.invalidAmount }
            }
            draft.rows = rows
            try db.execute(sql: "UPDATE statementDraft SET payload = ? WHERE digest = ?",
                           arguments: [try JSONEncoder().encode(draft), digest])
        }
    }

    public func discardDraft(_ digest: String) throws {
        try queue.write { db in
            try db.execute(sql: "DELETE FROM statementDraft WHERE digest = ?", arguments: [digest])
        }
    }

    /// One transaction for all accepted documents. Preserve the history of each source independently.
    public func importDocuments(_ documents: [StatementEvidence], group: UUID, now: Date = Date(),
                                drafts: [StatementDraft] = [], resolving: String? = nil) throws -> Int {
        try queue.write { db in
            if let resolving {
                guard documents.count == 1, let document = documents.first, document.digest == resolving, drafts.isEmpty,
                      document.snapshot.accounts.count == 1, let account = document.snapshot.accounts.first,
                      let payload = try Data.fetchOne(db, sql: "SELECT payload FROM statementDraft WHERE digest = ?",
                                                      arguments: [resolving]) else {
                    throw LedgerStoreError.invalidReference
                }
                // Check immutable evidence inside the write transaction too.
                // A caller must not bypass cent validation by changing the unit.
                let source = try JSONDecoder().decode(StatementDraft.self, from: payload)
                guard source.id == resolving, source.kind.map({ $0 == account.kind }) ?? true,
                      source.currency.map({ $0.uppercased() == account.currency.uppercased() }) ?? true,
                      source.end.map({ Calendar.current.isDate($0, inSameDayAs: account.asOf) }) ?? true,
                      source.closing.map({ $0 == account.balance }) ?? true else { throw LedgerStoreError.invalidReference }
                if let opening = source.opening, !CurrencyPrecision.isExact(opening, currency: account.currency) {
                    throw LedgerStoreError.invalidAmount
                }
                try db.execute(sql: "DELETE FROM statementDraft WHERE digest = ?", arguments: [resolving])
                guard db.changesCount == 1 else { throw LedgerStoreError.invalidReference }
            }
            var count = 0
            for document in documents {
                try Task.checkCancellation()
                if try String.fetchOne(db, sql: "SELECT batchID FROM statementDocument WHERE digest = ?", arguments: [document.digest]) != nil {
                    if resolving != nil { throw LedgerStoreError.invalidReference }
                    continue
                }
                if try String.fetchOne(db, sql: "SELECT digest FROM statementDraft WHERE digest = ?", arguments: [document.digest]) != nil { continue }
                let id = UUID()
                guard document.validStructure else { throw LedgerStoreError.invalidReference }
                for account in document.snapshot.accounts {
                    if let prior = try String.fetchOne(db, sql: "SELECT currency FROM account WHERE id = ?", arguments: [account.id]),
                       prior.uppercased() != account.currency.uppercased() { throw LedgerStoreError.invalidReference }
                }
                var snapshot = document.snapshot
                if !document.intervals.isEmpty { snapshot.statementIntervals = document.intervals }
                let label = resolving == nil ? "Statement" : "Reviewed statement"
                try LedgerHistory.record(snapshot, id: id, source: .init(.statement, label: label), at: now, db: db)
                try db.execute(sql: "INSERT INTO statementDocument VALUES (?, ?, ?)",
                               arguments: [document.digest, id.uuidString, group.uuidString])
                for (account, suffix) in document.suffixes {
                    guard document.snapshot.accounts.contains(where: { $0.id == account }) else { throw LedgerStoreError.invalidReference }
                    try db.execute(sql: "INSERT INTO statementSuffix VALUES (?, ?, ?)", arguments: [id.uuidString, account, suffix])
                }
                count += 1
            }
            for draft in drafts {
                try Task.checkCancellation()
                guard !draft.id.isEmpty, !draft.rows.isEmpty, Set(draft.rows.map(\.id)).count == draft.rows.count,
                      draft.opening?.isNaN != true, draft.closing?.isNaN != true,
                      draft.rows.allSatisfy({ !$0.amount.isNaN }) else { throw LedgerStoreError.invalidReference }
                let data = try JSONEncoder().encode(draft)
                try db.execute(sql: """
                    INSERT OR IGNORE INTO statementDraft (digest, payload)
                    SELECT ?, ? WHERE NOT EXISTS(SELECT 1 FROM statementDocument WHERE digest = ?)
                    """, arguments: [draft.id, data, draft.id])
            }
            try Task.checkCancellation()
            return count
        }
    }

    public func undoDocuments(_ group: UUID) throws {
        try queue.write { db in
            let ids = try String.fetchAll(db, sql: "SELECT batchID FROM statementDocument WHERE groupID = ?", arguments: [group.uuidString])
            for id in ids { _ = try LedgerHistory.undo(id, db: db) }
        }
    }
}
