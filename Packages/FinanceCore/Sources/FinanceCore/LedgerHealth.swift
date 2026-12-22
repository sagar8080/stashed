import Foundation

/// How far the ledger can be trusted, account by account. Screens show this beside their totals,
/// so a figure built on duplicates, missing months or unreviewed rows is never presented as settled.
public struct LedgerHealth: Sendable, Equatable {
    /// Two balances the ledger holds for one account, and how far the rows between them are from explaining the change.
    public struct Imbalance: Sendable, Equatable {
        public let from: Date
        public let to: Date
        /// Reported change less observed activity, as in BalanceComparison.
        public let difference: Decimal
    }

    public struct Pair: Sendable, Equatable {
        public let first: LedgerTransaction
        public let second: LedgerTransaction
    }

    public struct Account: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let currency: String
        public let kind: AccountKind
        /// The last day the ledger has records for, or nil when it has none.
        public let recordsEnd: Date?
        public let daysBehind: Int
        /// Periods between two recorded balances whose rows do not add up to the change.
        public let imbalances: [Imbalance]
        /// How many periods between recorded balances do add up.
        public let balancedPeriods: Int
        /// Calendar months with no rows that fall between months with rows.
        public let missingMonths: [Date]
        public let uncategorized: Int
        public let uncategorizedTotal: Decimal
        /// Rows a few days apart with the same amount and differently worded descriptions that share a word.
        public let possibleDuplicates: [Pair]

        public var isClean: Bool {
            imbalances.isEmpty && missingMonths.isEmpty && uncategorized == 0 && possibleDuplicates.isEmpty
        }
    }

    public let accounts: [Account]
    /// Likely transfers between the person's accounts that wait for a yes or no. Until then both sides count as spending and income.
    public let unconfirmedTransfers: Int

    public init(accounts: [Account], unconfirmedTransfers: Int) {
        self.accounts = accounts
        self.unconfirmedTransfers = unconfirmedTransfers
    }

    public var uncategorized: Int { accounts.reduce(0) { $0 + $1.uncategorized } }
    public var uncategorizedTotal: Decimal { accounts.reduce(0) { $0 + $1.uncategorizedTotal } }
    /// The same total for some accounts only: amounts in different currencies are never added together.
    public func uncategorizedTotal(in ids: Set<String>) -> Decimal {
        accounts.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.uncategorizedTotal }
    }
    public func uncategorized(in ids: Set<String>) -> Int { accounts.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.uncategorized } }
    public var possibleDuplicates: Int { accounts.reduce(0) { $0 + $1.possibleDuplicates.count } }
    public var imbalances: Int { accounts.reduce(0) { $0 + $1.imbalances.count } }
    public var missingMonths: Int { accounts.reduce(0) { $0 + $1.missingMonths.count } }
    public var isClean: Bool { unconfirmedTransfers == 0 && accounts.allSatisfy(\.isClean) }

    /// Accounts that are checked for month gaps: ones that normally have activity every month.
    static let active: Set<AccountKind> = [.checking, .credit]

    public static func isUncategorized(_ category: String) -> Bool {
        ["uncategorized", "unassigned", ""].contains(SpendingCategory.key(category))
    }

    /// - Parameters:
    ///   - presented: the ledger with the person's edits applied, which decides what is categorized or hidden.
    ///   - stored: the rows and balances as imported, which is what the recorded balances describe.
    public static func check(_ presented: PresentedLedger, stored: LedgerSnapshot, asOf date: Date = .now,
                             calendar: Calendar = .current) -> LedgerHealth {
        let today = calendar.startOfDay(for: date)
        func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
        let visible = Dictionary(grouping: presented.snapshot.transactions.filter { !$0.isPending && $0.date <= date }, by: \.accountID)
        let balances = Dictionary(grouping: stored.balances.filter { $0.date <= date }, by: \.accountID)

        let accounts = presented.snapshot.accounts.map { account -> Account in
            let rows = visible[account.id] ?? []
            let original = rows.sorted { $0.date < $1.date }
            let reportDay = day(account.asOf)
            let last = [reportDay <= today ? reportDay : nil, original.last.map { day($0.date) }].compactMap { $0 }.max()
            // A value entered by hand has no postings to fall behind or to explain its changes.
            let behind = account.isEnteredByHand ? 0 : last.flatMap { calendar.dateComponents([.day], from: $0, to: today).day } ?? 0

            // One balance per day, the day's last report winning; then each neighbouring pair is a period to explain.
            var reports = balances[account.id] ?? []
            if account.asOf <= date {
                reports.append(AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance))
            }
            var perDay: [Date: Decimal] = [:]
            for balance in reports.sorted(by: { $0.date < $1.date }) { perDay[day(balance.date)] = balance.amount }
            let points = perDay.sorted { $0.key < $1.key }
            // The rows and intervals are both chronological. Visit each posting only once.
            var cursor = 0
            var imbalances: [Imbalance] = [], balanced = 0
            for (old, new) in zip(points, points.dropFirst()) where !account.isEnteredByHand {
                var activity: Decimal = 0
                while cursor < original.count {
                    let row = original[cursor], posting = day(row.date)
                    guard posting <= new.key else { break }
                    if posting > old.key { activity += row.amount }
                    cursor += 1
                }
                let difference = new.value - old.value - activity
                if difference == 0 { balanced += 1 } else { imbalances.append(Imbalance(from: old.key, to: new.key, difference: difference)) }
            }

            var missing: [Date] = []
            if active.contains(account.kind) {
                // Already chronological. Resolve the calendar interval just once per active month.
                var months = Set<Date>()
                var end: Date?
                for row in original {
                    if let end, row.date < end { continue }
                    guard let month = calendar.dateInterval(of: .month, for: row.date) else { continue }
                    months.insert(month.start)
                    end = month.end
                }
                if let first = months.min(), let final = months.max() {
                    var cursor = first
                    while cursor < final {
                        guard let next = calendar.date(byAdding: .month, value: 1, to: cursor), next > cursor else { break }
                        if !months.contains(cursor) {
                            let covered = (presented.snapshot.statementIntervals ?? []).contains { span in
                                span.accountID == account.id && day(span.firstDay) <= cursor &&
                                    (calendar.date(byAdding: .day, value: 1, to: day(span.lastDay)) ?? day(span.lastDay)) >= next
                            }
                            if !covered { missing.append(cursor) }
                        }
                        cursor = next
                    }
                }
            }

            let loose = rows.filter { isUncategorized($0.category) }
            return Account(id: account.id, name: account.name, currency: account.currency.uppercased(), kind: account.kind, recordsEnd: last, daysBehind: max(0, behind),
                           imbalances: imbalances, balancedPeriods: balanced, missingMonths: missing, uncategorized: loose.count,
                           uncategorizedTotal: loose.reduce(0) { $0 + abs($1.amount) },
                           possibleDuplicates: duplicates(in: rows.filter { $0.splitParentID == nil && $0.merchant != LedgerOverlay.privateLabel }, calendar: calendar))
        }
        return LedgerHealth(accounts: accounts, unconfirmedTransfers: presented.suggestedTransfers.count)
    }

    /// Pairs within one account with the same amount, at most `ImportOverlap.window` days apart, whose descriptions
    /// differ but share a word. Identically worded rows are taken as real repeats, such as two coffees.
    static func duplicates(in rows: [LedgerTransaction], calendar: Calendar) -> [Pair] {
        var pairs: [Pair] = [], used = Set<String>()
        for group in Dictionary(grouping: rows, by: \.amount).values where group.count > 1 {
            guard let firstName = group.first?.merchant, group.contains(where: { $0.merchant != firstName }) else { continue }
            let sorted = group.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            for (index, first) in sorted.enumerated() where !used.contains(first.id) {
                for second in sorted[(index + 1)...] where !used.contains(second.id) {
                    let gap = calendar.dateComponents([.day], from: calendar.startOfDay(for: first.date),
                                                      to: calendar.startOfDay(for: second.date)).day ?? .max
                    guard gap <= ImportOverlap.window else { break }
                    guard MerchantText.normalized(first.merchant) != MerchantText.normalized(second.merchant),
                          ImportOverlap.sharesWord(first.merchant, second.merchant) else { continue }
                    pairs.append(Pair(first: first, second: second))
                    used.formUnion([first.id, second.id])
                    break
                }
            }
        }
        return pairs.sorted { ($0.first.date, $0.first.id) < ($1.first.date, $1.first.id) }
    }
}
