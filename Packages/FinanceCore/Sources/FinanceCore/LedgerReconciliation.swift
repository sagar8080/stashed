import Foundation

/// Exact internal checks for one report. An incomplete statement history may be
/// internally consistent. Use FinancialReport.partial to check evidence coverage.
public struct LedgerReconciliation: Sendable, Equatable {
    public struct Mismatch: Sendable, Equatable {
        public let accountID: String
        public let from: Date
        public let to: Date
        /// Reported close minus opening close and the signed postings between them.
        public let difference: Decimal
    }

    public let currency: String
    /// Journal account legs minus the visible activity reported by the cash flow.
    public let postingDifference: Decimal
    /// Activity minus signed earnings, spending, transfers, valuations and unresolved entries.
    public let flowDifference: Decimal
    public let unbalancedEventCount: Int
    public let invalidAmountCount: Int
    public let invalidCurrencyCount: Int
    public let invalidRecordCount: Int
    public let balanceMismatches: [Mismatch]
    /// Keep discrepancies on different accounts or statement dates from cancelling out.
    public let unexplainedMagnitude: Decimal

    public var isConsistent: Bool {
        postingDifference == 0 && flowDifference == 0 && unbalancedEventCount == 0 &&
            invalidAmountCount == 0 && invalidCurrencyCount == 0 && invalidRecordCount == 0 &&
            balanceMismatches.isEmpty
    }

    init(scope: ReportScope, flow: MonthlyCashFlow, balances: BalanceComparison, accountPostings: Decimal,
         unbalanced: Int, issues: [LedgerInputIssue]) {
        currency = scope.currency
        postingDifference = accountPostings - flow.netActivity
        flowDifference = flow.netActivity - flow.netIncome + flow.netSpending - flow.netTransfers -
            flow.excluded.reduce(0) { $0 + $1.amount }
        unbalancedEventCount = unbalanced
        var amounts = 0, currencies = 0, records = 0
        let priorCloses = balances.accounts.reduce(into: [String: Date]()) { dates, account in
            guard let start = scope.start, let anchor = account.first ?? account.last, anchor.date < start else { return }
            dates[account.id] = anchor.date
        }
        for issue in issues where scope.accountIDs?.contains(issue.accountID) != false {
            // A source without a reliable unit cannot be silently attributed to USD
            // or another selected currency. Surface its count, never add its value.
            guard issue.currency == nil || issue.currency == scope.currency else { continue }
            if let date = issue.date {
                guard date <= scope.cutoff && date < scope.end else { continue }
                if issue.isBalance {
                    if let previous = priorCloses[issue.accountID], date < previous { continue }
                } else if !scope.includes(date) {
                    // A mid-month statement can contain earlier activity.
                    guard let previous = priorCloses[issue.accountID],
                          scope.calendar.startOfDay(for: date) > scope.calendar.startOfDay(for: previous) else { continue }
                }
            }
            switch issue.kind {
            case .amount: amounts += 1
            case .currency: currencies += 1
            case .record: records += 1
            }
        }
        invalidAmountCount = amounts
        invalidCurrencyCount = CurrencyPrecision.isValid(scope.currency) ? currencies : max(currencies, 1)
        invalidRecordCount = records
        var discrepancies = [Mismatch]()
        for account in balances.accounts {
            for gap in account.imbalances {
                discrepancies.append(Mismatch(accountID: account.id, from: gap.from, to: gap.to, difference: gap.difference))
            }
            // Never count both an interval and its aggregate. An aggregate alone
            // still identifies a difference if no finer interval is available.
            if account.imbalances.isEmpty, let difference = account.difference, difference != 0,
               let first = account.first, let last = account.last {
                discrepancies.append(Mismatch(accountID: account.id, from: first.date, to: last.date, difference: difference))
            }
        }
        balanceMismatches = discrepancies
        unexplainedMagnitude = discrepancies.reduce(0) { $0 + abs($1.difference) }
    }
}

/// Retain only the metadata needed to report unusable evidence in its own scope.
struct LedgerInputIssue: Sendable {
    enum Kind: Sendable { case currency, amount, record }
    let kind: Kind
    let accountID: String
    let currency: String?
    let date: Date?
    let isBalance: Bool

    init(_ kind: Kind, _ accountID: String, _ currency: String? = nil, date: Date? = nil, isBalance: Bool = false) {
        self.kind = kind
        self.accountID = accountID
        self.currency = currency?.uppercased()
        self.date = date.flatMap { $0.timeIntervalSinceReferenceDate.isFinite ? $0 : nil }
        self.isBalance = isBalance
    }
}
