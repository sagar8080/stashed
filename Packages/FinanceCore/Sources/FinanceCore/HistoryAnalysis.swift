import Foundation

/// Evidence behind History's graphs, calculated once from the same visible ledger and
/// account scope as the monthly figures. No account names or merchant text are indexed.
public struct HistoryAnalysis: Sendable {
    public struct Purchases: Identifiable, Sendable {
        public let id: String
        public let category: String
        public let count: Int
        public let charged: Decimal
        public let credited: Decimal
        public var average: Decimal { charged / Decimal(count) }
        public var net: Decimal { charged - credited }
    }

    public struct Average: Sendable {
        /// Nil when a month in the window has no income records.
        public let netCashFlow: Decimal?
        private let spending: Decimal
        private let categories: [String: Decimal]

        public func spending(in category: String?) -> Decimal {
            guard let category else { return spending }
            return categories[SpendingCategory.key(category)] ?? 0
        }

        fileprivate init?(_ months: [HistoryMonth]) {
            guard months.count == 3, let first = months.first,
                  months.allSatisfy({ $0.hasCashActivity && $0.hasSamePostingScope(as: first) }) else { return nil }
            let flows = months.compactMap(\.netCashFlow)
            netCashFlow = flows.count == 3 ? flows.reduce(0, +) / 3 : nil
            spending = months.compactMap(\.spending).reduce(0, +) / 3
            var sums = [String: Decimal]()
            for month in months {
                for item in month.categories {
                    sums[SpendingCategory.key(item.category), default: 0] += item.amount
                }
            }
            categories = sums.mapValues { $0 / 3 }
        }
    }

    /// Keyed by local month start, including eligible history before the plotted range.
    public let averages: [Date: Average]
    public let purchases: [Date: [Purchases]]
    public let comparableMonths: Set<Date>

    public init(analytics: LedgerAnalytics, history: LedgerHistory, through cutoff: Date) {
        let cal = analytics.calendar
        struct Charges {
            var ids = Set<TransactionKey>()
            var charged = Decimal.zero
            var credited = Decimal.zero
        }
        var charges = [Date: [String: Charges]]()
        var accounts = [Date: Set<String>]()
        var first = [String: Date](), last = [String: Date]()
        for row in analytics.posted where row.date <= cutoff {
            guard let date = cal.dateInterval(of: .month, for: row.date)?.start else { continue }
            accounts[date, default: []].insert(row.accountID)
            first[row.accountID] = min(first[row.accountID] ?? row.date, row.date)
            last[row.accountID] = max(last[row.accountID] ?? row.date, row.date)
            guard row.contributesToEarningsOrSpending, !CashTotals.isIncome(row) else { continue }
            let key = SpendingCategory.key(CashTotals.expenseName(row))
            if row.amount < 0 {
                // A purchase split into two lines in one category is still one purchase.
                charges[date, default: [:]][key, default: Charges()].ids.insert(row.ledgerKey)
                charges[date, default: [:]][key, default: Charges()].charged -= row.amount
            } else {
                charges[date, default: [:]][key, default: Charges()].credited += row.amount
            }
        }

        let intervals = Dictionary(grouping: analytics.snapshot.statementIntervals ?? [], by: \.accountID)
            .mapValues { $0.sorted { $0.firstDay < $1.firstDay } }
        func covered(_ account: String, _ month: DateInterval) -> Bool {
            // Where verified statements overlap a month, respect their exact boundaries
            // and gaps. Imports without intervals need records spanning both edges.
            var next = month.start
            var hasStatement = false
            for span in intervals[account] ?? [] where span.firstDay < month.end && span.lastDay >= month.start {
                hasStatement = true
                guard cal.startOfDay(for: span.firstDay) <= next,
                      let after = cal.dateInterval(of: .day, for: span.lastDay)?.end else { return false }
                next = max(next, after)
                if next >= month.end { return true }
            }
            guard !hasStatement, let start = first[account], let end = last[account] else { return false }
            return cal.startOfDay(for: start) <= month.start &&
                end >= cal.startOfDay(for: month.end.addingTimeInterval(-0.001))
        }

        var bubbles = [Date: [Purchases]](), rolling = [Date: Average]()
        var comparable = Set<Date>()
        for date in history.observedMonths {
            let window = history.months(ending: date, count: 3)
            guard let current = window.last else { continue }
            if let groups = charges[date] {
                bubbles[date] = current.categories.compactMap { item -> Purchases? in
                    let key = SpendingCategory.key(item.category)
                    guard let group = groups[key], !group.ids.isEmpty else { return nil }
                    return Purchases(id: key, category: item.category, count: group.ids.count,
                                     charged: group.charged, credited: group.credited)
                }.sorted { $0.charged == $1.charged ? $0.id < $1.id : $0.charged > $1.charged }
            }
            guard current.hasCashActivity, let ids = accounts[date], !ids.isEmpty,
                  let interval = cal.dateInterval(of: .month, for: date),
                  interval.end.addingTimeInterval(-0.001) <= cutoff,
                  ids.allSatisfy({ covered($0, interval) }) else { continue }
            comparable.insert(date)
            if window.allSatisfy({ comparable.contains($0.date) }) { rolling[date] = Average(window) }
        }
        comparableMonths = comparable
        purchases = bubbles
        averages = rolling
    }
}
