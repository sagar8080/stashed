import Foundation

/// One number for a month's spending, for people who don't want a limit for each category.
public struct FlexibleRule: Codable, Equatable, Sendable {
    /// Nil until the person sets one.
    public var limit: Decimal?
    /// Categories the person counts as bills, and ones they count as flexible, by `SpendingCategory.key`, sorted.
    public private(set) var asBills: [String] = []
    public private(set) var asFlexible: [String] = []

    public init(limit: Decimal? = nil) { self.limit = limit }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        limit = try values.decodeIfPresent(Decimal.self, forKey: .limit)
        asBills = try values.decodeIfPresent([String].self, forKey: .asBills) ?? []
        asFlexible = try values.decodeIfPresent([String].self, forKey: .asFlexible) ?? []
    }

    /// Categories that are bills by what they are, even when their amounts change too much to read as a schedule.
    public static let bills: Set<String> = Set([
        "Housing", "Rent", "Mortgage", "Home Insurance", "Property Tax", "Home Security", "Car Payment", "Car Insurance",
        "Utilities", "Electricity", "Water", "Internet", "Phone", "Subscriptions", "Streaming", "Gas & Electricity", "Sewer & Waste",
        "Health Insurance", "Insurance", "Loan Payment", "Taxes", "Interest Charges"
    ].map(SpendingCategory.key))

    /// Whether a whole category counts as bills. Nil when it depends on the charge: one on a schedule is a bill.
    func isBill(_ category: String) -> Bool? {
        let key = SpendingCategory.key(category)
        if asBills.contains(key) { return true }
        if asFlexible.contains(key) { return false }
        return Self.bills.contains(key) ? true : nil
    }

    /// Counts a category as bills, or as flexible, from now on and in every month shown.
    public mutating func count(_ category: String, asBills bills: Bool) {
        let key = SpendingCategory.key(category)
        asBills.removeAll { $0 == key }
        asFlexible.removeAll { $0 == key }
        if bills { asBills = (asBills + [key]).sorted() } else { asFlexible = (asFlexible + [key]).sorted() }
    }

    public mutating func rename(_ old: String, to new: String) {
        let old = SpendingCategory.key(old), new = SpendingCategory.key(new)
        func moved(_ keys: [String]) -> [String] { Set(keys.map { $0 == old ? new : $0 }).sorted() }
        asBills = moved(asBills)
        asFlexible = moved(asFlexible).filter { !asBills.contains($0) }
    }
}

/// A month's net spending in two parts that always add up to it: bills, and everything else. Transfers, card payments
/// and money moved to savings are not spending, so they are in neither.
public struct FlexibleMonth: Sendable, Equatable {
    /// Everything that isn't a bill, with the month-end estimate and today's place in the month.
    public let activity: BudgetActivity
    public let billRows: [LedgerTransaction]
    /// Net flexible spending and net bills by category, largest first. A category in credit is below zero.
    public let flexible: [CategoryTotal]
    public let bills: [CategoryTotal]
    public let pace: SpendingPace

    public var billsSpent: Decimal { bills.reduce(0) { $0 + $1.amount } }
    public var total: Decimal { activity.spent + billsSpent }

    /// What is left for each day still to come, today included, rounded down to a whole unit of the currency.
    public func perDay(limit: Decimal, currency: String) -> Decimal? {
        let left = limit - activity.spent
        guard !activity.finished, left > 0 else { return nil }
        return CurrencyPrecision.rounded(left / Decimal(activity.daysLeft + 1), currency: currency, mode: .down)
    }
}

/// A starting figure for the flexible budget: the middle one of the last whole months, rounded up.
public struct FlexibleSuggestion: Sendable, Equatable {
    public struct Month: Sendable, Equatable, Identifiable {
        public let month: Date
        public let spent: Decimal
        public var id: Date { month }
    }
    public let suggested: Decimal
    public let typical: Decimal
    /// The months it rests on, oldest first.
    public let months: [Month]
}

extension LedgerAnalytics {
    private struct ChargeSeries: Hashable {
        let account: String, merchant: String
        init(_ row: LedgerTransaction) { account = row.accountID; merchant = row.merchantMatchKey }
        init(_ payment: RecurringPayment) { account = payment.accountID; merchant = payment.merchantKey }
    }

    /// Splits a month's spending into bills and the rest. What was a bill is read from the charges up to that month's
    /// own end, so a month always splits the same way whichever screen or later month asks.
    private func split(_ interval: DateInterval, through cutoff: Date, rule: FlexibleRule, notBills: Set<String>)
        -> (flexible: [LedgerTransaction], bills: [LedgerTransaction]) {
        let end = min(cutoff, interval.end.previousLedgerInstant)
        let scheduled = Set(schedules(asOf: end).filter { !notBills.contains($0.id) }.map(ChargeSeries.init))
        var flexible: [LedgerTransaction] = [], bills: [LedgerTransaction] = []
        for row in spendingRows(in: interval, through: end, category: nil) {
            if rule.isBill(CashTotals.expenseName(row)) ?? scheduled.contains(ChargeSeries(row)) { bills.append(row) } else { flexible.append(row) }
        }
        return (flexible, bills)
    }

    /// - Parameter notBills: ids of recurring charges the person said are not bills.
    public func flexibleMonth(_ month: Date, through cutoff: Date, rule: FlexibleRule = FlexibleRule(), notBills: Set<String> = []) -> FlexibleMonth {
        // The month-end estimate and the pace chart ask for the same months, so each is split once.
        var known: [DateInterval: (flexible: [LedgerTransaction], bills: [LedgerTransaction])] = [:]
        func parts(_ interval: DateInterval) -> (flexible: [LedgerTransaction], bills: [LedgerTransaction]) {
            if let found = known[interval] { return found }
            let found = split(interval, through: cutoff, rule: rule, notBills: notBills)
            known[interval] = found
            return found
        }
        let bills = calendar.dateInterval(of: .month, for: month).map { $0.start <= cutoff ? parts($0).bills : [] } ?? []
        let activity = activity(month: month, through: cutoff) { interval, _ in parts(interval).flexible }
        return FlexibleMonth(activity: activity, billRows: bills.sorted(by: ledgerRowOrder),
                             flexible: CashTotals(activity.rows).categoryTotals, bills: CashTotals(bills).categoryTotals,
                             pace: spendingPace(month: month, through: cutoff) { interval, _ in parts(interval).flexible })
    }

    /// The whole months before `date` that a flexible budget can be judged from, oldest first.
    public func flexibleHistory(before date: Date, count: Int = 6, rule: FlexibleRule = FlexibleRule(), notBills: Set<String> = []) -> [FlexibleSuggestion.Month] {
        recordedMonths(upTo: date, count: count, through: date).dropFirst().reversed().compactMap { start in
            guard let interval = calendar.dateInterval(of: .month, for: start) else { return nil }
            let rows = split(interval, through: date, rule: rule, notBills: notBills).flexible
            return .init(month: interval.start, spent: rows.reduce(0) { $0 - $1.amount })
        }
    }

    /// Needs three whole months, as category suggestions do.
    public func suggestedFlexible(asOf date: Date, rule: FlexibleRule = FlexibleRule(), notBills: Set<String> = []) -> FlexibleSuggestion? {
        let months = flexibleHistory(before: date, rule: rule, notBills: notBills)
        guard months.count >= 3 else { return nil }
        let sorted = months.map(\.spent).sorted(), middle = sorted.count / 2
        let typical = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        guard typical > 0 else { return nil }
        return FlexibleSuggestion(suggested: Self.roundedUp(typical), typical: typical, months: months)
    }
}
