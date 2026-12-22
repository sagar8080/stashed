import FinanceCore
import Foundation

/// Work on one immutable ledger revision so both charts and the evidence behind them agree.
struct OverviewReport: Sendable {
    let financial: [Date: FinancialReport]
    let allEntries: [LedgerTransaction]
    /// All Time cash flow over the months that record both income and spending.
    let lifetime: MonthlyCashFlow?
    /// Months left out of `lifetime`, and whether any month could be used.
    let lifetimeMonths: (used: [Date], leftOut: Int)?
    let cash: CashCoverage
    let balanceHistory: [BalancePoint]
    let trend: [HistoryMonth]
    let months: [BalanceBridgeMonth]
    let comparisons: [Date: BalanceComparison]
    let transferDetails: [Date: TransferBreakdown]
    let cashFlows: [Date: MonthlyCashFlow]
    let incomeDetails: [Date: IncomeDetails]

    /// Keep signed corrections separate and make the remaining credits inspectable.
    /// Never infer a paycheck from the posting date, frequency or amount.
    struct IncomeDetails: Sendable {
        enum Group: String, CaseIterable, Sendable {
            case pay = "Paychecks"
            case other = "Other income"
            case adjustments = "Income corrections"
            case possiblePay = "Possible paychecks"
            case unresolved = "Unresolved credits"
            case transfers = "Transfers and payments"
            case refunds = "Spending credits"

            var included: Bool { self == .pay || self == .other || self == .adjustments }
        }
        struct Line: Identifiable, Sendable {
            let id: Group
            let rows: [LedgerTransaction]
            let amount: Decimal
        }
        let lines: [Line]
        let deposits: Int

        init(_ flow: MonthlyCashFlow) {
            var groups = [Group: [LedgerTransaction]]()
            var sources = Set<FinanceCore.TransactionKey>()
            for row in flow.postings where row.amount != 0 {
                let group: Group
                if row.contributesToEarningsOrSpending && CashTotals.isIncome(row) {
                    if row.amount > 0 {
                        sources.insert(row.ledgerKey)
                        group = SpendingCategory.isPaycheck(row.category) ? .pay : .other
                    } else { group = .adjustments }
                } else {
                    guard row.amount > 0 else { continue }
                    if row.isMovement { group = .transfers }
                    else if row.contributesToEarningsOrSpending { group = .refunds }
                    else if row.economicKind == .unresolved &&
                        (SpendingCategory.isPaycheck(row.category) ||
                         MerchantCategorizer.category(merchant: row.merchant, amount: row.amount) == "Paycheck") {
                        group = .possiblePay
                    } else { group = .unresolved }
                }
                groups[group, default: []].append(row)
            }
            deposits = sources.count
            lines = Group.allCases.compactMap { group in
                guard let rows = groups[group] else { return nil }
                return Line(id: group, rows: rows, amount: rows.reduce(0) { $0 + $1.amount })
            }
        }
    }
    let entries: [Date: [LedgerTransaction]]
    let accounts: [FinancialAccount]
    let accountNames: [String: String]
    /// While the last month in the report is still running, the month before it cut at the same
    /// day, so a half-month is compared with a half-month rather than a whole one.
    let priorToDate: PriorToDate?
    /// The first day the ledger has an entry for, so a first month that starts part-way is not read as whole.
    let firstRecord: Date?

    struct PriorToDate: Sendable {
        let month: Date
        let flow: MonthlyCashFlow
        let start: Date
        let through: Date
    }

    /// `covered` is the last moment the ledger has entries for. Flows and their comparisons stop there;
    /// balances run to `ending`, since a balance can be newer than the last entry.
    init(snapshot: LedgerSnapshot, currency: String, ending end: Date, covered: Date? = nil, calendar: Calendar,
         allTime: Bool = false, hidden: [LedgerTransaction] = [], journal: EconomicLedger? = nil, revision: UInt64 = 0,
         raw: LedgerSnapshot? = nil, connectedSince: [String: Date] = [:]) {
        let engine = LedgerAnalytics(snapshot: snapshot, currency: currency, calendar: calendar)
        months = engine.balanceBridge(ending: end, months: allTime ? 1 : 6)
        var reports = [Date: FinancialReport]()
        comparisons = Dictionary(uniqueKeysWithValues: months.map { period in
            let boundary = calendar.dateInterval(of: .month, for: period.date)!.end
            let cutoff = min(end, boundary.previousLedgerInstant)
            if let journal {
                let interval = allTime ? nil : calendar.dateInterval(of: .month, for: period.date)
                let scope = ReportScope(currency: currency, through: cutoff, interval: interval, calendar: calendar, revision: revision)
                let report = journal.report(scope)
                reports[period.date] = report
                return (period.date, report.balances)
            }
            return (period.date, engine.balanceComparison(from: allTime ? nil : period.date, through: cutoff, hidden: hidden))
        })
        financial = reports
        // Only within the month under way: records that stopped in an earlier month leave this one empty.
        let date = covered.flatMap { calendar.isDate($0, equalTo: end, toGranularity: .month) ? min($0, end) : nil } ?? end
        cash = engine.cashCoverage(through: end)
        accounts = snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }
        accountNames = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let ids = Set(accounts.map(\.id))
        if allTime {
            var source = raw ?? snapshot
            source.accounts = source.accounts.filter { ids.contains($0.id) }
            let balances = BalanceJourney(snapshot: source, currency: currency, through: end,
                                          connectedSince: connectedSince, calendar: calendar)
            let archive = engine.history(through: end, journey: balances)
            let latest = archive.observedMonths.last ?? end
            let earliest = archive.observedMonths.first ?? latest
            let length = 1 + (calendar.dateComponents([.month], from: earliest, to: latest).month ?? 0)
            trend = archive.months(ending: latest, count: min(60, max(1, length)))
        } else {
            trend = []
        }
        if allTime {
            let whole = reports.values.first?.flow ?? engine.cashFlow(through: end)
            let active = Set(whole.transactions.compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
            let used = (cash.comparable ?? active).intersection(active)
            let flow = used.isEmpty || used == active ? whole : whole.limited(to: used, calendar: calendar)
            lifetimeMonths = (used.sorted(), active.subtracting(used).count)
            incomeDetails = [:]
            lifetime = flow
            let breakdown = TransferBreakdown(flow: flow, accounts: accountNames)
            transferDetails = Dictionary(uniqueKeysWithValues: months.map { ($0.date, breakdown) })
            allEntries = snapshot.transactions.filter { ids.contains($0.accountID) && $0.date <= end }.sorted(by: Self.newest)
            firstRecord = whole.postings.last?.date
            // One point per month with a report. Carry forward a known balance only after
            // every account has reported. A gap in reporting never creates a zero balance.
            let reports = Dictionary(grouping: snapshot.balances.filter { ids.contains($0.accountID) }, by: \.accountID)
            var observations: [Date: [AccountBalance]] = [:]
            for account in accounts {
                for (month, report) in account.monthlyBalances(in: reports[account.id] ?? [], through: end, calendar: calendar) {
                    observations[month, default: []].append(report)
                }
            }
            var latest: [String: Decimal] = [:]
            balanceHistory = observations.keys.sorted().compactMap { month in
                for report in observations[month] ?? [] { latest[report.accountID] = report.amount }
                guard latest.count == ids.count else { return nil }
                return BalancePoint(date: month, amount: latest.values.reduce(0, +))
            }
            cashFlows = [:]
            entries = [:]
            priorToDate = nil
            return
        }
        lifetime = nil
        lifetimeMonths = nil
        allEntries = []
        balanceHistory = []
        var dates = months.map(\.date)
        if let first = dates.first, let previous = calendar.date(byAdding: .month, value: -1, to: first) {
            dates.insert(previous, at: 0)
        }
        cashFlows = Dictionary(uniqueKeysWithValues: dates.map { ($0, reports[$0]?.flow ?? engine.cashFlow(containing: $0, through: date)) })
        incomeDetails = cashFlows.mapValues(IncomeDetails.init)
        let names = accountNames
        transferDetails = cashFlows.mapValues { TransferBreakdown(flow: $0, accounts: names) }
        // On the month's last day the comparison is the whole month before, so a 31st is never dropped.
        let lastDay = calendar.dateInterval(of: .month, for: date).flatMap { calendar.date(byAdding: .day, value: -1, to: $0.end) }
        if let running = calendar.dateInterval(of: .month, for: date), date < running.end.addingTimeInterval(-1),
           let lastDay, !calendar.isDate(date, inSameDayAs: lastDay),
           let sameDay = calendar.date(byAdding: .month, value: -1, to: date),
           let before = calendar.dateInterval(of: .month, for: sameDay) {
            priorToDate = PriorToDate(month: running.start, flow: engine.cashFlow(containing: sameDay, through: sameDay),
                                      start: before.start, through: sameDay)
        } else {
            priorToDate = nil
        }
        let first = months.first?.date ?? date
        firstRecord = snapshot.transactions.lazy.filter { ids.contains($0.accountID) && !$0.isPending && $0.contributesToEarningsOrSpending && $0.date <= date }.map(\.date).min()
        let rows = snapshot.transactions.filter { ids.contains($0.accountID) && $0.date >= first && $0.date <= end }
        entries = Dictionary(grouping: rows) { calendar.dateInterval(of: .month, for: $0.date)!.start }
            .mapValues { $0.sorted(by: Self.newest) }
    }

    private static func newest(_ lhs: LedgerTransaction, _ rhs: LedgerTransaction) -> Bool {
        if lhs.date != rhs.date { return lhs.date > rhs.date }
        if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
        return lhs.id < rhs.id
    }
}

enum OverviewLedgerScope: Equatable {
    case transfer(TransferBreakdown.Group.ID)
    case excluded, excludedIn, excludedOut, unmatched, route(TransactionKey)
    case month, flow(CashFlowBranch, CashFlowMerchant?), day(Date), account(String), outside, earlier

    func entries(in report: OverviewReport, month: BalanceBridgeMonth) -> [LedgerTransaction] {
        switch self {
        case .excluded, .excludedIn, .excludedOut:
            let excluded = report.financial[month.date]?.flow.excluded ?? []
            if self == .excludedIn { return excluded.filter { $0.amount > 0 } }
            if self == .excludedOut { return excluded.filter { $0.amount < 0 } }
            return excluded
        case .unmatched: return report.financial[month.date]?.missingPeers ?? []
        case .route(let key): return report.financial[month.date]?.routes.first { $0.id == key }?.observed ?? []
        case .month: return report.lifetime != nil ? report.allEntries : report.entries[month.date] ?? []
        case .flow(let branch, let merchant):
            guard let flow = report.lifetime ?? report.cashFlows[month.date] else { return [] }
            let rows = branch == .saved || branch == .drawdown ? flow.transactions : flow.transactions(for: branch)
            guard let merchant else { return rows }
            return rows.filter { MerchantName.key($0.merchant) == merchant.id }
        case .transfer(let id):
            return report.transferDetails[month.date]?.group(id)?.rows ?? []
        case .earlier: return report.comparisons[month.date]?.earlier ?? []
        case .outside: return report.comparisons[month.date]?.outside ?? []
        case .account(let id):
            let flow = report.lifetime ?? report.cashFlows[month.date]
            return flow?.postings.filter { $0.accountID == id } ?? []
        case .day(let date):
            return month.days.first { $0.date == date }?.transactions ?? []
        }
    }
}
