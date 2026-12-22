import Foundation

/// Account-level performance. Only external capital changes belong in flows.
/// Returns are estimates, never ledger postings. Deposits are end-of-day.
public struct InvestmentPeriod: Identifiable, Sendable {
    public var id: Date { end.date }
    public let start, end: AccountBalance
    public let flows: [LedgerTransaction]
    public let unresolved: Bool
    public var capital: Decimal { flows.reduce(0) { $0 + $1.amount } }
    public var change: Decimal { end.amount - start.amount }
    public var earnings: Decimal? { unresolved ? nil : change - capital }

    public func returnRate(calendar: Calendar) -> Decimal? {
        func days(_ a: Date, _ b: Date) -> Int {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
        }
        let duration = days(start.date, end.date)
        guard duration > 0, start.amount > 0, end.amount >= 0, let earnings else { return nil }
        var weighted = start.amount
        for flow in flows {
            let remaining = days(flow.date, end.date)
            guard remaining >= 0, remaining < duration else { return nil }
            weighted += flow.amount * Decimal(remaining) / Decimal(duration)
        }
        return weighted > 0 ? earnings / weighted : nil
    }
}

extension LedgerAnalytics {
    /// Missing reports stay absent. Show the exact timespan even across a skipped month.
    public func investmentHistory(through end: Date) -> [String:[InvestmentPeriod]] {
        let balances = Dictionary(grouping: snapshot.balances, by: \.accountID)
        let entries = Dictionary(grouping: posted, by: \.accountID)
        var periods = [String:[InvestmentPeriod]]()
        for account in accounts where account.kind == .investment {
            let reports = account.monthlyBalances(in: balances[account.id] ?? [], through: end, calendar: calendar)
                .values.sorted { $0.date < $1.date }
            let rows = (entries[account.id] ?? []).sorted { $0.date < $1.date }
            var cursor = 0
            for (start, finish) in zip(reports, reports.dropFirst()) {
                var flows = [LedgerTransaction](), unknown = false
                while rows.indices.contains(cursor), rows[cursor].date <= finish.date {
                    let row = rows[cursor]
                    cursor += 1
                    guard row.date > start.date else { continue }
                    if row.economicKind == .unresolved { unknown = true }
                    else if row.isMovement { flows.append(row) }
                }
                periods[account.id, default: []].append(InvestmentPeriod(start: start, end: finish, flows: flows, unresolved: unknown))
            }
        }
        return periods
    }
}
