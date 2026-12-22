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

    public init(date: Date, amount: Decimal) {
        self.date = date
        self.amount = amount
    }
}

public enum SpendingCategory {
    public static func key(_ category: String) -> String {
        category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Exact category labels for moving principal. Interest and fees on the
    /// same account retain their own income or expense classifications.
    public static func isSavingsTransfer(_ category: String) -> Bool {
        let name = key(category)
        guard name.hasPrefix("hy") || name.contains("sav") || name.hasPrefix("high") else { return false }
        switch MerchantText.normalized(name) {
        case "hysa", "high yield savings", "high yield savings account", "savings",
             "savings transfer", "savings transfers", "transfer to savings", "transfer from savings",
             "savings contribution", "savings contributions", "transfer to hysa", "transfer from hysa":
            return true
        default: return false
        }
    }

    public static func isTransfer(_ category: String) -> Bool {
        let name = key(category)
        if isSavingsTransfer(name) { return true }
        if ["transfer", "transfers", "internal transfer", "credit card payment", "credit card payments"].contains(name) { return true }
        // A bank's own name for paying a card from another account ("Credit Card Bill Payment", "Card Payments"):
        // the purchases are already counted on the card, so counting the payment too would double the spending.
        let words = Set(name.split { !$0.isLetter }.map(String.init))
        return (words.contains("card") || words.contains("cards")) && !words.isDisjoint(with: ["payment", "payments", "repayment", "repayments"])
    }

    /// Categories whose names carry meaning for totals, so they can't be renamed away.
    public static func isReserved(_ category: String) -> Bool { isTransfer(category) || isDeclaredIncome(category) }

    /// Statement imports may use plural bank labels instead of the catalog's Paycheck.
    public static func isPaycheck(_ category: String) -> Bool {
        ["salary", "payroll", "paycheck", "paychecks", "wage", "wages"].contains(key(category))
    }

    /// A category that only ever holds money in, such as Income or Salary.
    public static func isDeclaredIncome(_ category: String) -> Bool {
        ["income", "interest", "investment income"].contains(key(category)) ||
            CategoryCatalog.builtInGroup(of: category) == "Income"
    }

    /// Explicitly categorized refunds offset the corresponding expense category.
    /// An uncategorized positive amount remains an inflow.
    public static func isIncome(_ category: String) -> Bool {
        // "Other" is a spending category someone chose, so a credit there offsets it like any refund.
        isDeclaredIncome(category) || ["uncategorized", "unassigned", ""].contains(key(category))
    }
}

extension FinancialAccount {
    /// Latest report in each calendar month, with the current balance taking precedence on a tie.
    public func monthlyBalances(in history: [AccountBalance], through cutoff: Date, calendar: Calendar = .current) -> [Date: AccountBalance] {
        var months: [Date: AccountBalance] = [:]
        func record(_ report: AccountBalance) {
            guard report.date <= cutoff, let month = calendar.dateInterval(of: .month, for: report.date)?.start else { return }
            if let existing = months[month], existing.date > report.date { return }
            months[month] = report
        }
        for report in history where report.accountID == id { record(report) }
        record(AccountBalance(accountID: id, date: asOf, amount: balance))
        return months
    }
}

public struct LedgerAnalytics: Sendable {
    public let snapshot: LedgerSnapshot
    public let currency: String
    public let calendar: Calendar
    /// The groups the person moved categories into, which decide what a group budget covers.
    public var placements: [String: String] = [:]
    let accounts: [FinancialAccount]
    let posted: [LedgerTransaction]
    let transactions: [LedgerTransaction]

    public init(snapshot: LedgerSnapshot, currency: String = "USD", calendar: Calendar = .current) {
        self.snapshot = snapshot
        self.currency = currency.uppercased()
        self.calendar = calendar
        // An account ID is the sole unit association on a posting. Reusing an
        // ID, even across currencies, makes the posting's unit unknowable.
        let counts = snapshot.accounts.reduce(into: [String: Int]()) { $0[$1.id, default: 0] += 1 }
        accounts = snapshot.accounts.filter {
            counts[$0.id] == 1 && $0.currency.caseInsensitiveCompare(currency) == .orderedSame
        }
        let ids = Set(accounts.map(\.id))
        posted = snapshot.transactions.filter { ids.contains($0.accountID) && !$0.isPending }
        transactions = posted.filter { $0.contributesToEarningsOrSpending }
    }

    public init(journal: EconomicLedger, currency: String, calendar: Calendar = .current) {
        self.init(snapshot: journal.presented.snapshot, currency: currency, calendar: calendar)
    }

    public func hasStatementCoverage(from start: Date, through cutoff: Date) -> Bool {
        start <= cutoff && !accounts.isEmpty && missingStatements(from: start, through: cutoff).isEmpty
    }

    /// Inclusive, account-specific calendar dates. A transaction-free day is covered
    /// only when a statement explicitly includes it.
    func missingStatements(from start: Date, through cutoff: Date) -> [StatementInterval] {
        guard start <= cutoff else { return [] }
        let spans = Dictionary(grouping: snapshot.statementIntervals ?? [], by: \.accountID)
        let last = calendar.startOfDay(for: cutoff)
        var gaps = [StatementInterval]()
        for account in accounts.filter({ !$0.isEnteredByHand }).sorted(by: { $0.id < $1.id }) {
            var next = calendar.startOfDay(for: start)
            for span in (spans[account.id] ?? []).sorted(by: { $0.firstDay < $1.firstDay }) {
                let first = calendar.startOfDay(for: span.firstDay)
                if first > last || next > last { break }
                guard span.firstDay <= span.lastDay else { continue }
                if first > next, let prior = calendar.date(byAdding: .day, value: -1, to: first) {
                    gaps.append(.init(accountID: account.id, firstDay: next, lastDay: prior))
                }
                if let after = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: span.lastDay)) {
                    next = max(next, after)
                }
            }
            if next <= last { gaps.append(.init(accountID: account.id, firstDay: next, lastDay: last)) }
        }
        return gaps
    }

    /// Uses a half-open calendar month so a posting at the next month's midnight belongs to that month.
    public func month(containing date: Date, through cutoff: Date = .distantFuture) -> MonthSummary {
        guard let interval = calendar.dateInterval(of: .month, for: date) else {
            return MonthSummary(income: 0, expenses: 0, spending: [])
        }
        let rows = transactions.filter { $0.date >= interval.start && $0.date < interval.end && $0.date <= cutoff }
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
        let entered = EnteredValues(accounts, balances: snapshot.balances)
        return (0..<months).reversed().compactMap { offset in
            guard let monthEnd = calendar.date(byAdding: .month, value: -offset, to: month.end) else { return nil }
            let cutoff = offset == 0 ? date : monthEnd.previousLedgerInstant
            let balances = accounts.compactMap { ($0.isEnteredByHand ? entered.value(of: $0.id, at: cutoff) : latestReport(of: $0, asOf: cutoff))?.amount }
            guard balances.count == accounts.count else { return nil }
            return BalancePoint(date: cutoff, amount: balances.reduce(0, +))
        }
    }

    private func latestReport(of account: FinancialAccount, asOf date: Date) -> AccountBalance? {
        let best = snapshot.balances.reversed().lazy.filter { $0.accountID == account.id && $0.date <= date }.max { $0.date < $1.date }
        if account.asOf <= date, account.asOf >= (best?.date ?? .distantPast) {
            return AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance)
        }
        return best
    }
}
