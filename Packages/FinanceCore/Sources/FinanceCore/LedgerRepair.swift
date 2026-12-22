import Foundation

/// Re-reads stored rows with the current merchant dictionary.
public enum CategoryRefresh {
    public struct Change: Sendable, Equatable {
        public let key: TransactionKey
        public let from: String
        public let to: String
    }

    /// Everything the first, smaller dictionary could assign. A stored category outside this set came from
    /// the bank's own file or another source, and is left alone.
    static let earlier: Set<String> = ["credit card payment", "transfer", "income", "housing", "groceries", "dining", "subscriptions",
                                       "transport", "utilities", "health", "shopping", "uncategorized"]

    /// The stored rows whose category the current dictionary would set differently. A row never leaves a transfer
    /// category, and never loses a category for none, except money in that was called income only for being unexplained.
    public static func changes(in rows: [LedgerTransaction]) -> [Change] {
        rows.compactMap { row in
            guard row.splitParentID == nil, earlier.contains(SpendingCategory.key(row.category)) else { return nil }
            let next = MerchantCategorizer.category(merchant: row.merchant, amount: row.amount)
            guard SpendingCategory.key(next) != SpendingCategory.key(row.category) else { return nil }
            if SpendingCategory.isTransfer(row.category) && !SpendingCategory.isTransfer(next) { return nil }
            if next == "Uncategorized", !(SpendingCategory.key(row.category) == "income" && row.amount > 0) { return nil }
            // The dictionary reads words, not direction: money out is never a paycheck or interest earned.
            if SpendingCategory.isDeclaredIncome(next), row.amount < 0 { return nil }
            return Change(key: TransactionKey(row), from: row.category, to: next)
        }
    }

    /// How many rows make each move, largest first.
    public static func summary(_ changes: [Change]) -> [(from: String, to: String, count: Int)] {
        struct Move: Hashable { let from: String; let to: String }
        return Dictionary(grouping: changes) { Move(from: $0.from, to: $0.to) }
            .map { (from: $0.key.from, to: $0.key.to, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : ($0.from, $0.to) < ($1.from, $1.to) }
    }
}

/// Two accounts in the ledger that look like one real account reached two ways, such as a statement import and a bank connection.
public struct AccountMatch: Sendable, Equatable, Identifiable {
    public let first: FinancialAccount
    public let second: FinancialAccount
    public let reason: String
    public var id: String { first.id + "|" + second.id }

    /// Pairs of the same kind and currency that share their last four digits, or a balance on the same day,
    /// or the same name. Nothing is merged on this evidence; the person decides.
    public static func suggestions(_ accounts: [FinancialAccount], suffixes: [String: String] = [:],
                                   balances: [AccountBalance] = [], calendar: Calendar = .current) -> [AccountMatch] {
        func digits(_ account: FinancialAccount) -> String? {
            if let stored = suffixes[account.id] { return stored }
            guard let range = account.name.range(of: #"(?<!\d)\d{4}(?!\d)"#, options: .regularExpression) else { return nil }
            return String(account.name[range])
        }
        var days: [String: Set<String>] = [:]
        for balance in balances + accounts.map({ AccountBalance(accountID: $0.id, date: $0.asOf, amount: $0.balance) }) where balance.amount != 0 {
            let day = calendar.startOfDay(for: balance.date).timeIntervalSinceReferenceDate
            days[balance.accountID, default: []].insert("\(day)|\(balance.amount)")
        }
        var result: [AccountMatch] = []
        let sorted = accounts.filter { !$0.isEnteredByHand }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        for (index, first) in sorted.enumerated() {
            for second in sorted[(index + 1)...] where first.kind == second.kind &&
                first.currency.caseInsensitiveCompare(second.currency) == .orderedSame {
                let a = digits(first), b = digits(second)
                if let a, let b, a != b { continue }
                let reason: String
                if let a, a == b { reason = "Both end in " + a + "." }
                else if !(days[first.id] ?? []).isDisjoint(with: days[second.id] ?? []) { reason = "Both showed the same balance on the same day." }
                else if MerchantText.normalized(first.name) == MerchantText.normalized(second.name) { reason = "Both have the same name." }
                else { continue }
                result.append(AccountMatch(first: first, second: second, reason: reason))
            }
        }
        return result
    }
}

extension AccountMatch {
    /// The account a statement most likely belongs to, when exactly one fits. `certain` means the last four digits agree.
    /// A shared bank and type is only a hint, because a person can hold two alike.
    public static func destination(kind: AccountKind?, institution: String?, suffix: String?, currency: String?,
                                   in accounts: [FinancialAccount], suffixes: [String: String] = [:]) -> (account: FinancialAccount, certain: Bool)? {
        let possible = accounts.filter { account in
            (kind == nil || account.kind == kind) && (currency.map { account.currency.caseInsensitiveCompare($0) == .orderedSame } ?? true)
        }
        if let suffix, suffix.count == 4 {
            let same = possible.filter { suffixes[$0.id] == suffix || $0.name.split(whereSeparator: { !$0.isNumber }).contains { $0 == suffix } }
            if same.count == 1 { return (same[0], true) }
            if same.count > 1 { return nil }
        }
        guard kind != nil, let institution = institution.map(MerchantText.normalized), !institution.isEmpty else { return nil }
        // Known digits that differ rule an account out.
        let alike = possible.filter { MerchantText.normalized($0.institution) == institution && (suffix == nil || suffixes[$0.id] == nil) }
        return alike.count == 1 ? (alike[0], false) : nil
    }
}

/// What merging one account into another did.
public struct MergeSummary: Sendable, Equatable {
    /// Transactions carried into the kept account.
    public var moved = 0
    /// Transactions both accounts had, now held once.
    public var shared = 0

    public init(moved: Int = 0, shared: Int = 0) {
        self.moved = moved
        self.shared = shared
    }
}
