import Foundation
import FinanceCore
import FinanceIntelligence

struct PulseQuery: Equatable, Sendable {
    let revision: UInt64
    let session: UInt64
    let end: Date
    let currency: String
    let records: PlanningRecords
    let budgets: [BudgetLimit]
    let goals: [SavingsPlan]
    let feeds: [StatementInterval]
    let bankStart: [String: Date]
    let cards: [CardPreference]
    let bills: [RecurringPayment]
    let notBills: Set<String>

    /// - Parameter end: the last moment to report on. Leave it out for today.
    @MainActor init(_ state: AppState, end date: Date? = nil) {
        revision = state.ledgerRevision
        session = state.session
        end = date ?? state.throughToday
        currency = state.currency
        records = state.records
        budgets = state.preferences.budgets.filter { $0.isInCurrency(state.currency) }
        goals = state.preferences.goals.filter { $0.currency.uppercased() == state.currency.uppercased() }
        let coverage = state.plaidCoverage
        bankStart = coverage.historyStart
        var intervals = [StatementInterval]()
        for bank in state.plaid?.banks ?? [] where bank.connected && bank.historyComplete {
            guard let last = bank.lastSync, let receipt = state.plaidReceipts[bank.id],
                  receipt.statusKnown, let success = receipt.bankSuccess else { continue }
            for id in (state.plaidAccountIDs[bank.id] ?? []).sorted() where !coverage.needsAttention.contains(id) {
                guard let first = state.plaidFirstPosting[bank.id]?[id], first <= min(success, last) else { continue }
                intervals.append(StatementInterval(accountID: id, firstDay: first, lastDay: min(success, last)))
            }
        }
        feeds = intervals
        cards = planningCards(state)
        bills = state.activeBills
        notBills = state.reviewDecisions.notBills
    }
}

struct PulsePeriod: Identifiable, Sendable {
    let id: Date
    let days: Int
    let monthDays: Int
    let covered: Bool
    let flow: MonthlyCashFlow
    /// False when no account that receives income has a record this month, so its cash flow is unknown.
    let incomeRecorded: Bool
    var observed: Bool { !flow.transactions.isEmpty }
    var label: String { id.formatted(.dateTime.month(.abbreviated)) }
    func value(_ metric: Int) -> Decimal? {
        guard observed, metric == 1 || incomeRecorded else { return nil }
        return metric == 0 ? flow.netIncome : metric == 1 ? flow.netSpending : flow.netSavings
    }
    var expenses: [LedgerTransaction] { flow.transactions.filter { !CashTotals.isIncome($0) } }
    var rangeLabel: String {
        let year = id.formatted(.dateTime.year())
        return days == monthDays ? "\(label) \(year)" : "\(label) 1–\(days), \(year)"
    }

    func entries(_ metric: Int) -> [LedgerTransaction] {
        switch metric {
        case 0: flow.transactions.filter(CashTotals.isIncome)
        case 1: expenses
        default: flow.transactions
        }
    }

    func comparable(to other: Self, calendarMonths: Bool) -> Bool {
        guard observed, covered, other.observed, other.covered else { return false }
        return calendarMonths ? days == monthDays && other.days == other.monthDays : days == other.days
    }
}

struct PulseCategory: Identifiable, Sendable {
    let id: String
    let name: String
    let amount: Decimal
    let previous: Decimal
    let rows: [LedgerTransaction]
    let priorRows: [LedgerTransaction]
    var delta: Decimal { amount - previous }
    var purchases: [LedgerTransaction] { rows.filter { $0.amount < 0 } }
    var average: Decimal {
        let values = purchases
        return values.isEmpty ? 0 : values.reduce(0) { $0 - $1.amount } / Decimal(values.count)
    }
    var maxCut: Decimal { max(0, min(delta, amount)) }

    static func compare(_ current: MonthlyCashFlow, _ prior: MonthlyCashFlow) -> [Self] {
        func categories(_ flow: MonthlyCashFlow) -> [String: [LedgerTransaction]] {
            Dictionary(grouping: flow.transactions.filter { !CashTotals.isIncome($0) }) {
                SpendingCategory.key(CashTotals.expenseName($0))
            }
        }
        let now = categories(current), before = categories(prior)
        return Set(now.keys).union(before.keys).sorted().map { key in
            let a = now[key] ?? [], b = before[key] ?? []
            let name = (a.first ?? b.first).map(CashTotals.expenseName) ?? key
            return Self(id: key, name: name, amount: a.reduce(0) { $0 - $1.amount },
                        previous: b.reduce(0) { $0 - $1.amount }, rows: a, priorRows: b)
        }.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }
}

struct PulseReport: Sendable {
    let query: PulseQuery
    static let trendLength = 12
    // Keep like-for-like spending comparisons independent of calendar totals.
    let periods: [PulsePeriod]
    let calendarPeriods: [PulsePeriod]
    func trends(sameDays: Bool) -> [PulsePeriod] { sameDays ? periods : calendarPeriods }
    let history: [HistoryMonth]
    let accounts: [FinancialAccount]
    let groups: [PulseCategory]
    let budget: Decimal
    let used: Decimal
    /// What earlier months carried into this month's budgets.
    let carried: Decimal
    /// Whether the budget is the one number for everything that isn't a bill.
    let isFlexible: Bool
    let performance: [String:[InvestmentPeriod]]
    let signals: MoneySignals
    let forecast: CashForecast?
    let transfers: TransferBreakdown
    var now: PulsePeriod { periods[Self.trendLength - 1] }
    var prior: PulsePeriod { periods[Self.trendLength - 2] }
    var comparable: Bool { now.observed && prior.observed && now.covered && prior.covered && now.days == prior.days }
    var currency: String { query.currency }
    var investments: [FinancialAccount] { accounts.filter { $0.kind == .investment } }
    var events: [ForecastEvent] { forecast?.events ?? [] }
    var increases: [PulseCategory] {
        guard comparable else { return [] }
        return groups.filter { $0.maxCut > 0 }.sorted { $0.maxCut > $1.maxCut }
    }
    static func rolling(_ periods: [PulsePeriod], index: Int, metric: Int, calendarMonths: Bool = false) -> Decimal? {
        guard index >= 2, periods.indices.contains(index) else { return nil }
        let window = periods[(index - 2)...index]
        guard window.allSatisfy({ $0.comparable(to: periods[index], calendarMonths: calendarMonths) }) else { return nil }
        let values = window.compactMap { $0.value(metric) }
        return values.count == 3 ? values.reduce(0, +) / 3 : nil
    }

    static func periods(_ analytics: LedgerAnalytics, end: Date, evidence: [SpendingPoint]? = nil,
                        calendarMonths: Bool = false, length: Int = trendLength) -> [PulsePeriod] {
        let samples = evidence ?? analytics.spendingHistory(through: end, feeds: [], samples: 366)
        let covered = Dictionary(samples.map { ($0.id, $0.continuousDays) }, uniquingKeysWith: min)
        let cal = analytics.calendar
        let anchor = cal.dateInterval(of: .month, for: end)?.start ?? end
        let count = cal.component(.day, from: end)
        guard length > 0 else { return [] }
        let cash = analytics.cashCoverage(through: end)
        return ((1 - length)...0).map { offset in
            let date = cal.date(byAdding: .month, value: offset, to: anchor) ?? anchor
            let monthDays = cal.range(of: .day, in: .month, for: date)?.count ?? count
            let n = calendarMonths && offset < 0 ? monthDays : min(count, monthDays)
            let next = cal.date(byAdding: .day, value: n, to: date) ?? end
            let flow = analytics.cashFlow(containing: date, through: min(end, next.previousLedgerInstant))
            let last = cal.startOfDay(for: min(end, next.previousLedgerInstant))
            return PulsePeriod(id: date, days: n, monthDays: monthDays, covered: (covered[last] ?? 0) >= n, flow: flow,
                               incomeRecorded: cash.recordsIncome(in: date))
        }
    }

    /// Use the same account scope as History and Net Worth. Hidden postings still move
    /// the bank balance, but an excluded account must never invalidate other estimates.
    static func history(_ analytics: LedgerAnalytics, original: LedgerSnapshot,
                        through end: Date, bankStart: [String: Date]) -> [HistoryMonth] {
        let ids = Set(analytics.snapshot.accounts.filter {
            $0.currency.uppercased() == analytics.currency.uppercased()
        }.map(\.id))
        var source = original
        source.accounts = original.accounts.filter { ids.contains($0.id) }
        let journey = BalanceJourney(snapshot: source, currency: analytics.currency, through: end,
                                     connectedSince: bankStart, calendar: analytics.calendar)
        let ledger = analytics.history(through: end, journey: journey)
        let start = ledger.observedMonths.first ?? end
        let count = (analytics.calendar.dateComponents([.month], from: start, to: end).month ?? 0) + 1
        return ledger.months(ending: end, count: max(1, count))
    }

    init(query q: PulseQuery, analytics: LedgerAnalytics, original: LedgerSnapshot) throws {
        query = q
        let evidence = analytics.spendingHistory(through: q.end, feeds: q.feeds, samples: 366)
        let periods = Self.periods(analytics, end: q.end, evidence: evidence)
        self.periods = periods
        calendarPeriods = Self.periods(analytics, end: q.end, evidence: evidence, calendarMonths: true)
        groups = PulseCategory.compare(periods[Self.trendLength - 1].flow, periods[Self.trendLength - 2].flow)
        accounts = analytics.reportedAccounts(asOf: q.end)
        transfers = TransferBreakdown(flow: periods[Self.trendLength - 1].flow, accounts: Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) }))
        try Task.checkCancellation()
        history = Self.history(analytics, original: original, through: q.end, bankStart: q.bankStart)
        try Task.checkCancellation()
        let limits = analytics.outerBudgets(q.budgets)
        // Each budget is judged by its month's room, limit and what was carried in. Without category budgets the
        // one number stands in. The two overlap, so they are never added.
        let book = q.records.feature(BudgetBook.self), rule = book.flexible(in: q.currency)
        let standings = try analytics.standings(of: limits, rollovers: book.byBudget, month: q.end, through: q.end, today: q.end)
        isFlexible = limits.isEmpty && rule.limit != nil
        budget = isFlexible ? rule.limit ?? 0 : standings.reduce(0) { $0 + $1.room }
        carried = standings.reduce(0) { $0 + $1.carried }
        used = isFlexible ? analytics.flexibleMonth(q.end, through: q.end, rule: rule, notBills: q.notBills).activity.spent
            : standings.reduce(0) { $0 + $1.activity.spent }
        let context = ForecastContext(analytics: analytics, bills: q.bills, through: q.end, records: q.records)
        performance = analytics.investmentHistory(through: q.end)
        signals = MoneySignals(analytics: analytics, through: q.end, accounts: accounts, programs: q.cards,
                               forecasts: context.cashForecasts, feeds: q.feeds, evidence: Array(evidence.suffix(180)))
        try Task.checkCancellation()
        forecast = context.safeToSpend(goals: q.goals).first.flatMap { context.cashForecast(accountID: $0.accountID, days: 30) }
    }
}

enum PulseProjection {
    // End-of-month deposits. Keep decimal precision until the final display boundary.
    static func value(monthly: Decimal, months: Int, rate: Int, initiallyDiverted: Decimal = 0, diversionMonths: Int = 0) -> Decimal {
        guard months > 0 else { return 0 }
        let factor = Decimal(1) + Decimal(rate) / 1200
        var amount = Decimal.zero
        for index in 0..<months {
            amount = amount * factor + monthly - (index < diversionMonths ? initiallyDiverted : 0)
        }
        return amount
    }
    // Build the curve in one pass, using the same deposit timing and precision as value().
    static func annualValues(monthly: Decimal, years: Int, rate: Int) -> [Decimal] {
        guard years > 0 else { return [0] }
        let factor = Decimal(1) + Decimal(rate) / 1200
        var balance = Decimal.zero
        var path = [balance]
        for _ in 0..<years {
            for _ in 0..<12 { balance = balance * factor + monthly }
            path.append(balance)
        }
        return path
    }

    static func months(_ goal: SavingsPlan, extra: Decimal) -> Int? {
        let needed = goal.target - goal.saved, deposit = goal.monthly + extra
        if needed <= 0 { return 0 }
        guard deposit > 0 else { return nil }
        var raw = needed / deposit, rounded = Decimal.zero
        NSDecimalRound(&rounded, &raw, 0, .up)
        return rounded <= 12000 ? NSDecimalNumber(decimal: rounded).intValue : nil
    }
}
