import Foundation

/// Compare each account over its own reporting dates. A statement balance includes
/// that day's postings, so only later days can explain a change from that balance.
public struct BalanceComparison: Sendable {
    public struct Account: Sendable, Identifiable {
        public let id: String
        public let name: String
        public let first: AccountBalance?
        public let last: AccountBalance?
        public let activity: Decimal
        public let imbalances: [LedgerHealth.Imbalance]
        public let outsideCount: Int
        public let outsideAmount: Decimal
        /// Its balance is a value the person entered, so no posting could explain a change.
        public let isEntered: Bool
        public var difference: Decimal? {
            guard !isEntered, let first, let last else { return nil }
            return last.amount - first.amount - activity
        }
    }

    public let accounts: [Account]
    public let hiddenCount: Int
    /// Postings after the previous close but before the selected month. They
    /// explain the statement change without altering the calendar cash flow.
    public let earlier: [LedgerTransaction]
    public var earlierAmount: Decimal { earlier.reduce(0) { $0 + $1.amount } }
    public let outside: [LedgerTransaction]
    public var closing: Decimal? {
        guard !accounts.isEmpty, accounts.allSatisfy({ $0.last != nil }) else { return nil }
        return accounts.compactMap(\.last).reduce(0) { $0 + $1.amount }
    }
    public var outsideAmount: Decimal { accounts.reduce(0) { $0 + $1.outsideAmount } }
    public var uncheckedCount: Int { accounts.filter { !$0.isEntered && $0.difference == nil }.count }
    public var mismatchCount: Int { accounts.filter { !$0.imbalances.isEmpty || ($0.difference ?? 0) != 0 }.count }
    /// Avoid reporting a match if discrepancies in two accounts offset each other.
    public var difference: Decimal? {
        guard accounts.contains(where: { !$0.isEntered }), uncheckedCount == 0 else { return nil }
        return accounts.compactMap(\.difference).reduce(0, +)
    }
}

extension LedgerAnalytics {
    /// Use the last report before the month, or the first reported close in scope.
    /// Never back-solve an opening balance from transactions. A single report can
    /// establish net worth but cannot independently verify any activity.
    public func balanceComparison(from start: Date? = nil, through end: Date,
                                  hidden: [LedgerTransaction] = []) -> BalanceComparison {
        let lower = start ?? .distantPast
        let ids = Set(accounts.map(\.id))
        let rows = Dictionary(grouping: posted.filter { $0.date <= end }, by: \.accountID)
        let history = Dictionary(grouping: snapshot.balances.filter { $0.date <= end }, by: \.accountID)
        var unverified: [LedgerTransaction] = [], earlier: [LedgerTransaction] = []
        var previousClose: [String: Date] = [:]
        let checks = accounts.map { account -> BalanceComparison.Account in
            var reports = history[account.id] ?? []
            if account.asOf <= end {
                reports.append(AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance))
            }
            // Last report wins on the same day, including the current balance on a timestamp tie.
            var daily: [Date: AccountBalance] = [:]
            for report in reports {
                let day = calendar.startOfDay(for: report.date)
                if let existing = daily[day], existing.date > report.date { continue }
                daily[day] = report
            }
            let last = daily.keys.max()
            let first = daily.keys.filter { $0 < lower }.max() ?? daily.keys.min()
            // When statements close mid-month, the interval starts before the
            // chart. Only an observed later close makes that interval testable.
            if let first, let last, first < lower, first < last {
                previousClose[account.id] = first
            }
            var activity: Decimal = 0, outside: Decimal = 0, count = 0
            for row in rows[account.id] ?? [] {
                if row.date < lower {
                    if let prior = previousClose[account.id], row.date > prior, calendar.startOfDay(for: row.date) > prior {
                        earlier.append(row)
                        activity += row.amount
                    }
                    continue
                }
                let day = calendar.startOfDay(for: row.date)
                if let first, let last, first < day, day <= last {
                    activity += row.amount
                } else {
                    unverified.append(row)
                    outside += row.amount
                    count += 1
                }
            }
            // Compare adjacent closes too. Equal and opposite errors within
            // one account must not clear an earlier statement discrepancy.
            let days = daily.keys.filter { $0 >= (first ?? lower) }.sorted()
            var gaps = [LedgerHealth.Imbalance]()
            if days.count > 1, !account.isEnteredByHand {
                let entries = (rows[account.id] ?? []).sorted { $0.date < $1.date }
                var cursor = 0
                for (start, finish) in zip(days, days.dropFirst()) {
                    var movement: Decimal = 0
                    while cursor < entries.count {
                        let day = calendar.startOfDay(for: entries[cursor].date)
                        guard day <= finish else { break }
                        if day > start { movement += entries[cursor].amount }
                        cursor += 1
                    }
                    let delta = daily[finish]!.amount - daily[start]!.amount - movement
                    if delta != 0 { gaps.append(.init(from: start, to: finish, difference: delta)) }
                }
            }
            return .init(id: account.id, name: account.name,
                         first: first == last ? nil : first.flatMap { daily[$0] },
                         last: last.flatMap { daily[$0] }, activity: activity, imbalances: gaps,
                         outsideCount: count, outsideAmount: outside, isEntered: account.isEnteredByHand)
        }
        let hiddenCount = hidden.lazy.filter { row in
            guard !row.isPending, ids.contains(row.accountID), row.date <= end else { return false }
            if row.date >= lower { return true }
            guard let prior = previousClose[row.accountID] else { return false }
            return calendar.startOfDay(for: row.date) > prior
        }.count
        return BalanceComparison(accounts: checks, hiddenCount: hiddenCount, earlier: earlier.sorted(by: ledgerRowOrder),
                                 outside: unverified.sorted(by: ledgerRowOrder))
    }
}
