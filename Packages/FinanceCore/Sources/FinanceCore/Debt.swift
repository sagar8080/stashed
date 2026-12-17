import Foundation

/// What the person tells Stashed about a card or loan. Statements don't carry these reliably.
public struct DebtTerms: Identifiable, Codable, Equatable, Sendable {
    public var id: String { accountID }
    public var accountID: String
    /// The yearly rate as a percentage, so 24.99 means 24.99%.
    public var apr: Decimal
    /// The fixed amount paid each month at least.
    public var minimumPayment: Decimal
    public var creditLimit: Decimal?
    /// The day of the month a payment is due.
    public var dueDay: Int?

    public init(accountID: String, apr: Decimal, minimumPayment: Decimal, creditLimit: Decimal? = nil, dueDay: Int? = nil) {
        self.accountID = accountID
        self.apr = apr
        self.minimumPayment = minimumPayment
        self.creditLimit = creditLimit
        self.dueDay = dueDay
    }
}

/// One balance owed, as the planner sees it.
public struct Debt: Identifiable, Equatable, Sendable {
    public let id: String
    public let currency: String
    public var name: String
    /// What is owed, as a positive amount.
    public var balance: Decimal
    public var apr: Decimal
    public var minimumPayment: Decimal
    public var creditLimit: Decimal?

    public init(id: String, name: String, balance: Decimal, apr: Decimal, minimumPayment: Decimal,
                creditLimit: Decimal? = nil, currency: String = "USD") {
        self.id = id
        self.currency = currency.uppercased()
        self.name = name
        self.balance = balance
        self.apr = apr
        self.minimumPayment = minimumPayment
        self.creditLimit = creditLimit
    }

    /// The share of the limit in use, from 0 to 1 and above when over the limit.
    public var utilization: Decimal? {
        guard let creditLimit, creditLimit > 0 else { return nil }
        return max(0, balance) / creditLimit
    }

    /// Interest for one month on the balance today.
    public var monthlyInterest: Decimal { CurrencyPrecision.rounded(max(0, balance) * apr / 1200, currency: currency) }
}

public enum PayoffStrategy: String, CaseIterable, Codable, Sendable {
    /// Each debt gets its own minimum and nothing more.
    case minimums
    /// Everything spare goes to the highest rate first. This pays the least interest.
    case avalanche
    /// Everything spare goes to the smallest balance first. This clears a debt soonest.
    case snowball
}

/// Arithmetic on the person's own debts: how long each takes and what it costs in interest at a
/// monthly payment. Interest is charged monthly on the balance, minimums are fixed amounts, and
/// no new purchases are assumed. It compares strategies; it doesn't recommend one.
public struct PayoffPlan: Equatable, Sendable {
    public struct Line: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        /// Nil when the payment never clears the debt.
        public let months: Int?
        public let payoffDate: Date?
        public let interest: Decimal
        /// What this debt gets in the first month.
        public let firstPayment: Decimal
    }

    public let strategy: PayoffStrategy
    /// What is paid each month while any debt remains. Never less than the minimums together.
    public let monthlyPayment: Decimal
    /// Months until every debt is clear. Nil when a payment doesn't cover its interest.
    public let months: Int?
    public let payoffDate: Date?
    public let totalInterest: Decimal
    public let debts: [Line]
    /// The total owed at the end of each month, for a chart.
    public let balances: [Decimal]
}

public enum DebtPlanner {
    /// Credit and loan accounts that have terms and a balance owed.
    public static func debts(in snapshot: LedgerSnapshot, terms: [DebtTerms]) -> [Debt] {
        let byAccount = Dictionary(terms.map { ($0.accountID, $0) }, uniquingKeysWith: { first, _ in first })
        return snapshot.accounts.compactMap { account in
            guard [.credit, .loan].contains(account.kind), account.balance < 0, let terms = byAccount[account.id] else { return nil }
            return Debt(id: account.id, name: account.name, balance: -account.balance, apr: terms.apr,
                        minimumPayment: terms.minimumPayment, creditLimit: terms.creditLimit, currency: account.currency)
        }
    }

    /// Simulates month by month from `date`. A payment freed when one debt clears moves to the
    /// next, except with `.minimums`. Stops after 50 years.
    public static func plan(_ debts: [Debt], monthlyPayment: Decimal = 0, strategy: PayoffStrategy, from date: Date,
                            calendar: Calendar = .current) -> PayoffPlan {
        let open = debts.filter { $0.balance > 0 }
        let minimums = open.reduce(Decimal.zero) { $0 + max(0, $1.minimumPayment) }
        let payment = strategy == .minimums ? minimums : max(monthlyPayment, minimums)
        var balance = Dictionary(uniqueKeysWithValues: open.map { ($0.id, $0.balance) })
        var interest: [String: Decimal] = [:], cleared: [String: Int] = [:], first: [String: Decimal] = [:]
        var totals: [Decimal] = []
        var month = 0
        let order = open.sorted { a, b in
            switch strategy {
            case .snowball: (a.balance, -a.apr, a.id) < (b.balance, -b.apr, b.id)
            case .avalanche, .minimums: (-a.apr, a.balance, a.id) < (-b.apr, b.balance, b.id)
            }
        }
        while cleared.count < open.count, month < 600 {
            month += 1
            let owedBefore = balance.values.reduce(0, +)
            var pool = payment
            for debt in open where cleared[debt.id] == nil {
                let charge = CurrencyPrecision.rounded(balance[debt.id, default: 0] * debt.apr / 1200, currency: debt.currency)
                interest[debt.id, default: 0] += charge
                balance[debt.id, default: 0] += charge
            }
            func pay(_ debt: Debt, _ amount: Decimal) {
                let paid = min(max(0, amount), balance[debt.id, default: 0])
                guard paid > 0 else { return }
                balance[debt.id, default: 0] -= paid
                pool -= paid
                if month == 1 { first[debt.id, default: 0] += paid }
                if balance[debt.id, default: 0] == 0 { cleared[debt.id] = month }
            }
            for debt in open where cleared[debt.id] == nil { pay(debt, max(0, debt.minimumPayment)) }
            if strategy != .minimums {
                for debt in order where cleared[debt.id] == nil && pool > 0 { pay(debt, pool) }
            }
            let owed = balance.values.reduce(0, +)
            totals.append(owed)
            // The payment didn't cover the month's interest, so the debt only grows.
            if owed >= owedBefore { break }
        }
        func when(_ months: Int?) -> Date? { months.flatMap { calendar.date(byAdding: .month, value: $0, to: date) } }
        let done = cleared.count == open.count
        let lines = debts.map { debt in
            let months = debt.balance > 0 ? cleared[debt.id] : 0
            return PayoffPlan.Line(id: debt.id, name: debt.name, months: months, payoffDate: when(months),
                                   interest: interest[debt.id] ?? 0, firstPayment: first[debt.id] ?? 0)
        }
        return PayoffPlan(strategy: strategy, monthlyPayment: payment, months: done ? month : nil, payoffDate: done ? when(month) : nil,
                          totalInterest: interest.values.reduce(0, +), debts: lines, balances: totals)
    }

    /// The three strategies at one monthly payment, in `PayoffStrategy.allCases` order.
    public static func compare(_ debts: [Debt], monthlyPayment: Decimal, from date: Date, calendar: Calendar = .current) -> [PayoffPlan] {
        PayoffStrategy.allCases.map { plan(debts, monthlyPayment: monthlyPayment, strategy: $0, from: date, calendar: calendar) }
    }

}

extension LedgerAnalytics {
    static let interestCategories: Set<String> = ["interest", "interest charge", "interest charged", "finance charge", "finance charges"]

    /// Interest charged to one account from `start` up to `end`, with the rows behind it.
    public func interestCharged(accountID: String, from start: Date, to end: Date) -> (total: Decimal, rows: [LedgerTransaction]) {
        let rows = posted.filter { row in
            row.accountID == accountID && row.amount < 0 && row.date >= start && row.date <= end &&
                (Self.interestCategories.contains(SpendingCategory.key(row.category)) ||
                 row.merchant.uppercased().range(of: #"\b(INTEREST CHARGED?|FINANCE CHARGE|PURCHASE INTEREST|INTEREST ON)\b"#, options: .regularExpression) != nil)
        }.sorted(by: ledgerRowOrder)
        return (rows.reduce(0) { $0 - $1.amount }, rows)
    }
}
