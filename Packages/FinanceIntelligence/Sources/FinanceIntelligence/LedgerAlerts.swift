import Foundation
import FinanceCore

/// The things a person can ask to be told about when Stashed isn't in front of them.
public enum LedgerAlertKind: String, Codable, CaseIterable, Sendable {
    /// A posted purchase of the limit or more.
    case largeCharge
    /// A cash account's reported balance under the limit.
    case lowBalance
    /// A budget with the limit's percentage of it spent this month.
    case budget
    /// A charge that has started to repeat, of the limit or more.
    case newRecurring
    /// A repeating charge that went up by the limit's percentage or more.
    case priceRise
}

/// One kind's switch and limit. The limit outlives the switch, so turning an alert back on keeps it.
public struct AlertRule: Codable, Equatable, Sendable {
    public var isOn: Bool
    /// Money in the rules' currency, or a percentage for `budget` and `priceRise`.
    public var limit: Decimal

    public init(isOn: Bool = false, limit: Decimal) {
        self.isOn = isOn
        self.limit = limit
    }
}

/// One thing that happened.
public struct LedgerAlert: Equatable, Sendable {
    public let kind: LedgerAlertKind
    /// The merchant, account or budget category as the ledger shows it.
    public let subject: String
    /// The charge, balance or amount spent.
    public let amount: Decimal
    /// The price before a rise, or the budget's limit.
    public let reference: Decimal?
    public let currency: String
    public let accountID: String?
    /// The charge that raised it.
    public let charge: TransactionKey?
}

/// What earlier looks saw. An event is new only if it isn't here, so each one fires once.
public struct AlertMemory: Codable, Equatable, Sendable {
    /// The day of the last look. Nil until the first, which marks everything as seen.
    public internal(set) var looked: Date?
    var accounts: Set<String> = []
    /// Row keys of the charges in the last `LedgerAlerts.memoryDays` days.
    var charges: Set<String> = []
    var recurring: Set<String> = []
    /// Accounts that were under the limit. One that recovers leaves, so it can fire again.
    var low: Set<String> = []
    /// "2026-12|dining" for each budget past the limit this month.
    var budgets: Set<String> = []

    public init() {}
}

/// Decides what is worth an alert. Pure: the ledger and what was seen go in, alerts come out.
public struct LedgerAlerts: Sendable {
    /// The longest anything stays news. Older charges are remembered as seen and never fire.
    static let memoryDays = 45
    /// A charge posted this many days before the last look is still news: banks post late.
    static let lateDays = 7
    /// How far back `history` counts.
    public static let historyDays = 90

    let analytics: LedgerAnalytics
    let recurring: [RecurringPayment]
    let budgets: [BudgetPlan]
    let through: Date
    let quietCharges: Set<TransactionKey>
    let quietCategories: Set<String>
    private var calendar: Calendar { analytics.calendar }

    /// `recurring` leaves out charges the person said don't repeat. `quietCharges` are the rows behind findings
    /// the person dismissed, snoozed or turned off, and `quietCategories` the `SpendingCategory.key`s they turned
    /// unusual charges off for. Neither raises a large-charge alert. A budget's `limit` is what the month may
    /// spend: its own limit and anything carried in.
    public init(analytics: LedgerAnalytics, recurring: [RecurringPayment], budgets: [BudgetPlan], through: Date,
                quietCharges: Set<TransactionKey> = [], quietCategories: Set<String> = []) {
        self.analytics = analytics
        self.recurring = recurring.filter { $0.currency.uppercased() == analytics.currency }
        self.budgets = budgets
        self.through = through
        self.quietCharges = quietCharges
        self.quietCategories = quietCategories
    }

    // MARK: Looking

    /// Everything that is new since `memory`, most useful first, and the memory to save before showing any of it.
    /// The first look returns nothing.
    public func look(rules: [LedgerAlertKind: AlertRule], memory: AlertMemory) -> (alerts: [LedgerAlert], memory: AlertMemory) {
        let today = calendar.startOfDay(for: through)
        let accounts = analytics.reportedAccounts(asOf: through)
        let charges = purchases(from: day(-Self.memoryDays, from: today))
        var next = memory
        next.looked = today
        next.accounts.formUnion(analytics.snapshot.accounts.filter { $0.currency.uppercased() == analytics.currency }.map(\.id))
        next.charges = Set(charges.map(\.key.rowKey))
        next.recurring.formUnion(recurring.map(\.id))
        remember(rules, accounts: accounts, in: &next)
        guard let looked = memory.looked else { return ([], next) }

        // Days since the last look count in full, up to what is remembered.
        let oldest = max(day(-Self.memoryDays, from: today), day(-Self.lateDays, from: min(looked, today)))
        let new = charges.filter { $0.date >= oldest && memory.accounts.contains($0.key.accountID) && !memory.charges.contains($0.key.rowKey) }
        func limit(_ kind: LedgerAlertKind) -> Decimal? { rules[kind].flatMap { $0.isOn ? $0.limit : nil } }

        var alerts: [LedgerAlert] = []
        for account in accounts.sorted(by: { $0.id < $1.id }) where next.low.contains(account.id) && !memory.low.contains(account.id) &&
            memory.accounts.contains(account.id) {
            alerts.append(LedgerAlert(kind: .lowBalance, subject: account.name, amount: account.balance, reference: limit(.lowBalance),
                                      currency: analytics.currency, accountID: account.id, charge: nil))
        }
        for budget in budgets.sorted(by: { $0.category < $1.category }) {
            let id = budgetID(budget)
            guard next.budgets.contains(id), !memory.budgets.contains(id) else { continue }
            alerts.append(LedgerAlert(kind: .budget, subject: budget.category, amount: spent(budget), reference: budget.limit,
                                      currency: analytics.currency, accountID: nil, charge: nil))
        }
        // A schedule is news when the charge it rests on is. An old statement that reveals one isn't.
        var latest: [Series: Charge] = [:]
        for charge in new { latest[charge.series] = latest[charge.series].map { ($0.date, $0.key.rowKey) > (charge.date, charge.key.rowKey) ? $0 : charge } ?? charge }
        for payment in recurring.sorted(by: { $0.id < $1.id }) {
            guard let charge = latest[Series(accountID: payment.accountID, merchantKey: payment.merchantKey)],
                  calendar.isDate(charge.date, inSameDayAs: payment.lastDate) else { continue }
            func alert(_ kind: LedgerAlertKind, _ reference: Decimal?) -> LedgerAlert {
                LedgerAlert(kind: kind, subject: payment.merchantName, amount: payment.amount, reference: reference,
                            currency: analytics.currency, accountID: payment.accountID, charge: charge.key)
            }
            if !memory.recurring.contains(payment.id) {
                if let limit = limit(.newRecurring), payment.amount >= limit { alerts.append(alert(.newRecurring, nil)) }
            } else if let limit = limit(.priceRise), let rise = Self.rise(payment), rise >= limit {
                alerts.append(alert(.priceRise, payment.previousAmount))
            }
        }
        if let limit = limit(.largeCharge) {
            for charge in new where charge.amount >= limit && !isQuiet(charge) {
                alerts.append(LedgerAlert(kind: .largeCharge, subject: charge.merchant, amount: charge.amount, reference: nil,
                                          currency: analytics.currency, accountID: charge.key.accountID, charge: charge.key))
            }
        }
        return (alerts, next)
    }

    /// The memory after a switch or limit changes: whatever is already past the new limit counts as seen.
    public func settled(rules: [LedgerAlertKind: AlertRule], memory: AlertMemory) -> AlertMemory {
        guard memory.looked != nil else { return look(rules: rules, memory: memory).memory }
        var next = memory
        remember(rules, accounts: analytics.reportedAccounts(asOf: through), in: &next)
        return next
    }

    /// The conditions that hold now, for the kinds that are on.
    private func remember(_ rules: [LedgerAlertKind: AlertRule], accounts: [FinancialAccount], in memory: inout AlertMemory) {
        if let rule = rules[.lowBalance], rule.isOn {
            let today = calendar.startOfDay(for: through)
            for account in accounts where account.kind == .checking || account.kind == .savings {
                // An old statement's balance says nothing about today, so it changes nothing.
                guard account.asOf >= day(-Self.lateDays, from: today) else { continue }
                if account.balance < rule.limit { memory.low.insert(account.id) } else { memory.low.remove(account.id) }
            }
        } else { memory.low = [] }
        if let rule = rules[.budget], rule.isOn {
            let month = monthStamp(through) + "|"
            memory.budgets = memory.budgets.filter { $0.hasPrefix(month) }
            for budget in budgets {
                // Earlier months can use up all a budget carries. Then anything spent is past it.
                let spent = spent(budget)
                if budget.limit > 0 ? spent * 100 >= budget.limit * rule.limit : spent > 0 { memory.budgets.insert(budgetID(budget)) }
            }
        } else { memory.budgets = [] }
    }

    // MARK: Charges

    struct Series: Hashable {
        let accountID: String
        let merchantKey: String
    }

    /// One charge as the bank posted it. A purchase the person split counts once, at its full amount.
    struct Charge {
        let key: TransactionKey
        let date: Date
        let merchant: String
        let category: String
        let series: Series
        var amount: Decimal
    }

    private func purchases(from start: Date) -> [Charge] {
        let accounts = Set(analytics.reportedAccounts(asOf: .distantFuture).map(\.id))
        var found: [TransactionKey: Charge] = [:]
        for row in analytics.snapshot.transactions where !row.isPending && row.amount < 0 && row.date >= start && row.date <= through &&
            row.transferPeer == nil && row.contributesToEarningsOrSpending && accounts.contains(row.accountID) {
            let key = TransactionKey(accountID: row.accountID, transactionID: row.splitParentID ?? row.id)
            if found[key] != nil { found[key]?.amount -= row.amount }
            else {
                found[key] = Charge(key: key, date: row.date, merchant: MerchantName.display(row.merchant), category: row.category,
                                    series: Series(accountID: row.accountID, merchantKey: row.merchantMatchKey), amount: -row.amount)
            }
        }
        return found.values.sorted { ($0.date, $0.key.rowKey) > ($1.date, $1.key.rowKey) }
    }

    private func isQuiet(_ charge: Charge) -> Bool {
        quietCharges.contains(charge.key) || quietCategories.contains(SpendingCategory.key(charge.category))
    }

    /// How much more the latest charge is than the one before, in percent. Nil when it didn't rise.
    static func rise(_ payment: RecurringPayment) -> Decimal? {
        guard payment.previousAmount > 0, payment.amount > payment.previousAmount else { return nil }
        return (payment.amount - payment.previousAmount) * 100 / payment.previousAmount
    }

    private func spent(_ budget: BudgetPlan) -> Decimal {
        analytics.budgetActivity(category: budget.category, month: through, through: through).spent
    }

    private func budgetID(_ budget: BudgetPlan) -> String { monthStamp(through) + "|" + SpendingCategory.key(budget.category) }

    private func monthStamp(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    private func day(_ offset: Int, from date: Date) -> Date { calendar.date(byAdding: .day, value: offset, to: date) ?? date }
}

// MARK: The last three months

/// The person's own last 90 days as values a limit can be tried against, so a slider can say at every
/// position how often it would have fired.
public struct AlertHistory: Equatable, Sendable {
    /// One value for each time something happened: money, or a percentage for `budget` and `priceRise`.
    /// For `lowBalance`, the lowest balance of each dip; see `count`.
    fileprivate(set) var charges: [Decimal] = []
    fileprivate(set) var balances: [[Decimal]] = []
    fileprivate(set) var budgets: [BudgetRun] = []
    fileprivate(set) var recurring: [Decimal] = []
    fileprivate(set) var rises: [Decimal] = []

    struct BudgetRun: Equatable, Sendable {
        /// The most of the budget spent by the end of each day, in percent, from the first of the month.
        let percent: [Decimal]
        /// How many of those days came before the 90 counted.
        let before: Int
    }

    public init() {}

    /// The person's own figures to mark along the slider.
    public func values(_ kind: LedgerAlertKind) -> [Decimal] {
        switch kind {
        case .largeCharge: charges
        case .lowBalance: balances.flatMap { $0 }
        case .budget: budgets.compactMap { $0.percent.last }
        case .newRecurring: recurring
        case .priceRise: rises
        }
    }

    /// How many alerts this limit would have sent.
    public func count(_ kind: LedgerAlertKind, limit: Decimal) -> Int {
        switch kind {
        case .largeCharge: charges.count { $0 >= limit }
        // Each time a balance went from the limit or more to under it.
        case .lowBalance: balances.reduce(0) { total, days in total + zip(days, days.dropFirst()).count { $0 >= limit && $1 < limit } }
        case .budget: budgets.count { run in run.percent.firstIndex { $0 >= limit }.map { $0 >= run.before } ?? false }
        case .newRecurring: recurring.count { $0 >= limit }
        case .priceRise: rises.count { $0 >= limit }
        }
    }

    /// The whole-number limit from `steps` that would have fired closest to `target` times, without going over.
    /// Starts an alert somewhere useful for this person.
    public func suggested(_ kind: LedgerAlertKind, steps: [Decimal], target: Int = 3) -> Decimal? {
        let options = steps.filter { $0 > 0 }.map { ($0, count(kind, limit: $0)) }.filter { $0.1 <= target }
        guard let most = options.map(\.1).max(), most > 0 else { return nil }
        let best = options.filter { $0.1 == most }.map(\.0)
        return kind == .lowBalance ? best.max() : best.min()
    }
}

extension LedgerAlerts {
    /// `balances` holds each cash account's closing balance for the last `historyDays` days, oldest first.
    public func history(balances: [[BalancePoint]]) -> AlertHistory {
        let today = calendar.startOfDay(for: through)
        let start = day(-(Self.historyDays - 1), from: today)
        var history = AlertHistory()
        history.charges = purchases(from: start).filter { !isQuiet($0) }.map(\.amount)
        history.balances = balances.map { $0.map(\.amount) }
        history.budgets = budgetRuns(from: start, through: today)
        (history.recurring, history.rises) = schedules(from: start)
        return history
    }

    /// Today's budgets against each month the 90 days touch.
    private func budgetRuns(from start: Date, through today: Date) -> [AlertHistory.BudgetRun] {
        var runs: [AlertHistory.BudgetRun] = []
        for budget in budgets where budget.limit > 0 {
            var month = calendar.dateInterval(of: .month, for: start)
            while let current = month, current.start <= today {
                let end = min(today, day(-1, from: current.end))
                let rows = analytics.budgetActivity(category: budget.category, month: current.start, through: min(through, current.end.addingTimeInterval(-1))).rows
                let byDay = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.date) }.mapValues { $0.reduce(Decimal.zero) { $0 - $1.amount } }
                var date = current.start, spent = Decimal.zero, most = Decimal.zero, percent: [Decimal] = [], before = 0
                while date <= end {
                    spent += byDay[date] ?? 0
                    most = max(most, spent * 100 / budget.limit)
                    percent.append(most)
                    if date < start { before += 1 }
                    date = day(1, from: date)
                }
                runs.append(.init(percent: percent, before: before))
                month = calendar.dateInterval(of: .month, for: current.end)
            }
        }
        return runs
    }

    /// Replays each merchant's charges through the same detection the live look uses.
    private func schedules(from start: Date) -> (new: [Decimal], rises: [Decimal]) {
        let hidden = Set(analytics.recurring(asOf: through).map(\.id)).subtracting(recurring.map(\.id))
        let rows = analytics.snapshot.transactions.filter { !$0.isPending && $0.amount < 0 && $0.date <= through && $0.contributesToEarningsOrSpending }
        let groups = Dictionary(grouping: rows) { Series(accountID: $0.accountID, merchantKey: $0.merchantMatchKey) }
        let accounts = Dictionary(analytics.snapshot.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var new: [Decimal] = [], rises: [Decimal] = []
        for (series, unsorted) in groups where unsorted.count >= 2 {
            guard var account = accounts[series.accountID], account.currency.uppercased() == analytics.currency,
                  unsorted.contains(where: { $0.date >= start }) else { continue }
            let charges = unsorted.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            var known = false
            for (index, charge) in charges.enumerated() where index > 0 {
                let counted = charge.date >= start
                // Before the 90 days, only whether it already repeated matters.
                guard counted || index == charges.count - 1 || charges[index + 1].date >= start else { continue }
                account.asOf = charge.date
                let replay = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account], transactions: Array(charges[max(0, index - 3)...index])),
                                             currency: analytics.currency, calendar: calendar)
                guard let payment = replay.recurring(asOf: charge.date).first, !hidden.contains(payment.id) else { continue }
                if counted {
                    if !known { new.append(payment.amount) }
                    else if let rise = Self.rise(payment) { rises.append(rise) }
                }
                known = true
            }
        }
        return (new.sorted(by: >), rises.sorted(by: >))
    }
}
