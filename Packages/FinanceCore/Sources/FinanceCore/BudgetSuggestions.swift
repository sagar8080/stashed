import Foundation

/// A monthly limit Stashed suggests from the person's own months. It is a suggestion: nothing
/// is saved until the person accepts it.
public struct BudgetSuggestion: Identifiable, Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// A category with regular spending and no budget.
        case noBudget
        /// Spending passed the current limit in this many of the months looked at.
        case oftenOver(months: Int, of: Int)
        /// The highest month was well under the current limit.
        case alwaysUnder(highest: Decimal)
    }

    public var id: String { SpendingCategory.key(category) }
    public let category: String
    public let current: Decimal?
    public let suggested: Decimal
    /// The median month.
    public let typical: Decimal
    /// Net spending in each month looked at, oldest first.
    public let months: [Decimal]
    public let reason: Reason
}

extension LedgerAnalytics {
    /// The last calendar months before this one, omitting months before the ledger has coverage.
    /// Allow the first three days for a first posted purchase or deposit.
    public func wholeMonths(before date: Date, count: Int) -> [MonthSummary] {
        coveredMonths(before: date, count: count).map(\.summary)
    }

    /// A transfer or an empty month gives no evidence of spending coverage.
    private func coveredMonths(before date: Date, count: Int) -> [CashTotals] {
        guard count > 0, let current = calendar.dateInterval(of: .month, for: date)?.start,
              let earliest = transactions.lazy.map(\.date).min(),
              let firstMonth = calendar.dateInterval(of: .month, for: earliest) else { return [] }
        let firstWhole = calendar.component(.day, from: earliest) <= 3 ? firstMonth.start : firstMonth.end
        return (1...count).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .month, value: -offset, to: current), date >= firstWhole else { return nil }
            guard let end = calendar.date(byAdding: .month, value: 1, to: date) else { return nil }
            let rows = transactions.filter { $0.date >= date && $0.date < end }
            return rows.isEmpty ? nil : CashTotals(rows)
        }
    }

    /// Suggests limits from the last `months` whole months before `date`. Needs three whole months
    /// of history. A new limit is the median month rounded up; an existing one is questioned only
    /// when most months went over it, or every month stayed under 60% of it.
    public func suggestedBudgets(asOf date: Date, months count: Int = 6, budgets: [BudgetPlan] = []) -> [BudgetSuggestion] {
        let summaries = coveredMonths(before: date, count: count)
        guard summaries.count >= 3 else { return [] }

        var names: [String: String] = [:]
        for total in summaries.flatMap(\.categoryTotals) {
            let key = SpendingCategory.key(total.category)
            names[key] = min(names[key] ?? total.category, total.category)
        }
        let limits = Dictionary(budgets.map { (SpendingCategory.key($0.category), $0) }, uniquingKeysWith: { first, _ in first })
        for (key, budget) in limits where names[key] == nil { names[key] = budget.category }

        return names.compactMap { key, name -> BudgetSuggestion? in
            // Evaluate a group as the combined signed activity of its children. A covered
            // category does not need a second limit unless the person already set one.
            if limits[key] == nil && budgets.contains(where: { CategoryCatalog.covers($0.category, category: name, placements: placements) }) {
                return nil
            }
            let amounts = summaries.map { summary in
                summary.categoryTotals.reduce(Decimal.zero) { total, item in
                    let included = limits[key] == nil ? SpendingCategory.key(item.category) == key
                        : CategoryCatalog.covers(name, category: item.category, placements: placements)
                    return included ? total + item.amount : total
                }
            }
            let sorted = amounts.sorted()
            let middle = sorted.count / 2
            let typical = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
            func suggestion(_ amount: Decimal, _ reason: BudgetSuggestion.Reason) -> BudgetSuggestion {
                BudgetSuggestion(category: limits[key]?.category ?? name, current: limits[key]?.limit, suggested: Self.roundedUp(amount),
                                 typical: typical, months: amounts, reason: reason)
            }
            guard let budget = limits[key] else {
                // Regular spending: in at least half the months, and a median worth a budget.
                guard amounts.filter({ $0 > 0 }).count * 2 >= amounts.count, typical >= 20 else { return nil }
                return suggestion(typical, .noBudget)
            }
            guard budget.limit > 0 else { return nil }
            let over = amounts.filter { $0 > budget.limit }.count
            if over * 2 > amounts.count, Self.roundedUp(typical) > budget.limit {
                return suggestion(typical, .oftenOver(months: over, of: amounts.count))
            }
            if let highest = sorted.last, highest > 0, highest * 5 < budget.limit * 3, Self.roundedUp(highest) < budget.limit {
                return suggestion(highest, .alwaysUnder(highest: highest))
            }
            return nil
        }.sorted { ($1.typical, $0.category) < ($0.typical, $1.category) }
    }

    /// Up to a round figure people budget in: 5s under 100, 10s under 500, 25s under 2,000, then 50s.
    static func roundedUp(_ amount: Decimal) -> Decimal {
        let step: Decimal = amount < 100 ? 5 : amount < 500 ? 10 : amount < 2000 ? 25 : 50
        var quotient = amount / step
        var whole: Decimal = 0
        NSDecimalRound(&whole, &quotient, 0, .up)
        return whole * step
    }
}
