import Foundation
import FinanceCore

/// One month in figures and plain sentences. Every figure is computed from the ledger and every
/// sentence is a fixed template: facts in neutral words, no judgement and no model.
public struct MonthlyRecap: Equatable, Sendable {
    public struct CategoryLine: Identifiable, Equatable, Sendable {
        public var id: String { SpendingCategory.key(category) }
        public let category: String
        public let amount: Decimal
        /// The month before. Zero when there was none.
        public let previous: Decimal
        public var change: Decimal { amount - previous }
    }

    public struct MerchantLine: Identifiable, Equatable, Sendable {
        public var id: String { merchantKey }
        public let merchantKey: String
        public let merchant: String
        public let amount: Decimal
        public let purchases: Int
        /// The category most of it was filed under.
        public let category: String
    }

    public let month: DateInterval
    public let currency: String
    public let income: Decimal
    public let spent: Decimal
    public var saved: Decimal { income - spent }
    /// The share of income left over, from 0 to 1. Nil without income or when more went out than came in.
    public var savingsRate: Decimal? { income > 0 && saved >= 0 ? saved / income : nil }
    /// Nil when the ledger has nothing for the month before.
    public let previousSpent: Decimal?
    /// The five largest categories.
    public let categories: [CategoryLine]
    /// The category that moved most against the month before, by at least 25.
    public let largestChange: CategoryLine?
    /// What every category outside the five came to, so the list adds up with `refundsBeyondSpending` taken off.
    public let otherCategories: Decimal
    /// Refunds in categories that got back more than was spent there. Total spending is already net of them.
    public let refundsBeyondSpending: Decimal
    /// The categories that moved most against the month before, largest move first. Empty without a month before.
    public let changes: [CategoryLine]
    /// The three merchants most was spent at.
    public let merchants: [MerchantLine]
    public let largestPurchase: LedgerTransaction?
    public let fees: Decimal
    /// Net worth at the start and end of the month, when every account has a balance for both.
    public let netWorth: (start: Decimal, end: Decimal)?
    /// The sentences, in reading order.
    public let lines: [String]

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.month == rhs.month && lhs.currency == rhs.currency && lhs.income == rhs.income && lhs.spent == rhs.spent &&
            lhs.previousSpent == rhs.previousSpent && lhs.categories == rhs.categories && lhs.changes == rhs.changes && lhs.merchants == rhs.merchants &&
            lhs.largestPurchase == rhs.largestPurchase && lhs.fees == rhs.fees && lhs.lines == rhs.lines
    }

    /// The recap of the month containing `date`. Nil when the month has no posted activity.
    public static func make(snapshot: LedgerSnapshot, month date: Date, currency: String = "USD", calendar: Calendar = .current) -> MonthlyRecap? {
        let analytics = LedgerAnalytics(snapshot: snapshot, currency: currency, calendar: calendar)
        guard let month = calendar.dateInterval(of: .month, for: date),
              let previousStart = calendar.date(byAdding: .month, value: -1, to: month.start) else { return nil }
        let change = analytics.spendingChange(from: DateInterval(start: previousStart, end: month.start), to: month)
        let flow = analytics.cashFlow(containing: date)
        guard !flow.transactions.isEmpty else { return nil }
        let summary = analytics.month(containing: date)
        let earlier = analytics.month(containing: previousStart)
        let hasEarlier = !analytics.cashFlow(containing: previousStart).transactions.isEmpty

        let lines = summary.spending.map { total in
            CategoryLine(category: total.category, amount: total.amount,
                         previous: earlier.spending.first { SpendingCategory.key($0.category) == SpendingCategory.key(total.category) }?.amount ?? 0)
        }
        let moved = hasEarlier ? change.categories.max { abs($0.change) < abs($1.change) }.flatMap { top in
            abs(top.change) >= 25 ? CategoryLine(category: top.category, amount: top.after, previous: top.before) : nil
        } : nil

        let changes = hasEarlier ? change.categories.filter { abs($0.change) >= 1 }
            .sorted { (abs($1.change), $0.id) < (abs($0.change), $1.id) }.prefix(6)
            .map { CategoryLine(category: $0.category, amount: $0.after, previous: $0.before) } : []

        let purchases = flow.transactions.filter { $0.amount < 0 && !CashTotals.isIncome($0) }
        let merchants = Dictionary(grouping: purchases) { MerchantName.key($0.merchant) }.map { key, rows in
            MerchantLine(merchantKey: key, merchant: MerchantName.display(rows[0].merchant), amount: rows.reduce(0) { $0 - $1.amount }, purchases: rows.count,
                         category: Dictionary(grouping: rows, by: \.category).mapValues { $0.reduce(Decimal.zero) { $0 - $1.amount } }
                             .max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? rows[0].category)
        }.sorted { ($1.amount, $0.merchantKey) < ($0.amount, $1.merchantKey) }
        let largest = purchases.min { ($0.amount, $0.id) < ($1.amount, $1.id) }
        let fees = purchases.filter { row in
            ProblemFinder.feeCategories.contains(SpendingCategory.key(row.category)) ||
                row.merchant.uppercased().range(of: ProblemFinder.feePattern, options: .regularExpression) != nil
        }.reduce(Decimal.zero) { $0 - $1.amount }

        let opening = month.start.addingTimeInterval(-1), closing = month.end.addingTimeInterval(-1)
        let accounts = snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }.count
        let netWorth: (start: Decimal, end: Decimal)? =
            accounts > 0 && analytics.reportedAccounts(asOf: opening).count == accounts && analytics.reportedAccounts(asOf: closing).count == accounts
            ? (analytics.netWorth(asOf: opening), analytics.netWorth(asOf: closing)) : nil

        let recap = MonthlyRecap(month: month, currency: analytics.currency, income: summary.income, spent: summary.expenses,
                                 previousSpent: hasEarlier ? earlier.expenses : nil, categories: Array(lines.prefix(5)), largestChange: moved,
                                 otherCategories: lines.dropFirst(5).reduce(0) { $0 + $1.amount }, refundsBeyondSpending: summary.excessRefunds, changes: changes,
                                 merchants: Array(merchants.prefix(3)), largestPurchase: largest, fees: fees, netWorth: netWorth, lines: [])
        return recap.withLines(calendar: calendar, previousStart: previousStart)
    }

    private func withLines(calendar: Calendar, previousStart: Date) -> MonthlyRecap {
        func money(_ amount: Decimal) -> String { amount.formatted(.currency(code: currency)) }
        let style = Date.FormatStyle(timeZone: calendar.timeZone)
        let name = month.start.formatted(style.month(.wide)), before = previousStart.formatted(style.month(.wide))
        var lines: [String] = []

        if income > 0, saved >= 0 {
            let share = savingsRate.map { " That is \(Int(NSDecimalNumber(decimal: $0 * 100).doubleValue.rounded()))% of what came in." } ?? ""
            lines.append("In \(name), \(money(income)) came in and \(money(spent)) went out, leaving \(money(saved)).\(share)")
        } else if income > 0 {
            lines.append("In \(name), \(money(income)) came in and \(money(spent)) went out, \(money(-saved)) more than came in.")
        } else {
            lines.append("In \(name), \(money(spent)) went out.")
        }
        if let previousSpent, previousSpent != spent {
            let difference = spent - previousSpent
            lines.append("Spending was \(money(abs(difference))) \(difference > 0 ? "more" : "less") than in \(before) (\(money(previousSpent))).")
        }
        let top = categories.prefix(3).map { "\($0.category) (\(money($0.amount)))" }
        if !top.isEmpty {
            let list = top.count == 1 ? top[0] : top.dropLast().joined(separator: ", ") + " and " + top[top.count - 1]
            lines.append("The largest \(top.count == 1 ? "category was" : "categories were") \(list).")
        }
        if let largestChange {
            let direction = largestChange.change > 0 ? "up" : "down"
            lines.append("\(largestChange.category) moved most: \(direction) \(money(abs(largestChange.change))) from \(before), to \(money(largestChange.amount)).")
        }
        if let largestPurchase {
            let day = largestPurchase.date.formatted(style.month(.abbreviated).day())
            lines.append("The largest purchase was \(money(-largestPurchase.amount)) at \(MerchantName.display(largestPurchase.merchant)) on \(day).")
        }
        if fees > 0 { lines.append("Fees and interest came to \(money(fees)).") }
        if let netWorth, netWorth.start != netWorth.end {
            lines.append("Net worth went from \(money(netWorth.start)) to \(money(netWorth.end)).")
        }
        return MonthlyRecap(month: month, currency: currency, income: income, spent: spent, previousSpent: previousSpent, categories: categories,
                            largestChange: largestChange, otherCategories: otherCategories, refundsBeyondSpending: refundsBeyondSpending,
                            changes: changes, merchants: merchants, largestPurchase: largestPurchase, fees: fees, netWorth: netWorth, lines: lines)
    }
}
