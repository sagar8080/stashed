import Foundation

extension Date {
    /// Inclusive cutoff corresponding to the half-open interval ending here.
    /// Subtracting a millisecond can omit valid postings with finer timestamps.
    public var previousLedgerInstant: Date {
        Date(timeIntervalSinceReferenceDate: timeIntervalSinceReferenceDate.nextDown)
    }
}

public struct ReportScope: Sendable, Hashable {
    public let revision: UInt64
    public let currency: String
    public let accountIDs: Set<String>?
    public let calendar: Calendar
    public let start: Date?
    public let end: Date
    public let cutoff: Date

    public init(currency: String, through cutoff: Date, interval: DateInterval? = nil, accountIDs: Set<String>? = nil,
                calendar: Calendar = .current, revision: UInt64 = 0) {
        self.currency = currency.uppercased()
        self.accountIDs = accountIDs
        self.calendar = calendar
        self.start = interval?.start
        self.end = interval?.end ?? .distantFuture
        self.cutoff = cutoff
        self.revision = revision
    }
    func includes(_ day: Date) -> Bool { day >= (start ?? .distantPast) && day < end && day <= cutoff }
}

public struct FinancialReport: Sendable {
    public let scope: ReportScope
    public let flow: MonthlyCashFlow
    public let balances: BalanceComparison
    public let reconciliation: LedgerReconciliation
    public let unresolved: [LedgerTransaction]
    public let missingPeers: [LedgerTransaction]
    /// Counts describe the visible period, without changing any transfer decisions.
    public let withoutOpposite: Int
    public let transferSuggestions: Int
    public let gaps: [StatementInterval]
    public var uncovered: Set<String> { Set(gaps.map(\.accountID)) }
    /// One route per movement, assigned to its departure day when both sides are known.
    public let routes: [JournalEvent]
    public let grossMovement: Decimal
    public let inTransit: Decimal
    public let cashChange: Decimal
    public let invalidCount: Int

    public var partial: Bool {
        !reconciliation.isConsistent || !uncovered.isEmpty || !unresolved.isEmpty || !missingPeers.isEmpty || invalidCount > 0 ||
        balances.accounts.isEmpty || !balances.outside.isEmpty || balances.hiddenCount > 0 ||
        balances.mismatchCount > 0 || balances.uncheckedCount > 0
    }
    public var netSavings: Decimal? { partial ? nil : flow.netSavings }
}

extension EconomicLedger {
    public func report(_ scope: ReportScope) -> FinancialReport {
        var snapshot = presented.snapshot
        snapshot.accounts.removeAll { $0.currency.uppercased() != scope.currency || scope.accountIDs?.contains($0.id) == false }
        let ids = Set(snapshot.accounts.map(\.id))
        let cash = Set(snapshot.accounts.filter { $0.kind == .checking || $0.kind == .savings }.map(\.id))
        let analytics = LedgerAnalytics(snapshot: snapshot, currency: scope.currency, calendar: scope.calendar)
        // The cash flow uses a half-open interval. Compare the same instants when
        // checking closes, including a report in the last fraction of a millisecond.
        let until = min(scope.cutoff, scope.end.previousLedgerInstant)
        let balances = analytics.balanceComparison(from: scope.start, through: until, hidden: presented.hidden)
        var visible = [LedgerTransaction](), missing = [LedgerTransaction](), unresolved = [LedgerTransaction]()
        var routes = [JournalEvent]()
        var gross: Decimal = 0, transit: Decimal = 0, cashChange: Decimal = 0
        var accountPostings: Decimal = 0, unbalanced = 0
        for event in events where event.observed.contains(where: { ids.contains($0.accountID) }) {
            if event.resolution == .paired {
                // Use departure for the complete route. A single-account report
                // recognizes the transfer on that account's own posting date.
                if let leg = event.observed.first(where: { ids.contains($0.accountID) }), scope.includes(leg.date) {
                    gross += abs(leg.amount)
                    routes.append(event)
                }
                if event.observed.allSatisfy({ ids.contains($0.accountID) }) {
                    for row in event.observed where row.date <= until { transit -= row.amount }
                }
            }
            var included = false
            for row in event.observed where ids.contains(row.accountID) && scope.includes(row.date) {
                included = true
                visible.append(row)
                if cash.contains(row.accountID) { cashChange += row.amount }
                if event.resolution == .missingPeer { missing.append(row); gross += abs(row.amount); routes.append(event) }
                if event.resolution == .unresolved { unresolved.append(row) }
            }
            if included {
                if !event.balances || event.postings.contains(where: { $0.currency != scope.currency }) { unbalanced += 1 }
                for leg in event.postings where scope.includes(leg.date) {
                    if case let .account(id) = leg.role, ids.contains(id) { accountPostings += leg.amount }
                }
            }
        }
        let missingKeys = Set(missing.map(TransactionKey.init))
        let suggestions = missingKeys.isEmpty ? 0 : presented.suggestedTransfers.count {
            missingKeys.contains($0.outflow) || missingKeys.contains($0.inflow)
        }
        let absent = Self.noOpposite(for: missing, in: visible, calendar: scope.calendar)
        let intervals = evidence.intervals.filter { ids.contains($0.accountID) }
        let lower = [intervals.map(\.firstDay).min(), visible.map(\.date).min()].compactMap { $0 }.min()
        let gaps = analytics.missingStatements(from: scope.start ?? lower ?? until, through: until)
        let flow = MonthlyCashFlow(rows: visible, currency: scope.currency)
        let reconciliation = LedgerReconciliation(scope: scope, flow: flow, balances: balances,
            accountPostings: accountPostings, unbalanced: unbalanced, issues: inputIssues)
        return FinancialReport(scope: scope, flow: flow,
            balances: balances, reconciliation: reconciliation, unresolved: unresolved, missingPeers: missing, withoutOpposite: absent,
            transferSuggestions: suggestions, gaps: gaps,
            routes: routes, grossMovement: gross, inTransit: transit, cashChange: cashChange,
            invalidCount: Set(invalidPostings.compactMap { posting in
                ids.contains(posting.key.accountID) && scope.includes(posting.date) ? posting.key : nil
            }).count)
    }

    /// Distinguish missing data from pairs that need stronger evidence.
    /// Exact opposite signs and matched dates alone never establish a transfer.
    private static func noOpposite(for missing: [LedgerTransaction], in visible: [LedgerTransaction], calendar: Calendar) -> Int {
        guard !missing.isEmpty else { return 0 }
        let searched = Set(missing.map { -$0.amount })
        var accounts = [Decimal: [Date: Set<String>]]()
        for row in visible where searched.contains(row.amount) {
            let day = calendar.startOfDay(for: row.date)
            accounts[row.amount, default: [:]][day, default: []].insert(row.accountID)
        }
        let days = TransferMatcher.postingDays
        return missing.count { row in
            guard let amounts = accounts[-row.amount] else { return true }
            let day = calendar.startOfDay(for: row.date)
            for offset in -days...days {
                guard let date = calendar.date(byAdding: .day, value: offset, to: day),
                      let ids = amounts[calendar.startOfDay(for: date)] else { continue }
                if ids.count > 1 || !ids.contains(row.accountID) { return false }
            }
            return true
        }
    }
}
