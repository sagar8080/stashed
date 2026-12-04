import Foundation

/// Shared classification for monthly summaries, category evidence and daily cash activity.
public struct CashTotals: Sendable {
    public let income: Decimal
    /// Positive category totals are net purchases. Negative totals are refunds in excess of purchases.
    public let categoryTotals: [CategoryTotal]

    public static func isIncome(_ row: LedgerTransaction) -> Bool {
        SpendingCategory.isDeclaredIncome(row.category) || (row.amount > 0 && SpendingCategory.isIncome(row.category))
    }

    public static func expenseName(_ row: LedgerTransaction) -> String {
        let name = row.category.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Uncategorized" : name
    }

    /// Rows have already been scoped to posted non-transfer activity in a single currency.
    public init(_ rows: [LedgerTransaction]) {
        var received: Decimal = 0
        var byCategory: [String: Decimal] = [:]
        var names: [String: String] = [:]
        for row in rows {
            if Self.isIncome(row) {
                received += row.amount
            } else {
                let name = Self.expenseName(row)
                let key = SpendingCategory.key(name)
                names[key] = min(names[key] ?? name, name)
                byCategory[key, default: 0] -= row.amount
            }
        }
        income = received
        categoryTotals = byCategory.map { CategoryTotal(category: names[$0.key]!, amount: $0.value) }
            .sorted(by: Self.amountOrder)
    }

    static func amountOrder(_ lhs: CategoryTotal, _ rhs: CategoryTotal) -> Bool {
        lhs.amount == rhs.amount ? lhs.category < rhs.category : lhs.amount > rhs.amount
    }

    public var summary: MonthSummary {
        MonthSummary(income: income, expenses: categoryTotals.reduce(0) { $0 + $1.amount },
                     spending: categoryTotals.filter { $0.amount > 0 })
    }
}

/// A single-currency, posted cash-flow statement. Opposite movements within a category
/// offset each other before the remaining value is assigned to a source or use.
public struct MonthlyCashFlow: Sendable, Equatable {
    public let currency: String
    public let income: Decimal
    public let refunds: Decimal
    public let drawdown: Decimal
    public let spent: Decimal
    public let incomeReversals: Decimal
    public let saved: Decimal
    public var netSavings: Decimal { saved - drawdown }
    public let categories: [CategoryTotal]
    public let transactions: [LedgerTransaction]
    private let rowsByKey: [String: [LedgerTransaction]]
    private let detailByKey: [String: [CategoryTotal]]

    private static let primary = ["Housing", "Groceries", "Dining", "Shopping"]
    private static func branch(for category: String) -> String {
        primary.first { $0.caseInsensitiveCompare(category) == .orderedSame } ?? "Other"
    }

    init(rows: [LedgerTransaction], currency: String) {
        self.currency = currency
        transactions = rows.sorted(by: ledgerRowOrder)
        let totals = CashTotals(transactions)
        income = max(0, totals.income)
        incomeReversals = max(0, -totals.income)
        let breakdown = totals.categoryTotals.filter { $0.amount > 0 }
        spent = breakdown.reduce(0) { $0 + $1.amount }
        refunds = totals.categoryTotals.reduce(0) { $0 - min(0, $1.amount) }
        let surplus = income + refunds - spent - incomeReversals
        saved = max(0, surplus)
        drawdown = max(0, -surplus)

        let netByCategory = Dictionary(uniqueKeysWithValues: totals.categoryTotals.map { (SpendingCategory.key($0.category), $0.amount) })
        var allocated: [String: Decimal] = [:]
        var detail: [String: [CategoryTotal]] = [:]
        for item in breakdown {
            let key = Self.branch(for: item.category)
            allocated[key, default: 0] += item.amount
            if key == "Other" { detail[key, default: []].append(item) }
        }
        categories = (Self.primary + ["Other"]).compactMap { key in
            allocated[key].map { CategoryTotal(category: key, amount: $0) }
        }
        detail["Spent"] = breakdown
        var evidence: [String: [LedgerTransaction]] = [:]
        var merchants: [String: [String: Decimal]] = [:]
        for row in transactions {
            let key: String
            let weight: Decimal
            if CashTotals.isIncome(row) {
                guard totals.income != 0 else { continue }
                key = totals.income > 0 ? "Income" : "Income reversals"
                weight = totals.income > 0 ? row.amount : -row.amount
            } else {
                let category = CashTotals.expenseName(row)
                let net = netByCategory[SpendingCategory.key(category)] ?? 0
                guard net != 0 else { continue }
                key = net < 0 ? "Refunds" : Self.branch(for: category)
                weight = net < 0 ? row.amount : -row.amount
                if net > 0 { evidence["Spent", default: []].append(row) }
            }
            evidence[key, default: []].append(row)
            if key != "Other" { merchants[key, default: [:]][row.merchant, default: 0] += weight }
        }
        for (key, amounts) in merchants {
            detail[key] = amounts.map { CategoryTotal(category: $0.key, amount: $0.value) }
                .sorted(by: CashTotals.amountOrder)
        }
        rowsByKey = evidence
        detailByKey = detail
    }

    /// All postings contributing to the selected net amount, including relevant offsets.
    /// Saved and Drawdown are derived differences and have no attributed postings.
    public func transactions(for key: String) -> [LedgerTransaction] { rowsByKey[key] ?? [] }

    /// Other and Spent break down by original spending category. Named leaves and
    /// income/refund branches break down by merchant, with any credits kept signed.
    public func breakdown(for key: String) -> [CategoryTotal] { detailByKey[key] ?? [] }
}

func ledgerRowOrder(_ lhs: LedgerTransaction, _ rhs: LedgerTransaction) -> Bool {
    if lhs.date != rhs.date { return lhs.date > rhs.date }
    if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
    return lhs.id < rhs.id
}

extension LedgerAnalytics {
    public func cashFlow(containing date: Date, through cutoff: Date = .distantFuture) -> MonthlyCashFlow {
        guard let interval = calendar.dateInterval(of: .month, for: date) else {
            return MonthlyCashFlow(rows: [], currency: currency)
        }
        let rows = transactions.filter { $0.date >= interval.start && $0.date < interval.end && $0.date <= cutoff }
        return MonthlyCashFlow(rows: rows, currency: currency)
    }
}
