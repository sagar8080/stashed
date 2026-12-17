import Foundation

/// Why spending differs between two periods, worked out from posted rows: which categories
/// moved, which merchants moved them, and whether it was more purchases or higher prices.
public struct SpendingChange: Sendable, Equatable {
    public struct Driver: Identifiable, Sendable, Equatable {
        public enum Kind: String, Sendable {
            /// No spending at this merchant in the earlier period.
            case new
            /// No spending at this merchant in the later period.
            case gone
            case more, less
        }

        public var id: String { merchantKey }
        public let merchantKey: String
        public let merchant: String
        public let before: Decimal
        public let after: Decimal
        public var change: Decimal { after - before }
        public let kind: Kind
    }

    public struct Category: Identifiable, Sendable, Equatable {
        public var id: String { SpendingCategory.key(category) }
        public let category: String
        /// Net of refunds, as Overview counts it.
        public let before: Decimal
        public let after: Decimal
        public var change: Decimal { after - before }
        public let purchasesBefore: Int
        public let purchasesAfter: Int
        /// The part of the change from buying more or less often, at the earlier average price.
        /// With no purchases in one of the periods, it is the whole change.
        public let fromCount: Decimal
        /// The rest: a different average price per purchase.
        public var fromPrice: Decimal { change - fromCount }
        /// Merchants whose spending changed, largest change first.
        public let drivers: [Driver]
        /// The later period's rows in this category, newest first.
        public let rows: [LedgerTransaction]
    }

    public let before: DateInterval
    public let after: DateInterval
    public let incomeBefore: Decimal
    public let incomeAfter: Decimal
    public let spentBefore: Decimal
    public let spentAfter: Decimal
    /// The category changes add up to this exactly.
    public var change: Decimal { spentAfter - spentBefore }
    /// Categories whose spending changed, largest change first.
    public let categories: [Category]
}

extension LedgerAnalytics {
    /// Compares spending in two periods. Each interval includes its start and excludes its end.
    public func spendingChange(from before: DateInterval, to after: DateInterval) -> SpendingChange {
        func rows(in interval: DateInterval) -> [LedgerTransaction] {
            transactions.filter { $0.date >= interval.start && $0.date < interval.end }
        }
        let earlier = rows(in: before), later = rows(in: after)
        let earlierTotals = CashTotals(earlier), laterTotals = CashTotals(later)
        func expenses(_ rows: [LedgerTransaction]) -> [String: [LedgerTransaction]] {
            Dictionary(grouping: rows.filter { !CashTotals.isIncome($0) }) { SpendingCategory.key(CashTotals.expenseName($0)) }
        }
        let earlierRows = expenses(earlier), laterRows = expenses(later)
        func net(_ rows: [LedgerTransaction]) -> Decimal { rows.reduce(0) { $0 - $1.amount } }

        let categories: [SpendingChange.Category] = Set(earlierRows.keys).union(laterRows.keys).compactMap { key in
            let old = earlierRows[key] ?? [], new = laterRows[key] ?? []
            let before = net(old), after = net(new)
            guard before != after else { return nil }
            let name = (old + new).map(CashTotals.expenseName).min() ?? key
            let oldCount = old.filter { $0.amount < 0 }.count, newCount = new.filter { $0.amount < 0 }.count
            let fromCount = oldCount == 0 || newCount == 0 ? after - before : Decimal(newCount - oldCount) * before / Decimal(oldCount)

            let oldMerchants = Dictionary(grouping: old) { MerchantName.key($0.merchant) }
            let newMerchants = Dictionary(grouping: new) { MerchantName.key($0.merchant) }
            let drivers: [SpendingChange.Driver] = Set(oldMerchants.keys).union(newMerchants.keys).compactMap { merchant in
                let was = net(oldMerchants[merchant] ?? []), now = net(newMerchants[merchant] ?? [])
                guard was != now, let sample = (newMerchants[merchant] ?? oldMerchants[merchant])?.first else { return nil }
                let kind: SpendingChange.Driver.Kind = oldMerchants[merchant] == nil ? .new : newMerchants[merchant] == nil ? .gone : now > was ? .more : .less
                return SpendingChange.Driver(merchantKey: merchant, merchant: MerchantName.display(sample.merchant), before: was, after: now, kind: kind)
            }.sorted { (abs($1.change), $0.merchantKey) < (abs($0.change), $1.merchantKey) }
            return SpendingChange.Category(category: name, before: before, after: after, purchasesBefore: oldCount, purchasesAfter: newCount,
                                           fromCount: fromCount, drivers: drivers, rows: new.sorted(by: ledgerRowOrder))
        }.sorted { (abs($1.change), $0.category) < (abs($0.change), $1.category) }

        return SpendingChange(before: before, after: after, incomeBefore: earlierTotals.income, incomeAfter: laterTotals.income,
                              spentBefore: earlierTotals.summary.expenses, spentAfter: laterTotals.summary.expenses, categories: categories)
    }

    /// The month so far against the same number of days of the month before, so a month that is
    /// half over isn't compared with a whole one.
    public func monthChange(containing date: Date, through cutoff: Date) -> SpendingChange? {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let previousStart = calendar.date(byAdding: .month, value: -1, to: month.start),
              let dayAfter = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cutoff)) else { return nil }
        let end = min(month.end, max(dayAfter, month.start))
        let days = calendar.dateComponents([.day], from: month.start, to: end).day ?? 0
        guard days > 0, let previousEnd = calendar.date(byAdding: .day, value: days, to: previousStart) else { return nil }
        // A whole month is compared with the whole month before, whatever their lengths.
        let before = DateInterval(start: previousStart, end: end == month.end ? month.start : min(previousEnd, month.start))
        return spendingChange(from: before, to: DateInterval(start: month.start, end: end))
    }
}
