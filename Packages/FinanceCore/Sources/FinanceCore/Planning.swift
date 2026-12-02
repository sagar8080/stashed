import Foundation

public struct BudgetPlan: Sendable, Codable, Equatable, Identifiable {
    public var id: String { category }
    public let category: String
    public var limit: Decimal

    public init(category: String, limit: Decimal) {
        self.category = category
        self.limit = limit
    }

    public func spent(in month: MonthSummary) -> Decimal {
        month.spending.first { SpendingCategory.key($0.category) == SpendingCategory.key(category) }?.amount ?? 0
    }

    public func remaining(in month: MonthSummary) -> Decimal { limit - spent(in: month) }
}

public struct SavingsGoal: Sendable, Codable, Equatable {
    public var name: String
    public var target: Decimal
    public var saved: Decimal
    public var monthlyContribution: Decimal

    public init(name: String, target: Decimal, saved: Decimal, monthlyContribution: Decimal) {
        self.name = name
        self.target = target
        self.saved = saved
        self.monthlyContribution = monthlyContribution
    }

    /// Assumes one fixed contribution per month, with no investment return.
    public func projectedDate(from date: Date, calendar: Calendar = .current) -> Date? {
        guard target > 0 else { return nil }
        if saved >= target { return date }
        guard monthlyContribution > 0 else { return nil }
        var quotient = (target - saved) / monthlyContribution
        var months: Decimal = 0
        NSDecimalRound(&months, &quotient, 0, .up)
        guard months <= Decimal(Int32.max) else { return nil }
        return calendar.date(byAdding: .month, value: NSDecimalNumber(decimal: months).intValue, to: date)
    }
}

/// Net posted spending for a single calendar month and budget category.
/// Refunds in this category replenish the available balance. The projection
/// assumes the same average daily pace through the remaining calendar days.
public struct BudgetActivity: Sendable, Equatable {
    public let spent: Decimal
    public let purchases: Decimal
    public let refunds: Decimal
    public let rows: [LedgerTransaction]
    public let projectedSpend: Decimal?
}

extension LedgerAnalytics {
    public func budgetActivity(category: String, month: Date, through cutoff: Date) -> BudgetActivity {
        guard let interval = calendar.dateInterval(of: .month, for: month), interval.start <= cutoff else {
            return BudgetActivity(spent: 0, purchases: 0, refunds: 0, rows: [], projectedSpend: nil)
        }
        let categoryKey = SpendingCategory.key(category)
        let entries = transactions.filter {
            $0.date >= interval.start && $0.date < interval.end && $0.date <= cutoff &&
            !CashTotals.isIncome($0) && SpendingCategory.key(CashTotals.expenseName($0)) == categoryKey
        }.sorted(by: ledgerRowOrder)
        let refunds = entries.filter { $0.amount > 0 }.reduce(Decimal.zero) { $0 + $1.amount }
        let purchases = entries.filter { $0.amount < 0 }.reduce(Decimal.zero) { $0 - $1.amount }
        let net = purchases - refunds
        let totalDays = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let elapsed = calendar.component(.day, from: cutoff)
        let projection: Decimal? = cutoff < interval.end && elapsed < totalDays && !entries.isEmpty
            ? max(0, net) * Decimal(totalDays) / Decimal(elapsed) : nil
        return BudgetActivity(spent: net, purchases: purchases, refunds: refunds, rows: entries, projectedSpend: projection)
    }
}
