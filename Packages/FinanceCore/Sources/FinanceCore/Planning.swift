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
        months.flatMap { calendar.date(byAdding: .month, value: $0, to: date) }
    }

    /// Contributions still needed, zero once the target is met. Nil without a target or a contribution.
    public var months: Int? {
        guard target > 0 else { return nil }
        if saved >= target { return 0 }
        guard monthlyContribution > 0 else { return nil }
        var quotient = (target - saved) / monthlyContribution
        var months: Decimal = 0
        NSDecimalRound(&months, &quotient, 0, .up)
        guard months <= Decimal(Int32.max) else { return nil }
        return NSDecimalNumber(decimal: months).intValue
    }

    /// The smallest contribution that reaches the target within `months`: a whole amount when that
    /// still takes exactly `months`, otherwise to the currency's smallest unit. Always rounded up, never short.
    public func contribution(finishingIn months: Int, digits: Int = 2) -> Decimal? {
        guard target > saved, months > 0 else { return nil }
        func rounded(_ digits: Int) -> Decimal {
            var exact = (target - saved) / Decimal(months), result: Decimal = 0
            NSDecimalRound(&result, &exact, digits, .up)
            // A repeating fraction is cut off at 38 digits, so check that the rounded amount covers it.
            while result * Decimal(months) < target - saved { result += Decimal(sign: .plus, exponent: -digits, significand: 1) }
            return result
        }
        let whole = rounded(0)
        let plan = SavingsGoal(name: name, target: target, saved: saved, monthlyContribution: whole)
        return plan.months == months ? whole : rounded(digits)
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
    /// How much of the month has passed through the cutoff, counting the cutoff day: 0.5 on
    /// day 15 of 30, and 1 once the month has ended.
    public var elapsedFraction: Double = 1
    /// Calendar days after the cutoff day still to come in the month. 0 on the last day and after.
    public var daysLeft: Int = 0

    /// True once the month has ended; false while it runs, including its last day.
    public internal(set) var finished = true

    /// Where this month's spending stands against `limit`, judged by pace while the month runs.
    public func status(limit: Decimal) -> BudgetStatus {
        if spent > limit { return .over(by: spent - limit) }
        if finished { return .finishedUnder(by: limit - spent) }
        // The month is estimated to end over the limit: what is spent, plus what earlier months spent in the
        // days still to come. A bill that lands early in the month no longer reads as overspending.
        if let projected = projectedSpend, projected > limit + limit / 20 {
            return .aheadOfPace(projectedOver: projected - limit)
        }
        return .onTrack(left: limit - spent)
    }
}

/// A budget's state in the words and colours most budgeting apps use: on track, ahead of pace, over.
public enum BudgetStatus: Sendable, Equatable {
    /// At or behind the pace that ends the month exactly on the limit.
    case onTrack(left: Decimal)
    /// Ahead of that pace; at the average daily rate the month ends this much over.
    case aheadOfPace(projectedOver: Decimal)
    /// Already past the limit.
    case over(by: Decimal)
    /// The month has ended within the limit.
    case finishedUnder(by: Decimal)
}

extension LedgerAnalytics {
    /// Spending in a month that no budget covers, by category, largest first. Transfers are not spending.
    public func uncoveredSpending(budgets: [String], month: Date, through cutoff: Date) -> [(category: String, amount: Decimal)] {
        guard let interval = calendar.dateInterval(of: .month, for: month), interval.start <= cutoff else { return [] }
        var totals: [String: Decimal] = [:]
        for row in transactions where row.date >= interval.start && row.date < interval.end && row.date <= cutoff && !CashTotals.isIncome(row) {
            let name = CashTotals.expenseName(row)
            guard row.contributesToEarningsOrSpending,
                  !budgets.contains(where: { CategoryCatalog.covers($0, category: name, placements: placements) }) else { continue }
            totals[name, default: 0] -= row.amount
        }
        return totals.filter { $0.value > 0 }.map { (category: $0.key, amount: $0.value) }
            .sorted { $0.amount != $1.amount ? $0.amount > $1.amount : $0.category < $1.category }
    }

    public func budgetActivity(category: String, month: Date, through cutoff: Date) -> BudgetActivity {
        // A budget named for a group, such as Food, covers every category in that group.
        activity(month: month, through: cutoff) { interval, end in
            transactions.filter {
                $0.date >= interval.start && $0.date < interval.end && $0.date <= end &&
                !CashTotals.isIncome($0) && CategoryCatalog.covers(category, category: CashTotals.expenseName($0), placements: placements)
            }
        }
    }

    /// A month of the spending `rows` picks out, with its month-end estimate. `rows` is asked for each month it needs.
    func activity(month: Date, through cutoff: Date, rows: (DateInterval, Date) -> [LedgerTransaction]) -> BudgetActivity {
        guard let interval = calendar.dateInterval(of: .month, for: month), interval.start <= cutoff else {
            return BudgetActivity(spent: 0, purchases: 0, refunds: 0, rows: [], projectedSpend: nil)
        }
        let entries = rows(interval, cutoff).sorted(by: ledgerRowOrder)
        let refunds = entries.filter { $0.amount > 0 }.reduce(Decimal.zero) { $0 + $1.amount }
        let purchases = entries.filter { $0.amount < 0 }.reduce(Decimal.zero) { $0 - $1.amount }
        let net = purchases - refunds
        let totalDays = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let elapsed = calendar.component(.day, from: cutoff)
        let running = cutoff < interval.end && elapsed < totalDays && !entries.isEmpty
        // What is still to come is what the earlier months spent after this day of the month, never a straight
        // line from the days so far: rent on the 1st would otherwise project thirty rents. With no earlier
        // month on record there is nothing to estimate from, so there is no estimate.
        var later: [Decimal] = []
        if running {
            for back in 1...3 {
                guard let start = calendar.date(byAdding: .month, value: -back, to: interval.start),
                      let prior = calendar.dateInterval(of: .month, for: start),
                      transactions.contains(where: { $0.date >= prior.start && $0.date < prior.end }) else { continue }
                let rest = rows(prior, prior.end.previousLedgerInstant).filter { calendar.component(.day, from: $0.date) > elapsed }
                    .reduce(Decimal.zero) { $0 - $1.amount }
                later.append(max(0, rest))
            }
        }
        let projection: Decimal? = running && !later.isEmpty ? max(0, net) + later.reduce(0, +) / Decimal(later.count) : nil
        // The month has ended once the cutoff reaches its last second; on its last day it is still running.
        let finished = cutoff >= interval.end.addingTimeInterval(-1)
        var activity = BudgetActivity(spent: net, purchases: purchases, refunds: refunds, rows: entries, projectedSpend: projection)
        activity.finished = finished
        activity.elapsedFraction = finished || totalDays == 0 ? 1 : min(1, Double(elapsed) / Double(totalDays))
        activity.daysLeft = finished ? 0 : max(0, totalDays - elapsed)
        return activity
    }
}

/// Shared by money fields, daily allowances and forecasts. Rates retain their own precision.
public enum CurrencyPrecision {
    // Resolve currency units once rather than instantiating a formatter for every
    // posting. The ISO list excludes test tokens, unknown and non-money identifiers.
    private static let units: [String: Int] = {
        var result: [String: Int] = [:]
        for code in Locale.commonISOCurrencyCodes where code != "XXX" && code != "XTS" {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.numberStyle = .currency
            formatter.currencyCode = code
            result[code] = formatter.maximumFractionDigits
        }
        return result
    }()

    public static func isValid(_ currency: String) -> Bool {
        currency.utf8.count == 3 && currency.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) } &&
            units[currency.uppercased()] != nil
    }

    public static func digits(_ currency: String) -> Int {
        // The fallback is a display convention only. Never validate with a default unit.
        units[currency.uppercased()] ?? 2
    }

    /// Require whole minor units without first rounding the evidence. Keeping fewer
    /// than 10^18 minor units per posting leaves Decimal enough significant digits
    /// to add even an Int-sized collection without losing its smallest unit.
    public static func isExact(_ amount: Decimal, currency: String) -> Bool {
        guard isValid(currency) else { return false }
        return isExact(amount, digits: digits(currency))
    }

    static func isExact(_ amount: Decimal, digits: Int) -> Bool {
        guard !amount.isNaN, abs(amount) < Decimal(sign: .plus, exponent: 18 - digits, significand: 1) else { return false }
        if amount.exponent >= -digits { return true }
        var raw = amount, rounded = Decimal()
        NSDecimalRound(&rounded, &raw, digits, .plain)
        return raw == rounded
    }

    public static func rounded(_ amount: Decimal, currency: String, mode: Decimal.RoundingMode = .plain) -> Decimal {
        var value = amount, result = Decimal()
        NSDecimalRound(&result, &value, digits(currency), mode)
        return result
    }
}

extension LedgerAnalytics {
    /// A child limit inside a group is already counted in that group's limit.
    public func outerBudgets(_ budgets: [BudgetLimit]) -> [BudgetLimit] {
        let local = budgets.filter { $0.isInCurrency(currency) }
        return local.filter { item in
            !local.contains { other in
                other.id != item.id && SpendingCategory.key(other.category) != SpendingCategory.key(item.category) &&
                CategoryCatalog.covers(other.category, category: item.category, placements: placements)
            }
        }
    }

    /// Preview and save use the same validation. Refunds never allow the source limit to go negative.
    /// `carried` is what each budget brought into the month, so what is free to move is the month's real room.
    public func movingLimit(_ amount: Decimal, from source: UUID, to target: UUID, in budgets: [BudgetLimit],
                            month: Date, through cutoff: Date, carried: [UUID: Decimal] = [:]) -> [BudgetLimit]? {
        let eligible = outerBudgets(budgets)
        guard amount > 0, CurrencyPrecision.rounded(amount, currency: currency) == amount,
              source != target, Set(budgets.map(\.id)).count == budgets.count,
              eligible.contains(where: { $0.id == source }), eligible.contains(where: { $0.id == target }),
              let i = budgets.firstIndex(where: { $0.id == source }), let j = budgets.firstIndex(where: { $0.id == target }),
              SpendingCategory.key(budgets[i].category) != SpendingCategory.key(budgets[j].category),
              amount < budgets[i].limit,
              amount <= budgets[i].limit + (carried[source] ?? 0) - budgetActivity(category: budgets[i].category, month: month, through: cutoff).spent
        else { return nil }
        var result = budgets
        result[i].limit -= amount
        result[j].limit += amount
        guard budgets[i].limit - result[i].limit == amount, result[j].limit - budgets[j].limit == amount else { return nil }
        return result
    }
}
