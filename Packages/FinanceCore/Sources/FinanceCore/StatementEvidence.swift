import Foundation

/// Structured document evidence. No file URL or original bytes cross the storage boundary.
public struct StatementEvidence: Sendable, Codable {
    public let digest: String
    public var snapshot: LedgerSnapshot
    public var intervals: [StatementInterval]
    public var suffixes: [String: String]

    public init(digest: String, snapshot: LedgerSnapshot, intervals: [StatementInterval] = [], suffixes: [String: String] = [:]) {
        self.digest = digest
        self.snapshot = snapshot
        self.intervals = intervals
        self.suffixes = suffixes
    }
}

/// Resolve the whole selection in a deterministic order before the first database write.
public struct StatementPlan: Sendable {
    public private(set) var accepted = [StatementEvidence]()
    public private(set) var deferred = [StatementEvidence]()
    public private(set) var unchanged = 0

    public init(_ files: [StatementEvidence], stored: LedgerSnapshot, suffixes: [String: String],
                known: Set<String>, calendar: Calendar = .current) {
        var seen = known, ledger = stored, endings = suffixes
        var pending = files.sorted {
            let a = $0.snapshot.accounts.map(\.asOf).min() ?? .distantPast
            let b = $1.snapshot.accounts.map(\.asOf).min() ?? .distantPast
            return a == b ? $0.digest < $1.digest : a < b
        }.filter { seen.insert($0.digest).inserted }
        unchanged = files.count - pending.count
        // Conflicting documents in the same drop must not pick a winner by filename.
        struct Close: Hashable { let id: String; let day: Date }
        var closes = [Close: Decimal](), conflictingDates = Set<Close>()
        var observed = [TransactionKey: LedgerTransaction](), conflictingIDs = Set<TransactionKey>()
        var reportedSuffixes = [String: String](), conflictingSuffixes = Set<String>()
        var conflicts = Set<String>()
        // Quarantine invalid documents before comparing evidence, so a malformed
        // file cannot prevent independent valid documents from being processed.
        pending.removeAll { file in
            guard file.validStructure, !file.suffixes.contains(where: { id, suffix in
                suffixes[id].map { $0 != suffix } ?? false
            }) else {
                deferred.append(file)
                return true
            }
            return false
        }
        for file in pending {
            for (id, suffix) in file.suffixes {
                if let prior = reportedSuffixes[id], prior != suffix { conflictingSuffixes.insert(id) }
                reportedSuffixes[id] = suffix
            }
            for balance in file.closes {
                let key = Close(id: balance.accountID, day: calendar.startOfDay(for: balance.date))
                if let old = closes[key], old != balance.amount { conflictingDates.insert(key) }
                closes[key] = balance.amount
            }
            for row in file.snapshot.transactions {
                let key = TransactionKey(row)
                if let old = observed[key], old.amount != row.amount || old.date != row.date || old.merchant != row.merchant {
                    conflictingIDs.insert(key)
                }
                observed[key] = row
            }
        }
        // If A and B agree and C conflicts, all three are disputed. Tracking
        // only the last digest seen would allow A to win by input order.
        for file in pending where file.closes.contains(where: {
            conflictingDates.contains(Close(id: $0.accountID, day: calendar.startOfDay(for: $0.date)))
        }) || file.snapshot.transactions.contains(where: { conflictingIDs.contains(TransactionKey($0)) }) ||
            file.suffixes.keys.contains(where: conflictingSuffixes.contains) {
            conflicts.insert(file.digest)
        }
        // A later document can supply continuity for an earlier masked statement.
        while !pending.isEmpty {
            var waiting = [StatementEvidence]()
            for file in pending {
                guard !conflicts.contains(file.digest),
                      let resolved = Self.resolve(file, in: ledger, suffixes: endings, calendar: calendar) else {
                    waiting.append(file)
                    continue
                }
                accepted.append(resolved)
                let ids = Set(ledger.accounts.map(\.id))
                ledger.accounts += resolved.snapshot.accounts.filter { !ids.contains($0.id) }
                ledger.balances += resolved.snapshot.balances
                ledger.transactions += resolved.snapshot.transactions
                endings.merge(resolved.suffixes) { old, _ in old }
            }
            if waiting.count == pending.count { deferred += waiting; break }
            pending = waiting
        }
    }

    private static func resolve(_ file: StatementEvidence, in stored: LedgerSnapshot,
                                suffixes: [String: String], calendar: Calendar) -> StatementEvidence? {
        var result = file
        let snapshot = file.snapshot
        guard !snapshot.accounts.isEmpty, Set(snapshot.transactions.map(TransactionKey.init)).count == snapshot.transactions.count else { return nil }
        for account in snapshot.accounts {
            let candidates = stored.accounts.filter { old in
                if old.id == account.id { return true }
                return file.suffixes[account.id] != nil && suffixes[old.id] == file.suffixes[account.id] &&
                    old.kind == account.kind && old.currency.uppercased() == account.currency.uppercased() &&
                    MerchantText.normalized(old.institution) == MerchantText.normalized(account.institution)
            }
            guard candidates.count <= 1 else { return nil }
            guard let existing = candidates.first else { continue }
            guard existing.kind == account.kind, existing.currency.uppercased() == account.currency.uppercased() else { return nil }
            if let prior = suffixes[existing.id], let printed = file.suffixes[account.id], prior != printed { return nil }
            let reports = stored.balances.filter { $0.accountID == existing.id } +
                [AccountBalance(accountID: existing.id, date: existing.asOf, amount: existing.balance)]
            var sharedBalances = [Date: Decimal]()
            for close in file.closes where close.accountID == account.id {
                for prior in reports where calendar.isDate(prior.date, inSameDayAs: close.date) {
                    guard prior.amount == close.amount else { return nil }
                    sharedBalances[calendar.startOfDay(for: close.date)] = close.amount
                }
            }
            var continuous = !sharedBalances.isEmpty
            let old = stored.transactions.filter { $0.accountID == existing.id && !$0.isPending && $0.splitParentID == nil }
            let incoming = snapshot.transactions.filter { $0.accountID == account.id }
            let held = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for row in incoming where !row.isPending {
                if let previous = held[row.id] {
                    guard previous.amount == row.amount, previous.date == row.date, previous.merchant == row.merchant else { return nil }
                    continuous = true
                }
            }
            // An existing manually named account keeps its identity. A masked statement
            // needs independent balance continuity even if the generated ID matches.
            let exactProvider = account.id == existing.id && account.id.hasPrefix("ofx:")
            guard exactProvider || continuous else { return nil }
            if account.id != existing.id {
                guard !account.id.hasPrefix("ofx:"), !result.snapshot.accounts.contains(where: { $0.id == existing.id }) else { return nil }
                result.assign(account, to: existing)
            }
            guard reconcileIdentities(in: &result.snapshot, accountID: existing.id, posted: held,
                                      balances: sharedBalances, calendar: calendar) else { return nil }
        }
        return result.validStructure ? result : nil
    }

    /// A CSV with transaction IDs and a PDF without them can describe the same
    /// statement. Reuse identities only when the entire set of postings between
    /// two independently matching balances agrees, including repeated purchases.
    private static func reconcileIdentities(in snapshot: inout LedgerSnapshot, accountID: String,
                                            posted: [String: LedgerTransaction], balances: [Date: Decimal],
                                            calendar: Calendar) -> Bool {
        struct Posting: Hashable { let day: Date; let amount: Decimal; let merchant: String }
        func key(_ row: LedgerTransaction) -> Posting {
            Posting(day: calendar.startOfDay(for: row.date), amount: row.amount, merchant: MerchantText.normalized(row.merchant))
        }
        let incoming = snapshot.transactions.filter { $0.accountID == accountID && !$0.isPending }
        let claimed = Set(incoming.map(\.id))
        let unmatched = posted.values.filter { !claimed.contains($0.id) }
        guard !unmatched.isEmpty else { return true }
        let old = Dictionary(grouping: unmatched, by: key)
        let fresh = incoming.filter { posted[$0.id] == nil }
        let collisions = fresh.filter { row in
            guard let candidates = old[key(row)] else { return false }
            return row.id.hasPrefix("csv-tx:") || candidates.contains { $0.id.hasPrefix("csv-tx:") }
        }
        guard !collisions.isEmpty else { return true }
        guard let start = balances.keys.min(), let end = balances.keys.max(),
              let opening = balances[start], let closing = balances[end], start < end else { return false }
        func covered(_ row: LedgerTransaction) -> Bool {
            let day = calendar.startOfDay(for: row.date)
            return start < day && day <= end
        }
        guard collisions.allSatisfy(covered),
              incoming.filter(covered).reduce(opening, { $0 + $1.amount }) == closing else { return false }
        var available = Dictionary(grouping: unmatched.filter(covered).sorted { $0.id > $1.id }, by: key)
        for index in snapshot.transactions.indices {
            let row = snapshot.transactions[index]
            guard row.accountID == accountID, !row.isPending, posted[row.id] == nil, covered(row) else { continue }
            let posting = key(row)
            guard !posting.merchant.isEmpty, let match = available[posting]?.popLast(),
                  row.id.hasPrefix("csv-tx:") || match.id.hasPrefix("csv-tx:") else { return false }
            snapshot.transactions[index] = match
        }
        return available.values.allSatisfy(\.isEmpty)
    }
}

extension StatementEvidence {
    fileprivate var closes: [AccountBalance] {
        snapshot.balances + snapshot.accounts.map { AccountBalance(accountID: $0.id, date: $0.asOf, amount: $0.balance) }
    }

    public var validStructure: Bool {
        let ids = Set(snapshot.accounts.map(\.id))
        guard !digest.isEmpty, !ids.isEmpty, !ids.contains(""), ids.count == snapshot.accounts.count,
              snapshot.accounts.allSatisfy({ CurrencyPrecision.isValid($0.currency) }) else { return false }
        let precision = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, CurrencyPrecision.digits($0.currency)) })
        let valuationIDs = Set(snapshot.accounts.filter { $0.kind == .investment || $0.kind == .loan }.map(\.id))
        func valid(_ account: String, _ amount: Decimal, _ date: Date, balance: Bool = false) -> Bool {
            guard let digits = precision[account], date.timeIntervalSinceReferenceDate.isFinite else { return false }
            // A valuation can be quoted more precisely than a cash settlement.
            // Preserve it and let reconciliation flag the extra precision.
            if balance && valuationIDs.contains(account) {
                return !amount.isNaN && abs(amount) < 1_000_000_000_000_000_000
            }
            return CurrencyPrecision.isExact(amount, digits: digits)
        }
        return Set(snapshot.transactions.map(TransactionKey.init)).count == snapshot.transactions.count &&
            snapshot.accounts.allSatisfy { valid($0.id, $0.balance, $0.asOf, balance: true) } &&
            snapshot.transactions.allSatisfy { !$0.id.isEmpty && valid($0.accountID, $0.amount, $0.date) } &&
            snapshot.balances.allSatisfy { valid($0.accountID, $0.amount, $0.date, balance: true) } &&
            (intervals + (snapshot.statementIntervals ?? [])).allSatisfy {
                ids.contains($0.accountID) && $0.firstDay.timeIntervalSinceReferenceDate.isFinite &&
                    $0.lastDay.timeIntervalSinceReferenceDate.isFinite && $0.firstDay <= $0.lastDay
            } &&
            suffixes.keys.allSatisfy(ids.contains)
    }

    fileprivate mutating func assign(_ source: FinancialAccount, to target: FinancialAccount) {
        var account = target
        account.balance = source.balance
        account.asOf = source.asOf
        snapshot.accounts = snapshot.accounts.map { $0.id == source.id ? account : $0 }
        snapshot.balances = snapshot.balances.map {
            $0.accountID == source.id ? AccountBalance(accountID: target.id, date: $0.date, amount: $0.amount) : $0
        }
        snapshot.transactions = snapshot.transactions.map {
            guard $0.accountID == source.id else { return $0 }
            return LedgerTransaction(id: $0.id, accountID: target.id, date: $0.date, merchant: $0.merchant,
                                     amount: $0.amount, category: $0.category, isPending: $0.isPending)
        }
        intervals = intervals.map {
            $0.accountID == source.id ? StatementInterval(accountID: target.id, firstDay: $0.firstDay, lastDay: $0.lastDay) : $0
        }
        suffixes[target.id] = suffixes.removeValue(forKey: source.id)
    }
}
