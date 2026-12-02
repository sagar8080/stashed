import Foundation

/// A calendar month of evidence in one currency and account scope.
public struct HistoryMonth: Identifiable, Sendable, Equatable {
    public var id: Date { date }
    public let date: Date
    public let postedCount: Int
    fileprivate let postingAccounts: Set<String>
    public var postingAccountCount: Int { postingAccounts.count }

    /// Comparisons of recorded flows require the same accounts to have posted in both months.
    public func hasSamePostingScope(as other: HistoryMonth) -> Bool {
        !postingAccounts.isEmpty && postingAccounts == other.postingAccounts
    }
    public let transferCount: Int
    public let balanceAccountCount: Int
    public let accountCount: Int
    /// Signed income and expenses on posted non-transfer entries. Nil means there were no postings.
    public let income: Decimal?
    public let spending: Decimal?
    public var netCashFlow: Decimal? {
        guard let income, let spending else { return nil }
        return income - spending
    }
    /// Net spending per category, including negative totals when refunds exceed purchases.
    public let categories: [CategoryTotal]
    /// Sum of the latest reports *within this month*, only when every scoped account reported.
    public let netWorth: Decimal?

    public func spending(in category: String?) -> Decimal? {
        guard postedCount > 0, let category else { return spending }
        return categories.first { SpendingCategory.key($0.category) == SpendingCategory.key(category) }?.amount ?? 0
    }
}

/// Index only months with dated records. Display windows fill the calendar with explicitly unknown months.
public struct LedgerHistory: Sendable {
    public let observedMonths: [Date]
    public let currency: String
    public let accountCount: Int
    private let calendar: Calendar
    private let records: [Date: HistoryMonth]

    fileprivate init(_ analytics: LedgerAnalytics, through cutoff: Date) {
        currency = analytics.currency
        accountCount = analytics.accounts.count
        let cal = analytics.calendar
        calendar = cal
        func month(_ date: Date) -> Date { cal.dateInterval(of: .month, for: date)!.start }
        let postings = Dictionary(grouping: analytics.posted.filter { $0.date <= cutoff }) { month($0.date) }
        var reports: [Date: [String: AccountBalance]] = [:]
        let ids = Set(analytics.accounts.map(\.id))
        func record(_ observation: AccountBalance) {
            guard ids.contains(observation.accountID), observation.date <= cutoff else { return }
            let start = month(observation.date)
            if let previous = reports[start]?[observation.accountID], previous.date > observation.date { return }
            reports[start, default: [:]][observation.accountID] = observation
        }
        for balance in analytics.snapshot.balances { record(balance) }
        for account in analytics.accounts {
            record(.init(accountID: account.id, date: account.asOf, amount: account.balance))
        }
        observedMonths = Set(postings.keys).union(reports.keys).sorted()
        var result: [Date: HistoryMonth] = [:]
        for date in observedMonths {
            let entries = postings[date] ?? []
            let activity = entries.filter { !SpendingCategory.isTransfer($0.category) }
            let totals = CashTotals(activity)
            let balances = reports[date] ?? [:]
            let complete = !ids.isEmpty && balances.count == ids.count
            result[date] = HistoryMonth(date: date, postedCount: entries.count,
                postingAccounts: Set(entries.map(\.accountID)), transferCount: entries.count - activity.count,
                balanceAccountCount: balances.count, accountCount: ids.count,
                income: entries.isEmpty ? nil : totals.income,
                spending: entries.isEmpty ? nil : totals.categoryTotals.reduce(0) { $0 + $1.amount },
                categories: totals.categoryTotals,
                netWorth: complete ? balances.values.reduce(0) { $0 + $1.amount } : nil)
        }
        records = result
    }

    /// Retrieves the same local calendar month in the prior year only if it has dated records.
    public func priorYear(for date: Date) -> HistoryMonth? {
        guard let source = calendar.dateInterval(of: .month, for: date)?.start,
              let prior = calendar.date(byAdding: .year, value: -1, to: source),
              let start = calendar.dateInterval(of: .month, for: prior)?.start,
              calendar.dateComponents([.month, .isLeapMonth], from: source) ==
                calendar.dateComponents([.month, .isLeapMonth], from: start) else { return nil }
        return records[start]
    }

    /// Whole calendar months from this archive, bounded by the cutoff used when indexing.
    public func months(ending date: Date, count: Int) -> [HistoryMonth] {
        guard (1...60).contains(count), let end = calendar.dateInterval(of: .month, for: date)?.start else { return [] }
        return (0..<count).reversed().compactMap { offset in
            guard let sample = calendar.date(byAdding: .month, value: -offset, to: end),
                  let date = calendar.dateInterval(of: .month, for: sample)?.start else { return nil }
            return records[date] ?? HistoryMonth(date: date, postedCount: 0, postingAccounts: [], transferCount: 0,
                balanceAccountCount: 0, accountCount: accountCount, income: nil, spending: nil, categories: [], netWorth: nil)
        }
    }
}

extension LedgerAnalytics {
    public func history(through date: Date) -> LedgerHistory { LedgerHistory(self, through: date) }

    public func history(ending date: Date, months: Int = 60) -> [HistoryMonth] {
        history(through: date).months(ending: date, count: months)
    }
}
