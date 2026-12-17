import Foundation

/// Source identifiers are the same account-scoped hashes used for historical Plaid imports.
/// The snapshot contains balances and only the posted rows changed since the last cursor.
public struct PlaidDelta: Sendable, Codable {
    public let snapshot: LedgerSnapshot
    public let suffixes: [String: String]
    public let removed: [TransactionKey]
    public let nextCursor: String
    public let historyComplete: Bool
    public let isSandbox: Bool
    /// Source keys with an explicit, reliable detailed Plaid spending category.
    /// Absence on older payloads grants no authority to replace a statement label.
    public struct PendingCredit: Codable, Equatable, Sendable {
        public let key: TransactionKey
        public let amount: Decimal
        public let date: Date
        public init(key: TransactionKey, amount: Decimal, date: Date) {
            self.key = key
            self.amount = amount
            self.date = date
        }
    }
    public let pendingCredits: [PendingCredit]?
    public let detailedExpenses: [TransactionKey]?

    public init(snapshot: LedgerSnapshot, suffixes: [String: String], removed: [TransactionKey], nextCursor: String,
                historyComplete: Bool = true, isSandbox: Bool = false, detailedExpenses: [TransactionKey] = [], pendingCredits: [PendingCredit] = []) {
        self.pendingCredits = pendingCredits.isEmpty ? nil : pendingCredits
        self.snapshot = snapshot
        self.suffixes = suffixes
        self.removed = removed
        self.nextCursor = nextCursor
        self.historyComplete = historyComplete
        self.isSandbox = isSandbox
        self.detailedExpenses = detailedExpenses.isEmpty ? nil : detailedExpenses
    }
}

public enum PlaidImportError: Error, Equatable, Sendable, LocalizedError {
    case needsReview, staleCursor, conflict, statementConflict

    public var errorDescription: String? {
        switch self {
        case .needsReview: "Choose the matching account or confirm that this is a new account."
        case .staleCursor: "The bank connection changed during this update. Sync again."
        case .conflict: "The bank update conflicts with saved records. Check the accounts and transactions before syncing again."
        case .statementConflict: "A bank transaction disagrees with a verified statement. No changes were saved. Compare the statement and account under Accounts, correct the import if needed, then sync again."
        }
    }
}

/// Resolves account and row identities before the storage layer writes any reports.
/// Every mapping is scoped to one link. Rows reported only by hand are never match candidates.
public struct PlaidImportPlan: Sendable {
    public let snapshot: LedgerSnapshot
    public let accounts: [String: String]
    public let transactions: [TransactionKey: TransactionKey]

    public init(_ delta: PlaidDelta, stored: LedgerSnapshot, suffixes: [String: String],
                statementRows: Set<TransactionKey>, mappedAccounts: [String: String],
                mappedRows: [TransactionKey: TransactionKey], requested: [String: String],
                categoryHistory: PlaidDelta? = nil, independentCategories: [TransactionKey: String] = [:],
                calendar: Calendar = .current) throws {
        let source = delta.snapshot
        let accountIDs = Set(source.accounts.map(\.id))
        guard !delta.nextCursor.isEmpty, !accountIDs.contains(""), accountIDs.count == source.accounts.count,
              requested.keys.allSatisfy(accountIDs.contains), delta.suffixes.keys.allSatisfy(accountIDs.contains),
              delta.suffixes.values.allSatisfy({ $0.utf8.count == 4 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              Set(stored.accounts.map(\.id)).count == stored.accounts.count,
              Set(mappedAccounts.values).count == mappedAccounts.count,
              Set(mappedRows.values).count == mappedRows.count else { throw PlaidImportError.conflict }

        let observed = Dictionary(uniqueKeysWithValues: source.accounts.map { ($0.id, $0) })
        let local = Dictionary(uniqueKeysWithValues: stored.accounts.map { ($0.id, $0) })
        // Only checking, savings and card cash units are settled in a currency's
        // minor unit. Preserve non-cash valuations and provider units for review.
        func validAmount(_ amount: Decimal, in account: FinancialAccount) -> Bool {
            guard !amount.isNaN, !account.currency.isEmpty else { return false }
            guard [.checking, .savings, .credit].contains(account.kind),
                  CurrencyPrecision.isValid(account.currency) else { return true }
            return CurrencyPrecision.isExact(amount, currency: account.currency)
        }
        let removed = Set(delta.removed)
        guard removed.allSatisfy({ !$0.accountID.isEmpty && !$0.transactionID.isEmpty }) else { throw PlaidImportError.conflict }
        var incoming = [LedgerTransaction](), seen = [TransactionKey: LedgerTransaction]()
        for row in source.transactions {
            let sourceKey = TransactionKey(row)
            guard let account = observed[row.accountID], !row.id.isEmpty, !row.merchant.isEmpty,
                  validAmount(row.amount, in: account),
                  row.date.timeIntervalSinceReferenceDate.isFinite, !row.isPending, !removed.contains(sourceKey) else {
                throw PlaidImportError.conflict
            }
            if let duplicate = seen[sourceKey] {
                guard duplicate == row else { throw PlaidImportError.conflict }
            } else {
                seen[sourceKey] = row
                incoming.append(row)
            }
        }

        let posted = stored.transactions.filter { !$0.isPending && $0.splitParentID == nil && statementRows.contains(TransactionKey($0)) }
        let reports = Dictionary(grouping: posted, by: \.accountID)
        let changes = Dictionary(grouping: incoming, by: \.accountID)
        var targetIDs = mappedAccounts
        var used = Set(mappedAccounts.values)
        var result = LedgerSnapshot()
        for account in source.accounts {
            try Task.checkCancellation()
            guard validAmount(account.balance, in: account), account.asOf.timeIntervalSinceReferenceDate.isFinite,
                  !account.institution.isEmpty, !account.name.isEmpty else {
                throw PlaidImportError.conflict
            }
            let suffix = delta.suffixes[account.id]
            let targetID: String
            if let mapped = mappedAccounts[account.id] {
                guard local[mapped] != nil, requested[account.id].map({ $0 == mapped }) ?? true else {
                    throw PlaidImportError.conflict
                }
                targetID = mapped
            } else {
                if let chosen = requested[account.id] {
                    guard chosen == account.id || local[chosen] != nil else { throw PlaidImportError.conflict }
                    targetID = chosen
                } else {
                    targetID = try Self.match(account, suffix: suffix, changes: changes[account.id] ?? [],
                                              stored: stored, suffixes: suffixes, reports: reports,
                                              historyComplete: delta.historyComplete, calendar: calendar)
                }
                guard used.insert(targetID).inserted else { throw PlaidImportError.needsReview }
            }
            targetIDs[account.id] = targetID
            if var target = local[targetID] {
                guard target.kind == account.kind, target.currency.uppercased() == account.currency.uppercased() else {
                    throw PlaidImportError.conflict
                }
                if let prior = suffixes[targetID], let suffix, prior != suffix { throw PlaidImportError.conflict }
                target.balance = account.balance
                target.asOf = account.asOf
                result.accounts.append(target)
            } else {
                result.accounts.append(account)
            }
        }

        var balanceIDs = Set<String>()
        for balance in source.balances {
            guard let account = observed[balance.accountID], balance.amount == account.balance,
                  balance.date == account.asOf, balanceIDs.insert(balance.accountID).inserted else {
                throw PlaidImportError.conflict
            }
        }
        result.balances = result.accounts.map { AccountBalance(accountID: $0.id, date: $0.asOf, amount: $0.balance) }

        let indexed = Dictionary(grouping: posted, by: { Posting($0, account: $0.accountID, calendar: calendar) })
        let occupied = Set(stored.transactions.map(TransactionKey.init))
        guard occupied.count == stored.transactions.count else { throw PlaidImportError.conflict }
        let byID = Dictionary(uniqueKeysWithValues: posted.map { (TransactionKey($0), $0) })
        // A single update can replace a source ID. The independent posting is
        // available to match again only if its old binding is retired here.
        // Plaid-only rows are absent from the independent posting index.
        let linked = Set(mappedRows.compactMap { removed.contains($0.key) ? nil : $0.value })
        let intervals = Dictionary(grouping: stored.statementIntervals ?? [], by: \.accountID)
        let detailedExpenses = Set(delta.detailedExpenses ?? [])
        func enrichedCategory(_ row: LedgerTransaction, for key: TransactionKey, current: String, detailed: Bool) -> String {
            let proposed = row.category
            if statementRows.contains(key) {
                let independent = independentCategories[key] ?? current
                if !LedgerHealth.isUncategorized(independent) {
                    // Keep the source report intact. Only a reliable, matched
                    // purchase can refine a printed catch-all in the bank report.
                    // A manual category or rule still wins in the overlay.
                    guard LocalSpendingCategory.isFallback(independent) else { return independent }
                    guard detailed, row.amount < 0, LocalSpendingCategory.allowed.contains(proposed) else { return current }
                }
            }
            let old = SpendingCategory.key(current), new = SpendingCategory.key(proposed)
            guard !LedgerHealth.isUncategorized(new), new != old else { return current }
            return Self.specificity(new) >= Self.specificity(old) ? proposed : current
        }
        var bindings = [TransactionKey: TransactionKey](), claimed = Set<TransactionKey>()
        for row in incoming {
            try Task.checkCancellation()
            guard let target = targetIDs[row.accountID] else { throw PlaidImportError.conflict }
            let sourceKey = TransactionKey(row)
            let posting = Posting(row, account: target, calendar: calendar)
            let covered = intervals[target]?.contains {
                calendar.startOfDay(for: $0.firstDay) <= posting.day && posting.day <= calendar.startOfDay(for: $0.lastDay)
            } ?? false
            let key: TransactionKey
            if let mapped = mappedRows[sourceKey] {
                guard mapped.accountID == target else { throw PlaidImportError.conflict }
                if let statement = byID[mapped], Posting(statement, account: target, calendar: calendar) != posting ||
                    !Self.sameMerchant(statement, row) {
                    throw covered ? PlaidImportError.statementConflict : PlaidImportError.conflict
                }
                key = mapped
            } else {
                let options = (indexed[posting] ?? []).filter { !linked.contains(TransactionKey($0)) }
                if !options.isEmpty {
                    // Bank enrichment often strips card processor or POS prefixes. Do
                    // not add a second charge when that difference cannot be resolved.
                    let matches = options.filter { Self.sameMerchant($0, row) }
                    guard matches.count == 1, let match = matches.first else {
                        throw covered ? PlaidImportError.statementConflict : PlaidImportError.conflict
                    }
                    key = TransactionKey(match)
                } else {
                    // A verified interval attests to every posting, including
                    // days with no activity. A sync date window does not.
                    guard !covered else { throw PlaidImportError.statementConflict }
                    key = TransactionKey(accountID: target, transactionID: row.id)
                    guard !occupied.contains(key), !linked.contains(key) else { throw PlaidImportError.conflict }
                }
            }
            guard claimed.insert(key).inserted else { throw PlaidImportError.conflict }
            bindings[sourceKey] = key
            if var statement = byID[key] {
                statement.category = enrichedCategory(row, for: key, current: statement.category,
                                                       detailed: detailedExpenses.contains(sourceKey))
                result.transactions.append(statement)
            } else {
                result.transactions.append(LedgerTransaction(id: key.transactionID, accountID: target, date: row.date,
                    merchant: row.merchant, amount: row.amount, category: row.category))
            }
        }
        if let history = categoryHistory {
            // A historical replay is category evidence only. It must never add,
            // revive, delete or re-date a row, or replace a newer incremental change.
            guard !history.isSandbox, !delta.isSandbox else { throw PlaidImportError.conflict }
            let prior = Dictionary(uniqueKeysWithValues: stored.transactions.map { (TransactionKey($0), $0) })
            let historyAccounts = Dictionary(grouping: history.snapshot.accounts, by: \.id)
            let detailedHistory = Set(history.detailedExpenses ?? [])
            let retired = removed.union(history.removed)
            var visited = Set<TransactionKey>()
            for row in history.snapshot.transactions {
                try Task.checkCancellation()
                let sourceKey = TransactionKey(row)
                guard visited.insert(sourceKey).inserted else { throw PlaidImportError.conflict }
                guard !row.isPending, !retired.contains(sourceKey), seen[sourceKey] == nil,
                      let key = mappedRows[sourceKey], mappedAccounts[row.accountID] == key.accountID,
                      !claimed.contains(key), let fresh = observed[row.accountID],
                      let versions = historyAccounts[row.accountID], versions.count == 1,
                      versions[0].kind == fresh.kind, versions[0].currency.uppercased() == fresh.currency.uppercased(),
                      var original = prior[key], !original.isPending, original.amount == row.amount,
                      calendar.isDate(original.date, inSameDayAs: row.date)
                else { continue }
                let category = enrichedCategory(row, for: key, current: original.category,
                                                detailed: detailedHistory.contains(sourceKey))
                guard category != original.category else { continue }
                original.category = category
                bindings[sourceKey] = key
                claimed.insert(key)
                result.transactions.append(original)
            }
        }
        accounts = targetIDs
        transactions = bindings
        snapshot = result
    }

    // A replay can lack the detailed code that supported the stored category.
    // Keep that detail while allowing old catch-all labels to be refined.
    private static func specificity(_ key: String) -> Int {
        if LedgerHealth.isUncategorized(key) { return 0 }
        switch key {
        case "other", "others": return 1
        case "unclassified purchases": return 2
        case "general services", "government & nonprofits": return 3
        default: return 4
        }
    }

    private struct Posting: Hashable {
        let account: String
        let day: Date
        let amount: Decimal

        init(_ row: LedgerTransaction, account: String, calendar: Calendar) {
            self.account = account
            day = calendar.startOfDay(for: row.date)
            amount = row.amount
        }
    }

    private static func sameMerchant(_ a: LedgerTransaction, _ b: LedgerTransaction) -> Bool {
        let x = MerchantText.normalized(a.merchant), y = MerchantText.normalized(b.merchant)
        return !x.isEmpty && !y.isEmpty && (x == y || ImportOverlap.matchingDescription(x, y))
    }

    private static func match(_ account: FinancialAccount, suffix: String?, changes: [LedgerTransaction],
                              stored: LedgerSnapshot, suffixes: [String: String], reports: [String: [LedgerTransaction]],
                              historyComplete: Bool, calendar: Calendar) throws -> String {
        let institution = MerchantText.normalized(account.institution)
        let candidates = stored.accounts.filter { prior in
            if prior.id == account.id { return true }
            guard prior.kind == account.kind, prior.currency.uppercased() == account.currency.uppercased() else { return false }
            if let suffix, let old = suffixes[prior.id] { return old == suffix }
            return MerchantText.normalized(prior.institution) == institution
        }
        guard !candidates.isEmpty else { return account.id }
        guard candidates.count == 1, let existing = candidates.first, let suffix, suffixes[existing.id] == suffix,
              !institution.isEmpty, institution != "plaid", MerchantText.normalized(existing.institution) == institution else {
            throw PlaidImportError.needsReview
        }
        let known = Dictionary(grouping: reports[existing.id] ?? [], by: { Posting($0, account: existing.id, calendar: calendar) })
        let overlap = changes.contains { row in
            guard row.amount != 0, let options = known[Posting(row, account: existing.id, calendar: calendar)] else { return false }
            return options.contains { sameMerchant($0, row) }
        }
        let balance = stored.balances.contains {
            $0.accountID == existing.id && $0.amount == account.balance && calendar.isDate($0.date, inSameDayAs: account.asOf)
        }
        guard overlap || (historyComplete && balance) else { throw PlaidImportError.needsReview }
        return existing.id
    }
}
