import Foundation

public struct CategoryTotal: Identifiable, Sendable, Equatable {
    public var id: String { category }
    public let category: String
    public let amount: Decimal

    public init(category: String, amount: Decimal) {
        self.category = category
        self.amount = amount
    }
}

public struct MonthSummary: Sendable, Equatable {
    public let income: Decimal
    public let expenses: Decimal
    public var saved: Decimal { income - expenses }
    public let spending: [CategoryTotal]
    /// Refunds beyond all purchases in their own category during this month.
    /// Net expenses equal the positive category totals less this credit.
    public var excessRefunds: Decimal { spending.reduce(0) { $0 + $1.amount } - expenses }
}

public struct BalancePoint: Identifiable, Sendable, Equatable {
    public var id: Date { date }
    public let date: Date
    public let amount: Decimal
}

public enum SpendingCategory {
    public static func key(_ category: String) -> String {
        category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func isTransfer(_ category: String) -> Bool {
        ["transfer", "transfers", "internal transfer", "credit card payment", "credit card payments"].contains(key(category))
    }

    /// Categories whose names carry meaning for totals, so they can't be renamed away.
    public static func isReserved(_ category: String) -> Bool { isTransfer(category) || isDeclaredIncome(category) }

    /// A category that only ever holds money in, such as Income or Salary.
    public static func isDeclaredIncome(_ category: String) -> Bool {
        ["income", "salary", "payroll", "interest", "investment income"].contains(key(category))
    }

    /// Explicitly categorized refunds offset the corresponding expense category.
    /// An uncategorized positive amount remains an inflow.
    public static func isIncome(_ category: String) -> Bool {
        isDeclaredIncome(category) || ["uncategorized", "unassigned", "other", ""].contains(key(category))
    }
}

public struct LedgerAnalytics: Sendable {
    public let snapshot: LedgerSnapshot
    public let currency: String
    public let calendar: Calendar
    let accounts: [FinancialAccount]
    let posted: [LedgerTransaction]
    let transactions: [LedgerTransaction]

    public init(snapshot: LedgerSnapshot, currency: String = "USD", calendar: Calendar = .current) {
        self.snapshot = snapshot
        self.currency = currency.uppercased()
        self.calendar = calendar
        accounts = snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }
        let ids = Set(accounts.map(\.id))
        posted = snapshot.transactions.filter { ids.contains($0.accountID) && !$0.isPending }
        transactions = posted.filter { !SpendingCategory.isTransfer($0.category) }
    }

    /// Uses a half-open calendar month so a posting at the next month's midnight belongs to that month.
    public func month(containing date: Date) -> MonthSummary {
        guard let interval = calendar.dateInterval(of: .month, for: date) else {
            return MonthSummary(income: 0, expenses: 0, spending: [])
        }
        let rows = transactions.filter { $0.date >= interval.start && $0.date < interval.end }
        return CashTotals(rows).summary
    }

    public func reportedAccounts(asOf date: Date) -> [FinancialAccount] {
        accounts.compactMap { account in
            guard let report = latestReport(of: account, asOf: date) else { return nil }
            var historical = account
            historical.balance = report.amount
            historical.asOf = report.date
            return historical
        }
    }

    public func netWorth(asOf date: Date) -> Decimal {
        accounts.compactMap { latestReport(of: $0, asOf: date)?.amount }.reduce(0, +)
    }

    /// Emits a point only once every account has a known balance. Earlier points use
    /// the most recent report available at the end of that month.
    public func netWorthHistory(ending date: Date, months: Int = 6) -> [BalancePoint] {
        guard !accounts.isEmpty, months > 0, let month = calendar.dateInterval(of: .month, for: date) else { return [] }
        return (0..<months).reversed().compactMap { offset in
            guard let monthEnd = calendar.date(byAdding: .month, value: -offset, to: month.end) else { return nil }
            let cutoff = offset == 0 ? date : monthEnd.addingTimeInterval(-0.001)
            let balances = accounts.compactMap { latestReport(of: $0, asOf: cutoff)?.amount }
            guard balances.count == accounts.count else { return nil }
            return BalancePoint(date: cutoff, amount: balances.reduce(0, +))
        }
    }

    private func latestReport(of account: FinancialAccount, asOf date: Date) -> AccountBalance? {
        let best = snapshot.balances.lazy.filter { $0.accountID == account.id && $0.date <= date }.max { $0.date < $1.date }
        if account.asOf <= date, account.asOf >= (best?.date ?? .distantPast) {
            return AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance)
        }
        return best
    }
}
