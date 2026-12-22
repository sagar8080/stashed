import Foundation

public struct SpendingWindow: Identifiable, Equatable, Sendable {
    public let id: Int
    public let spending: Decimal
    public let income: Decimal
    public let daysWithActivity: Int
    public let coveredDays: Int
    public let usesBankHistory: Bool
    public var spansWindow: Bool { coveredDays == id }
    public var daily: Decimal? { spansWindow ? spending / Decimal(id) : nil }
    public var saved: Decimal? { spansWindow ? income - spending : nil }

    /// Raw rows alone prove activity only on their own days. Use LedgerAnalytics for account evidence.
    public static func measure(_ rows: [LedgerTransaction], through end: Date, calendar: Calendar,
                               evidence: [StatementInterval] = []) -> [Self] {
        let ids = Set(rows.map(\.accountID)).union(evidence.map(\.accountID))
        let accounts = ids.map { FinancialAccount(id: $0, name: "", institution: "", kind: .checking, currency: "USD", balance: 0, asOf: end) }
        var snapshot = LedgerSnapshot(accounts: accounts, transactions: rows)
        snapshot.statementIntervals = evidence
        return LedgerAnalytics(snapshot: snapshot, calendar: calendar).spendingWindows(through: end)
    }
}

public struct SpendingPoint: Identifiable, Sendable {
    public let id: Date
    public let continuousDays: Int
    public let windows: [SpendingWindow]
    public func window(_ days: Int) -> SpendingWindow? { windows.first { $0.id == days } }
}

extension LedgerAnalytics {
    public func spendingWindows(through end: Date, feeds: [StatementInterval] = []) -> [SpendingWindow] {
        spendingHistory(through: end, feeds: feeds, samples: 1)[0].windows
    }

    /// Prefix totals and per-account daily evidence. Never bridge an uncovered gap with the
    /// oldest posting from a different account. A pending transaction supplies no evidence.
    public func spendingHistory(through end: Date, feeds: [StatementInterval], samples: Int = 180) -> [SpendingPoint] {
        let count = min(max(1,samples), 730) + 364
        let today = calendar.startOfDay(for: end)
        let days = (0..<count).map { calendar.date(byAdding: .day, value: $0-count+1, to: today) ?? today }
        let lookup = Dictionary(days.enumerated().map { ($0.element,$0.offset) }, uniquingKeysWith: max)
        var spent = Array(repeating: Decimal.zero, count: count+1), earned = spent
        var active = Array(repeating: 0, count: count+1), gaps = active, bank = active
        var observed = [String: Set<Int>]()
        var uncertain = Set<Int>()
        for row in posted where row.date >= days[0] && row.date <= end {
            guard let index = lookup[calendar.startOfDay(for: row.date)] else { continue }
            if row.economicKind == .unresolved { uncertain.insert(index) }
            guard row.contributesToEarningsOrSpending else { continue }
            observed[row.accountID,default: []].insert(index)
            active[index+1] = 1
            if CashTotals.isIncome(row) { earned[index+1] += row.amount }
            else { spent[index+1] -= row.amount }
        }
        // A home has no spending to be missing.
        let scope = accounts.filter { !$0.isEnteredByHand && ([.checking,.savings,.credit,.other].contains($0.kind) || observed[$0.id] != nil) }
        let statements = Dictionary(grouping: snapshot.statementIntervals ?? [], by: \.accountID)
        let linked = Dictionary(grouping: feeds, by: \.accountID)
        for account in scope {
            var coverage = Array(repeating: 0, count: count)
            func cover(_ intervals: [StatementInterval], source: Int) {
                for span in intervals where span.lastDay >= days[0] && span.firstDay <= end && span.firstDay <= span.lastDay {
                    guard let from = lookup[calendar.startOfDay(for: max(days[0],span.firstDay))],
                          let to = lookup[calendar.startOfDay(for: min(end,span.lastDay))], from <= to else { continue }
                    for i in from...to { coverage[i] = source }
                }
            }
            cover(linked[account.id] ?? [], source: 1)
            cover(statements[account.id] ?? [], source: 2)
            for i in observed[account.id] ?? [] where coverage[i] == 0 { coverage[i] = 2 }
            for i in days.indices {
                if coverage[i] == 0 { gaps[i+1] = 1 }
                if coverage[i] == 1 { bank[i+1] = 1 }
            }
        }
        var run = Array(repeating: 0, count: count+1)
        for i in 1...count {
            if scope.isEmpty || uncertain.contains(i-1) { gaps[i] = 1 }
            if gaps[i] == 0 { run[i] = run[i-1] + 1 }
            gaps[i] += gaps[i-1]
            bank[i] += bank[i-1]
            active[i] += active[i-1]
            spent[i] += spent[i-1]
            earned[i] += earned[i-1]
        }
        return (365...count).map { stop in
            let windows = [30,90,365].map { n in
                let start = stop-n
                return SpendingWindow(id: n, spending: spent[stop]-spent[start], income: earned[stop]-earned[start],
                    daysWithActivity: active[stop]-active[start], coveredDays: n-(gaps[stop]-gaps[start]),
                    usesBankHistory: bank[stop] > bank[start])
            }
            return SpendingPoint(id: days[stop-1], continuousDays: run[stop], windows: windows)
        }
    }

    public func recordedExpenses(from start: Date, through end: Date) -> [LedgerTransaction] {
        transactions.filter { $0.date >= start && $0.date <= end && !CashTotals.isIncome($0) }
    }
}

public struct WorthStep: Identifiable, Sendable {
    public let id: String
    public let amount: Decimal
    public let entries: [LedgerTransaction]
}

extension LedgerAnalytics {
    /// Each account gets its own exact observation interval. Include hidden/valuation
    /// differences only as unexplained reconciliation differences, never as inferred gains.
    public func worthMovement(through end: Date) -> [WorthStep] {
        guard let current = calendar.dateInterval(of:.month, for:end)?.start,
              let prior = calendar.date(byAdding:.month,value:-1,to:current) else { return [] }
        let entered = EnteredValues(accounts, balances: snapshot.balances)
        func reports(_ date: Date) -> [FinancialAccount] {
            let known = Dictionary(reportedAccounts(asOf: date).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return accounts.compactMap { account in
                guard account.isEnteredByHand else { return known[account.id] }
                return entered.value(of: account.id, at: date).map { value in
                    var account = account
                    account.balance = value.amount
                    account.asOf = value.date
                    return account
                }
            }
        }
        let opening = reports(current.previousLedgerInstant), closing = reports(end)
        guard !accounts.isEmpty, opening.count == accounts.count, closing.count == accounts.count,
              opening.allSatisfy({ $0.asOf >= prior || $0.isEnteredByHand }), closing.allSatisfy({ $0.asOf >= current || $0.isEnteredByHand }) else { return [] }
        let rows = Dictionary(grouping: posted, by: \.accountID)
        var amounts = [String:Decimal](), evidence = [String:[LedgerTransaction]]()
        for (index, pair) in zip(opening,closing).enumerated() {
            let (a,b) = pair
            guard a.id == b.id else { return [] }
            var change = b.balance-a.balance
            for row in rows[a.id] ?? [] where row.date > a.asOf && row.date <= b.asOf {
                let name: String
                if row.economicKind == .valuation { name = "Valuations" }
                else if row.economicKind == .unresolved { name = "Unresolved" }
                else if row.isMovement { name = "Transfers" }
                else { name = CashTotals.isIncome(row) ? "Income" : "Expenses" }
                amounts[name,default:0] += row.amount
                evidence[name,default:[]].append(row)
                change -= row.amount
            }
            if change != 0, a.isEnteredByHand { amounts[a.name + ", new value", default: 0] += change }
            else if change != 0 { amounts[a.name + (opening.filter { $0.name == a.name }.count > 1 ? " #\(index + 1)" : "") + " • unreconciled", default:0] += change }
        }
        var result = [WorthStep(id:"Prior",amount:opening.reduce(0){$0+$1.balance},entries:[])]
        for name in amounts.keys.sorted() where amounts[name] != 0 {
            result.append(WorthStep(id:name,amount:amounts[name]!,entries:evidence[name] ?? []))
        }
        result.append(WorthStep(id:"Latest",amount:closing.reduce(0){$0+$1.balance},entries:[]))
        return result
    }
}
