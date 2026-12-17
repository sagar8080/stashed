import Foundation

/// Scalar amounts are in the bridge's selected currency. A portfolio value is available
/// only after every included account has reported. A day with no reports can carry a
/// prior closing value; its change is unknown.
public struct BalanceDay: Identifiable, Sendable, Equatable {
    public var id: Date { date }
    public let date: Date
    public let opening: Decimal?
    public let closing: Decimal?
    public var change: Decimal? {
        guard observedAccountCount > 0, let opening, let closing else { return nil }
        return closing - opening
    }
    public let observedAccountCount: Int
    public let knownAccountCount: Int
    public let accountCount: Int
    /// Signed net income and net expenses for this day's posted non-transfer entries.
    public let income: Decimal
    public let spent: Decimal
    public let transactions: [LedgerTransaction]
    public let largestTransaction: LedgerTransaction?
}

public struct BalanceBridgeMonth: Identifiable, Sendable, Equatable {
    public var id: Date { date }
    public let date: Date
    public let days: [BalanceDay]
    public var opening: Decimal? { days.first?.opening }
    public var closing: Decimal? { days.last?.closing }
    /// Extrema of complete daily portfolio closes on days with new balance evidence.
    /// They describe recorded closes, not unobserved changes between them.
    public let low: Decimal?
    public let high: Decimal?
    public var change: Decimal? {
        guard low != nil, let opening, let closing else { return nil }
        return closing - opening
    }

    init(date: Date, days: [BalanceDay]) {
        self.date = date
        self.days = days
        let observed = days.compactMap { $0.observedAccountCount > 0 ? $0.closing : nil }
        low = observed.min()
        high = observed.max()
    }
}

extension LedgerAnalytics {
    /// For each calendar day, combine the latest same-currency account observations
    /// available by that day. Ledger entries explain activity, but never create a balance.
    public func balanceBridge(ending date: Date, months: Int = 6) -> [BalanceBridgeMonth] {
        guard months > 0,
              let lastMonth = calendar.dateInterval(of: .month, for: date)?.start,
              let first = calendar.date(byAdding: .month, value: 1 - months, to: lastMonth) else { return [] }
        let ids = Set(accounts.map(\.id))
        var initial: [String: AccountBalance] = [:]
        var observations: [Date: [String: AccountBalance]] = [:]
        func include(_ report: AccountBalance) {
            guard ids.contains(report.accountID), report.date <= date else { return }
            if report.date < first {
                if report.date >= (initial[report.accountID]?.date ?? .distantPast) {
                    initial[report.accountID] = report
                }
            } else {
                let day = calendar.startOfDay(for: report.date)
                if report.date >= (observations[day]?[report.accountID]?.date ?? .distantPast) {
                    observations[day, default: [:]][report.accountID] = report
                }
            }
        }
        for report in snapshot.balances { include(report) }
        // The account's current report wins a timestamp tie with a historical snapshot.
        for account in accounts {
            include(AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance))
        }
        let entries = Dictionary(grouping: posted.filter { $0.date >= first && $0.date <= date }) {
            calendar.startOfDay(for: $0.date)
        }
        var latest = initial.mapValues(\.amount)
        var total = latest.values.reduce(Decimal.zero, +)
        func portfolio() -> Decimal? { !ids.isEmpty && latest.count == ids.count ? total : nil }

        var result: [BalanceBridgeMonth] = []
        var monthStart = first
        while monthStart <= lastMonth {
            guard let end = calendar.dateInterval(of: .month, for: monthStart)?.end, end > monthStart else { break }
            var days: [BalanceDay] = []
            var day = monthStart
            while day < end && day <= date {
                let opening = portfolio()
                let reports = observations[day] ?? [:]
                for (id, report) in reports {
                    total += report.amount - (latest[id] ?? 0)
                    latest[id] = report.amount
                }
                let rows = (entries[day] ?? []).sorted(by: ledgerRowOrder)
                let activity = rows.filter { $0.contributesToEarningsOrSpending }
                let summary = CashTotals(activity).summary
                let largest = activity.max { abs($0.amount) < abs($1.amount) }
                days.append(BalanceDay(date: day, opening: opening, closing: portfolio(),
                                       observedAccountCount: reports.count, knownAccountCount: latest.count, accountCount: ids.count,
                                       income: summary.income, spent: summary.expenses, transactions: rows, largestTransaction: largest))
                // Where clocks change at midnight, a day later is 01:00, which no start-of-day key matches.
                guard let step = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                let next = calendar.startOfDay(for: step)
                guard next > day else { break }
                day = next
            }
            result.append(BalanceBridgeMonth(date: monthStart, days: days))
            monthStart = end
        }
        return result
    }
}
