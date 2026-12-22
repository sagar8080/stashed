import Foundation

/// Display-only month-end estimates. This index never supplies evidence to
/// reconciliation, forecasts, the journal, or the current balance.
public struct BalanceJourney: Sendable {
    public let months: [Date]
    let currency: String
    let ids: Set<String>
    let cutoff: Date
    let calendar: Calendar
    private let observations: [Date: [AccountBalance]]
    private let estimated: [Date: Set<String>]

    /// Use the raw ledger, before hiding entries and splitting purchases. Both sides
    /// of a transfer affect their own account. A credit balance is already signed.
    /// `connectedSince` is the first known posted day for each completed bank feed.
    public init(snapshot: LedgerSnapshot, currency: String, through: Date, connectedSince: [String: Date],
                calendar: Calendar = .current) {
        let counts = snapshot.accounts.reduce(into: [String: Int]()) { $0[$1.id, default: 0] += 1 }
        let scoped = snapshot.accounts.filter {
            counts[$0.id] == 1 && $0.currency.caseInsensitiveCompare(currency) == .orderedSame
        }
        let owners = Set(scoped.map(\.id))
        self.ids = owners
        self.currency = currency.uppercased()
        self.cutoff = through
        self.calendar = calendar
        func month(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)!.start }
        var reports = [String: [Date: AccountBalance]]()
        func record(_ point: AccountBalance) {
            guard owners.contains(point.accountID), point.date.timeIntervalSinceReferenceDate.isFinite,
                  point.date <= through, !point.amount.isNaN else { return }
            let start = month(point.date)
            if let old = reports[point.accountID]?[start], old.date > point.date { return }
            reports[point.accountID, default: [:]][start] = point
        }
        snapshot.balances.forEach(record)
        // The account wins a tie with a stored observation at the same instant.
        for account in scoped {
            record(AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance))
        }
        let entered = EnteredValues(scoped, balances: snapshot.balances.filter { $0.date <= through })
        for id in entered.ids { reports[id] = nil }
        var inferred = [Date: Set<String>]()
        let eligible = Set(scoped.compactMap { account -> String? in
            guard connectedSince[account.id] != nil, [.checking, .savings, .credit].contains(account.kind) else { return nil }
            return account.id
        })
        let rows = Dictionary(grouping: snapshot.transactions.lazy.filter {
            eligible.contains($0.accountID) && !$0.isPending && $0.date <= through
        }, by: \.accountID)
        let digits = CurrencyPrecision.digits(currency)
        for id in eligible where CurrencyPrecision.isValid(currency) {
            guard let since = connectedSince[id], since.timeIntervalSinceReferenceDate.isFinite,
                  let anchors = reports[id], let ledger = rows[id], !ledger.isEmpty else { continue }
            let ordered = anchors.values.sorted { $0.date > $1.date }
            var seen = Set<String>()
            guard ledger.allSatisfy({ CurrencyPrecision.isExact($0.amount, digits: digits) &&
                $0.date.timeIntervalSinceReferenceDate.isFinite && seen.insert($0.id).inserted }),
                ordered.allSatisfy({ CurrencyPrecision.isExact($0.amount, digits: digits) }) else { continue }
            let first = month(since)
            let entries = ledger.sorted { $0.date > $1.date }
            var index = 0
            for (position, anchor) in ordered.enumerated() {
                let lower = ordered.indices.contains(position + 1) ? ordered[position + 1] : nil
                var cursor = month(anchor.date)
                guard cursor > first else { break }
                let limit = max(first, lower.map { month($0.date) } ?? first)
                let anchorDay = calendar.dateInterval(of: .day, for: anchor.date)!.end
                // Bank postings are date-only, usually stored at noon. Count same-day
                // activity even when the sync ran in the morning.
                while index < entries.count, entries[index].date >= anchorDay { index += 1 }
                var amount = anchor.amount
                var segment = [Date: AccountBalance]()
                while cursor > limit, let previous = calendar.date(byAdding: .month, value: -1, to: cursor) {
                    while index < entries.count, entries[index].date >= cursor {
                        amount -= entries[index].amount
                        index += 1
                    }
                    if anchors[previous] == nil {
                        segment[previous] = AccountBalance(accountID: id, date: cursor.addingTimeInterval(-0.001), amount: amount)
                    }
                    cursor = previous
                }
                // If reports bracket a gap, the signed postings must bridge the
                // two reports exactly. Suppress the whole disputed segment.
                if let lower, lower.date >= since {
                    let after = calendar.dateInterval(of: .day, for: lower.date)!.end
                    while index < entries.count, entries[index].date >= after {
                        amount -= entries[index].amount
                        index += 1
                    }
                    guard amount == lower.amount else { continue }
                }
                for (start, point) in segment {
                    reports[id, default: [:]][start] = point
                    inferred[start, default: []].insert(id)
                }
            }
        }
        // A property's value holds in every month the other accounts report, so entering it once doesn't break the line.
        if !entered.ids.isEmpty {
            var starts = Set(reports.values.flatMap(\.keys))
            if starts.isEmpty {
                let first = scoped.map(\.asOf) + snapshot.balances.filter { owners.contains($0.accountID) }.map(\.date)
                let last = month(through)
                var next = first.min().map(month)
                while let start = next, start <= last { starts.insert(start); next = calendar.date(byAdding: .month, value: 1, to: start) }
            }
            for id in entered.ids {
                for start in starts {
                    guard let end = calendar.dateInterval(of: .month, for: start)?.end else { continue }
                    reports[id, default: [:]][start] = entered.value(of: id, at: min(through, end.previousLedgerInstant))
                }
            }
        }
        var result = [Date: [AccountBalance]]()
        for id in owners.sorted() {
            for (date, point) in reports[id] ?? [:] { result[date, default: []].append(point) }
        }
        observations = result
        estimated = inferred
        months = result.keys.sorted()
    }

    public func balances(in month: Date) -> [AccountBalance] {
        guard let start = calendar.dateInterval(of: .month, for: month)?.start else { return [] }
        return observations[start] ?? []
    }

    public func estimatedIDs(in month: Date) -> Set<String> {
        guard let start = calendar.dateInterval(of: .month, for: month)?.start else { return [] }
        return estimated[start] ?? []
    }

    public func total(in month: Date) -> Decimal? {
        let points = balances(in: month)
        guard !ids.isEmpty, points.count == ids.count else { return nil }
        return points.reduce(0) { $0 + $1.amount }
    }
}
