import Foundation

/// Which months have records of income, so spending without pay never reads as a deficit.
///
/// Pay lands in some accounts and not others. An account that only earns interest doesn't show
/// where pay goes, so it can't vouch for a month. Without any account that received pay, every
/// account that can hold money counts. A scope of only cards and loans has nothing to judge by,
/// and its months are left as recorded.
public struct CashCoverage: Sendable {
    private let calendar: Calendar
    private let applies: Bool
    private let income: Set<Date>
    /// Months from the first with both income and spending records to the last, leaving out months
    /// without income records. Empty when no month has both. Nil when the scope can't be judged.
    public let comparable: Set<Date>?

    init(_ analytics: LedgerAnalytics, through cutoff: Date) {
        let cal = analytics.calendar
        calendar = cal
        func month(_ date: Date) -> Date { cal.dateInterval(of: .month, for: date)?.start ?? date }
        let holding = analytics.accounts.filter { $0.kind != .credit && $0.kind != .loan && !$0.isProperty }
        applies = !holding.isEmpty
        let rows = analytics.posted.filter { $0.date <= cutoff }
        let paid = Set(rows.filter {
            $0.amount > 0 && $0.contributesToEarningsOrSpending && CashTotals.isIncome($0) && Self.isPay($0.category)
        }.map(\.accountID))
        let sources = holding.contains { paid.contains($0.id) } ? holding.filter { paid.contains($0.id) } : holding
        let ids = Set(sources.map(\.id))

        var recorded = Set<Date>()
        var last = [String: Date]()
        for row in rows where ids.contains(row.accountID) {
            let start = month(row.date)
            recorded.insert(start)
            last[row.accountID] = max(last[row.accountID] ?? start, start)
        }
        for span in analytics.snapshot.statementIntervals ?? [] where ids.contains(span.accountID) && span.firstDay <= span.lastDay {
            var start = month(span.firstDay)
            let end = month(min(span.lastDay, cutoff))
            while start <= end {
                recorded.insert(start)
                last[span.accountID] = max(last[span.accountID] ?? start, start)
                guard let next = cal.date(byAdding: .month, value: 1, to: start), next > start else { break }
                start = next
            }
        }
        // Early in a month pay hasn't arrived. A balance reported this month shows the account is up to date.
        for account in sources {
            guard let latest = last[account.id], account.asOf <= cutoff,
                  let next = cal.date(byAdding: .month, value: 1, to: latest), month(account.asOf) == month(next) else { continue }
            recorded.insert(month(next))
        }
        income = recorded

        guard applies else { comparable = nil; return }
        // A refund is a spending record too, and a card statement vouches for a month without purchases.
        var spending = rows.filter { $0.amount != 0 && $0.contributesToEarningsOrSpending && !CashTotals.isIncome($0) }.map { month($0.date) }
        let cards = Set(analytics.accounts.filter { $0.kind == .credit }.map(\.id))
        for span in analytics.snapshot.statementIntervals ?? [] where cards.contains(span.accountID) && span.firstDay <= span.lastDay && span.firstDay <= cutoff {
            spending += [month(span.firstDay), month(min(span.lastDay, cutoff))]
        }
        guard let first = spending.min(), let end = spending.max() else { comparable = recorded; return }
        comparable = recorded.filter { $0 >= first && $0 <= end }
    }

    /// False when none of the accounts that receive income has a record in this month.
    public func recordsIncome(in date: Date) -> Bool {
        guard applies else { return true }
        return income.contains(calendar.dateInterval(of: .month, for: date)?.start ?? date)
    }

    private static func isPay(_ category: String) -> Bool {
        let key = SpendingCategory.key(category)
        return SpendingCategory.isDeclaredIncome(category) && !key.contains("interest") && !key.contains("dividend") && !key.contains("investment")
    }
}

extension LedgerAnalytics {
    public func cashCoverage(through cutoff: Date) -> CashCoverage { CashCoverage(self, through: cutoff) }
}

extension MonthlyCashFlow {
    /// The same statement over only the months that hold both income and spending.
    public func limited(to months: Set<Date>, calendar: Calendar) -> MonthlyCashFlow {
        MonthlyCashFlow(rows: postings.filter { row in
            calendar.dateInterval(of: .month, for: row.date).map { months.contains($0.start) } ?? false
        }, currency: currency)
    }
}

/// What the ledger holds for one account in one month.
public enum AccountMonthRecord: Equatable, Sendable {
    /// Posted entries, and whether a statement covers every day of the month.
    case entries(Int, wholeMonth: Bool)
    /// A statement covers the month and shows nothing happened.
    case quiet
    case balanceOnly
    case missing

    public var hasActivityRecord: Bool {
        switch self {
        case .entries, .quiet: true
        case .balanceOnly, .missing: false
        }
    }
}

/// One account's records, month by month.
public struct AccountCoverage: Identifiable, Sendable, Equatable {
    public let id: String
    fileprivate let records: [Date: AccountMonthRecord]
    /// The first month with any record. Earlier months may be before the account opened.
    public let start: Date?

    public func record(in month: Date) -> AccountMonthRecord { records[month] ?? .missing }
}

extension LedgerAnalytics {
    /// Every account's records by month, so one account's entries never hide another's gap.
    public func accountCoverage(through cutoff: Date) -> [AccountCoverage] {
        func month(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
        var counts = [String: [Date: Int]]()
        for row in posted where row.date <= cutoff { counts[row.accountID, default: [:]][month(row.date), default: 0] += 1 }
        var balances = [String: Set<Date>]()
        for report in snapshot.balances where report.date <= cutoff { balances[report.accountID, default: []].insert(month(report.date)) }
        let spans = Dictionary(grouping: snapshot.statementIntervals ?? [], by: \.accountID)
        return accounts.map { account in
            var single = snapshot
            single.accounts = [account]
            single.transactions = []
            single.balances = []
            single.statementIntervals = spans[account.id]
            let alone = LedgerAnalytics(snapshot: single, currency: currency, calendar: calendar)
            var months = Set((counts[account.id] ?? [:]).keys).union(balances[account.id] ?? [])
            if account.asOf <= cutoff { months.insert(month(account.asOf)) }
            for span in spans[account.id] ?? [] where span.firstDay <= span.lastDay && span.firstDay <= cutoff {
                var start = month(span.firstDay)
                while start <= min(span.lastDay, cutoff) {
                    months.insert(start)
                    guard let next = calendar.date(byAdding: .month, value: 1, to: start), next > start else { break }
                    start = next
                }
            }
            let records = Dictionary(uniqueKeysWithValues: months.map { date -> (Date, AccountMonthRecord) in
                let end = calendar.dateInterval(of: .month, for: date)?.end ?? date
                let whole = alone.hasStatementCoverage(from: date, through: min(cutoff, end.previousLedgerInstant))
                if let count = counts[account.id]?[date] { return (date, .entries(count, wholeMonth: whole)) }
                if whole { return (date, .quiet) }
                return (date, balances[account.id]?.contains(date) == true || month(account.asOf) == date ? .balanceOnly : .missing)
            })
            return AccountCoverage(id: account.id, records: records, start: months.min())
        }
    }
}
