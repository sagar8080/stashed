import Foundation

/// Shared classification for monthly summaries, category evidence and daily cash activity.
public struct CashTotals: Sendable {
    public let income: Decimal
    /// Positive category totals are net purchases. Negative totals are refunds in excess of purchases.
    public let categoryTotals: [CategoryTotal]

    public static func isIncome(_ row: LedgerTransaction) -> Bool {
        if let kind = row.economicKind { return kind == .income }
        // Interest is income when it is paid to you and a cost when it is charged to you; a bank uses the one
        // word for both. A debit under Salary or Income stays there, as a correction to pay.
        if row.amount < 0, SpendingCategory.key(row.category) == "interest" { return false }
        return SpendingCategory.isDeclaredIncome(row.category) || (row.amount > 0 && SpendingCategory.isIncome(row.category))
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

/// Keep a ledger category named "Spent" or "Refunds" distinct from the statement totals.
public enum CashFlowBranch: Hashable, Sendable {
    case income, refunds, drawdown, spent, reversals, saved
    /// Signed totals, drawn on opposite sides of the diagram depending on direction.
    case netTransfers, netActivity
    case savingsOut, savingsIn, cardPayments, transfersIn, transfersOut

    public var isTransferComponent: Bool {
        switch self {
        case .savingsOut, .savingsIn, .cardPayments, .transfersIn, .transfersOut: true
        default: false
        }
    }

    case category(String)
    case remainder(after: Int)

    fileprivate init(_ key: String) {
        switch key {
        case "Income": self = .income
        case "Refunds": self = .refunds
        case "Drawdown": self = .drawdown
        case "Spent": self = .spent
        case "Income reversals": self = .reversals
        case "Saved": self = .saved
        default: self = .category(key)
        }
    }
}

public struct CashFlowMerchant: Identifiable, Equatable, Sendable {
    public let id: String
    fileprivate let descriptor: String
    /// Only format names for visible rows, even for a long all-time statement.
    public var name: String {
        let cleaned = MerchantName.display(descriptor)
        return cleaned.isEmpty ? "Unknown merchant" : cleaned
    }
    /// Signed contribution to the selected branch. A credit can reduce spending.
    public let amount: Decimal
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
    /// Signed ledger totals. The diagram splits opposite signs into separate, positive ribbons.
    public var netIncome: Decimal { income - incomeReversals }
    public var netSpending: Decimal { spent - refunds }
    public var netSavings: Decimal { saved - drawdown }
    public let categories: [CategoryTotal]
    /// The income and spending ledger used by budgets, recaps and the cash-flow cards.
    public let transactions: [LedgerTransaction]
    /// All visible posted rows, including both sides of any recorded transfer.
    public let postings: [LedgerTransaction]
    public let transfers: [LedgerTransaction]
    let linkedKeys: Set<TransactionKey>
    private let movement: [CashFlowBranch: Decimal]
    public let netTransfers: Decimal
    public let netActivity: Decimal
    public let excluded: [LedgerTransaction]
    public var operatingBranches: (sources: [CashFlowBranch], uses: [CashFlowBranch]) {
        let sources: [CashFlowBranch] = [.income, .refunds, .drawdown]
        let uses: [CashFlowBranch] = [.spent, .reversals, .saved]
        return (sources.filter { amount(for: $0) != 0 }, uses.filter { amount(for: $0) != 0 })
    }
    private let netByCategory: [String: Decimal]
    private let rowsByKey: [CashFlowBranch: [LedgerTransaction]]
    private static let builtInNames = Dictionary(uniqueKeysWithValues:
        CategoryCatalog.groups.flatMap(\.categories).map { (SpendingCategory.key($0), $0) })

    init(rows: [LedgerTransaction], currency: String) {
        self.currency = currency
        postings = rows.sorted(by: ledgerRowOrder)
        var activity: [LedgerTransaction] = [], moved: [LedgerTransaction] = [], other: [LedgerTransaction] = []
        var postedTotal = Decimal.zero
        for row in postings {
            postedTotal += row.amount
            if row.isMovement { moved.append(row) }
            else if row.contributesToEarningsOrSpending { activity.append(row) }
            else { other.append(row) }
        }
        netActivity = postedTotal
        excluded = other
        transfers = moved
        netTransfers = moved.reduce(0) { $0 + $1.amount }
        transactions = activity
        let totals = CashTotals(transactions)
        income = max(0, totals.income)
        incomeReversals = max(0, -totals.income)
        let breakdown = totals.categoryTotals.filter { $0.amount > 0 }
        spent = breakdown.reduce(0) { $0 + $1.amount }
        refunds = totals.categoryTotals.reduce(0) { $0 - min(0, $1.amount) }
        let surplus = income + refunds - spent - incomeReversals
        saved = max(0, surplus)
        drawdown = max(0, -surplus)

        categories = breakdown.map { item in
            let name = Self.builtInNames[SpendingCategory.key(item.category)] ?? item.category
            return CategoryTotal(category: name, amount: item.amount)
        }.sorted(by: CashTotals.amountOrder)
        let amounts = Dictionary(uniqueKeysWithValues: totals.categoryTotals.map { (SpendingCategory.key($0.category), $0.amount) })
        netByCategory = amounts
        var evidence: [CashFlowBranch: [LedgerTransaction]] = [:]
        // Cancel only reciprocal, equal pairs in this period. The visible half of
        // a cross-month payment still changes the accounts shown this month.
        let index = Dictionary(grouping: moved, by: TransactionKey.init)
        var linked = Set<TransactionKey>()
        var totalsByBranch: [CashFlowBranch: Decimal] = [:]
        for row in moved {
            let id = TransactionKey(row)
            if let peer = row.transferPeer, peer.accountID != row.accountID,
               index[id]?.count == 1, let matches = index[peer], matches.count == 1,
               matches[0].transferPeer == id, matches[0].amount == -row.amount, row.amount != 0 {
                linked.insert(id)
                continue
            }
            let branch: CashFlowBranch
            if row.economicKind == .savings || (row.economicKind == nil && SpendingCategory.isSavingsTransfer(row.category)) {
                branch = row.amount > 0 ? .savingsIn : .savingsOut
            } else if row.amount < 0 && (row.economicKind == .cardPayment || (row.economicKind == nil && SpendingCategory.key(row.category).contains("payment"))) {
                branch = .cardPayments
            } else {
                branch = row.amount > 0 ? .transfersIn : .transfersOut
            }
            evidence[branch, default: []].append(row)
            totalsByBranch[branch, default: 0] += row.amount
        }
        linkedKeys = linked
        movement = totalsByBranch
        for row in transactions {
            if CashTotals.isIncome(row) {
                guard totals.income != 0 else { continue }
                evidence[totals.income > 0 ? .income : .reversals, default: []].append(row)
            } else {
                let category = SpendingCategory.key(CashTotals.expenseName(row))
                let net = amounts[category] ?? 0
                if net > 0 {
                    evidence[.spent, default: []].append(row)
                    evidence[.category(category), default: []].append(row)
                } else if net < 0 {
                    evidence[.refunds, default: []].append(row)
                }
            }
        }
        rowsByKey = evidence
    }

    /// The balancing ribbon is the movement across all posted accounts. Direction
    /// determines its side. Widths are magnitudes, including for negative transfers.
    public var diagramBranches: (sources: [CashFlowBranch], uses: [CashFlowBranch]) {
        // The old account-activity diagram has no destination for unresolved postings.
        if !excluded.isEmpty { return operatingBranches }
        var sources: [CashFlowBranch] = [.income, .refunds, .savingsIn, .transfersIn]
        var uses: [CashFlowBranch] = [.spent, .reversals, .cardPayments, .savingsOut, .transfersOut]
        if netActivity < 0 { sources.append(.netActivity) }
        if netActivity > 0 { uses.append(.netActivity) }
        return (sources.filter { amount(for: $0) != 0 }, uses.filter { amount(for: $0) != 0 })
    }

    /// Positive categories are ranked by their actual net cost. Never manufacture an
    /// "Other" category or hide a single remaining category behind a summary.
    public func spendingBranches(limit: Int? = nil) -> [CashFlowBranch] {
        guard let limit, limit > 0, categories.count - 1 > limit else {
            return categories.map { .category($0.category) }
        }
        return categories.prefix(limit).map { .category($0.category) } + [.remainder(after: limit)]
    }

    /// All postings contributing to a branch, including offsetting credits and reversals.
    /// Saved and Drawdown are derived differences with no individually attributed postings.
    public func transactions(for branch: CashFlowBranch) -> [LedgerTransaction] {
        switch branch {
        case .netTransfers: return transfers
        case .netActivity: return postings
        case .category(let name):
            return rowsByKey[.category(SpendingCategory.key(name))] ?? []
        case .remainder(let count):
            let names = Set(categories.dropFirst(max(0, count)).map { SpendingCategory.key($0.category) })
            return (rowsByKey[.spent] ?? []).filter { names.contains(SpendingCategory.key(CashTotals.expenseName($0))) }
        default: return rowsByKey[branch] ?? []
        }
    }

    /// Compare the same category even if it was a net credit in the other period.
    /// For a collapsed tail use the current basket of categories in both periods.
    public func change(for branch: CashFlowBranch, from previous: MonthlyCashFlow) -> Decimal {
        if case .remainder(let count) = branch {
            return categories.dropFirst(max(0, count)).reduce(0) {
                $0 + $1.amount - previous.amount(for: .category($1.category))
            }
        }
        return amount(for: branch) - previous.amount(for: branch)
    }

    public func amount(for branch: CashFlowBranch) -> Decimal {
        switch branch {
        case .savingsOut, .savingsIn, .cardPayments, .transfersIn, .transfersOut: movement[branch] ?? 0
        case .netTransfers: netTransfers
        case .netActivity: netActivity
        case .income: income
        case .reversals: incomeReversals
        case .spent: spent
        case .refunds: refunds
        case .saved: saved
        case .drawdown: drawdown
        case .category(let name): netByCategory[SpendingCategory.key(name)] ?? 0
        case .remainder(let count): categories.dropFirst(max(0, count)).reduce(0) { $0 + $1.amount }
        }
    }

    /// Show the largest contributors first. Use the same merchant keys as Review
    /// and preserve the sign when returns came from a different merchant.
    public func merchants(for branch: CashFlowBranch) -> [CashFlowMerchant] {
        let incoming = branch.isTransferComponent || branch == .income || branch == .refunds || branch == .netTransfers || branch == .netActivity
        var sums: [String: Decimal] = [:], names: [String: String] = [:]
        for row in transactions(for: branch) {
            let key = MerchantName.key(row.merchant)
            if names[key] == nil { names[key] = row.merchant }
            sums[key, default: 0] += incoming ? row.amount : -row.amount
        }
        return sums.map { key, amount in
            CashFlowMerchant(id: key, descriptor: names[key] ?? "", amount: amount)
        }.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }

    // String lookups are retained for existing callers. Use typed branches for user-defined names.
    public func transactions(for key: String) -> [LedgerTransaction] { transactions(for: CashFlowBranch(key)) }
    public func change(for key: String, from previous: MonthlyCashFlow) -> Decimal {
        change(for: CashFlowBranch(key), from: previous)
    }
    public func breakdown(for key: String) -> [CategoryTotal] {
        if key == "Spent" { return categories }
        return merchants(for: CashFlowBranch(key)).map { CategoryTotal(category: $0.name, amount: $0.amount) }
    }
}

func ledgerRowOrder(_ lhs: LedgerTransaction, _ rhs: LedgerTransaction) -> Bool {
    if lhs.date != rhs.date { return lhs.date > rhs.date }
    if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
    return lhs.id < rhs.id
}

extension LedgerAnalytics {
    /// Combine postings before netting, so a refund can offset a purchase from an earlier month.
    public func cashFlow(through cutoff: Date) -> MonthlyCashFlow {
        MonthlyCashFlow(rows: posted.filter { $0.date <= cutoff }, currency: currency)
    }

    public func cashFlow(containing date: Date, through cutoff: Date = .distantFuture) -> MonthlyCashFlow {
        guard let interval = calendar.dateInterval(of: .month, for: date) else {
            return MonthlyCashFlow(rows: [], currency: currency)
        }
        let rows = posted.filter { $0.date >= interval.start && $0.date < interval.end && $0.date <= cutoff }
        return MonthlyCashFlow(rows: rows, currency: currency)
    }
}
