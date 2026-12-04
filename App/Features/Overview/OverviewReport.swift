import FinanceCore
import Foundation

/// Work on one immutable ledger revision so both charts and the evidence behind them agree.
struct OverviewReport: Sendable {
    let months: [BalanceBridgeMonth]
    let cashFlows: [Date: MonthlyCashFlow]
    let entries: [Date: [LedgerTransaction]]
    let accounts: [FinancialAccount]
    let accountNames: [String: String]
    /// While the last month in the report is still running, the month before it cut at the same
    /// day, so a half-month is compared with a half-month rather than a whole one.
    let priorToDate: PriorToDate?

    struct PriorToDate: Sendable {
        let month: Date
        let flow: MonthlyCashFlow
        let start: Date
        let through: Date
    }

    init(snapshot: LedgerSnapshot, currency: String, ending date: Date, calendar: Calendar) {
        let engine = LedgerAnalytics(snapshot: snapshot, currency: currency, calendar: calendar)
        months = engine.balanceBridge(ending: date)
        accounts = snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }
        accountNames = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let ids = Set(accounts.map(\.id))
        var dates = months.map(\.date)
        if let first = dates.first, let previous = calendar.date(byAdding: .month, value: -1, to: first) {
            dates.insert(previous, at: 0)
        }
        cashFlows = Dictionary(uniqueKeysWithValues: dates.map { ($0, engine.cashFlow(containing: $0, through: date)) })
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
        let rows = snapshot.transactions.filter { ids.contains($0.accountID) && $0.date >= first && $0.date <= date }
        entries = Dictionary(grouping: rows) { calendar.dateInterval(of: .month, for: $0.date)!.start }
            .mapValues { $0.sorted { lhs, rhs in
                if lhs.date != rhs.date { return lhs.date > rhs.date }
                if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
                return lhs.id < rhs.id
            }}
    }
}

enum OverviewLedgerScope: Equatable {
    case month, flow, day(Date)

    func entries(in report: OverviewReport, month: BalanceBridgeMonth, selectedFlow: String) -> [LedgerTransaction] {
        switch self {
        case .month: return report.entries[month.date] ?? []
        case .flow:
            guard let flow = report.cashFlows[month.date] else { return [] }
            return ["Saved", "Drawdown"].contains(selectedFlow) ? flow.transactions : flow.transactions(for: selectedFlow)
        case .day(let date):
            return month.days.first { $0.date == date }?.transactions ?? []
        }
    }
}
