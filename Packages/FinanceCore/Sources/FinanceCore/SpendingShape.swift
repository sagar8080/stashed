import Foundation

/// Spending through a month, day by day, beside the month before it.
public struct SpendingPace: Sendable, Equatable {
    /// Net spending so far by the end of each day of the month, up to the cutoff. Index 0 is day 1.
    public let current: [Decimal]
    /// The same for the whole month before.
    public let previous: [Decimal]
    public let daysInMonth: Int
    /// The first moment of the month `current` covers.
    public let month: Date

    /// The month before by the same day of the month. Once this month is complete, or the month before was
    /// shorter, it is that month's whole total, so a full month is only ever compared with a full month.
    public var previousAtSameDay: Decimal? {
        if previous.isEmpty || current.isEmpty { return nil }
        return current.count >= daysInMonth ? previous.last : previous[min(current.count, previous.count) - 1]
    }
    public var spent: Decimal { current.last ?? 0 }
    /// True while the month has days still to come.
    public var isPartial: Bool { !current.isEmpty && current.count < daysInMonth }
}

/// One category's net spending in each of a run of months, oldest first.
public struct CategoryTrend: Sendable, Equatable, Identifiable {
    public let category: String
    public let months: [Decimal]
    /// Keep the calendar slots so a missing statement differs from a recorded zero.
    public let recorded: [Bool]
    public var hasCurrentRecords: Bool { recorded.last == true }
    /// What the latest month is compared with: each earlier month that has records, counted through the same
    /// day of the month as the latest when the latest is not over. A month the ledger does not cover is left
    /// out, never counted as a month of no spending.
    public let basis: [Decimal]
    public var id: String { category }
    public var latest: Decimal { months.last ?? 0 }
    /// False when no earlier month has records, so there is nothing to call usual.
    public var hasUsual: Bool { !basis.isEmpty }
    /// The average of `basis`.
    public var usual: Decimal { basis.isEmpty ? 0 : basis.reduce(0, +) / Decimal(basis.count) }
    public var change: Decimal { latest - usual }

    public init(category: String, months: [Decimal], basis: [Decimal]? = nil, recorded: [Bool]? = nil) {
        self.category = category
        self.months = months
        self.recorded = recorded ?? Array(repeating: true, count: months.count)
        self.basis = basis ?? Array(months.dropLast())
    }
}

public enum Shares {
    /// Whole percentages of the total that add up to exactly 100, by the largest-remainder method, so a legend
    /// never reads 99% or 101%. Amounts of zero or less take 0. All zeros when there is nothing to share.
    public static func wholePercents(_ amounts: [Decimal]) -> [Int] {
        let parts = amounts.map { max(0, $0) }
        let total = parts.reduce(0, +)
        guard total > 0 else { return amounts.map { _ in 0 } }
        let exact = parts.map { $0 * 100 / total }
        var whole = exact.map { NSDecimalNumber(decimal: $0).rounding(accordingToBehavior: NSDecimalNumberHandler(
            roundingMode: .down, scale: 0, raiseOnExactness: false, raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false)).intValue }
        let order = exact.indices.sorted { (exact[$0] - Decimal(whole[$0]), parts[$0], -$0) > (exact[$1] - Decimal(whole[$1]), parts[$1], -$1) }
        for index in order.prefix(max(0, 100 - whole.reduce(0, +))) { whole[index] += 1 }
        return whole
    }
}

/// What one merchant took in a period.
public struct MerchantTotal: Sendable, Equatable, Identifiable {
    public let merchant: String
    public let category: String
    public let amount: Decimal
    public let count: Int
    public var id: String { merchant }
}

/// Average spending on one day of the week.
public struct WeekdaySpending: Sendable, Equatable, Identifiable {
    /// 1 is Sunday, as in `Calendar`.
    public let weekday: Int
    public let average: Decimal
    public var id: Int { weekday }
}

extension LedgerAnalytics {
    func spendingRows(in interval: DateInterval, through cutoff: Date, category: String?) -> [LedgerTransaction] {
        transactions.filter { row in
            row.date >= interval.start && row.date < interval.end && row.date <= cutoff && !CashTotals.isIncome(row) &&
            (category.map { CategoryCatalog.covers($0, category: CashTotals.expenseName(row), placements: placements) } ?? true)
        }
    }

    func cumulative(_ rows: [LedgerTransaction], days: Int) -> [Decimal] {
        guard days > 0 else { return [] }
        var daily = [Decimal](repeating: 0, count: days)
        for row in rows {
            let index = calendar.component(.day, from: row.date) - 1
            if daily.indices.contains(index) { daily[index] -= row.amount }
        }
        var running = Decimal.zero
        return daily.map { running += $0; return running }
    }

    /// Cumulative net spending by day for a month and the month before. A category, or a group name, narrows it.
    public func spendingPace(month: Date, through cutoff: Date, category: String? = nil) -> SpendingPace {
        spendingPace(month: month, through: cutoff) { spendingRows(in: $0, through: $1, category: category) }
    }

    func spendingPace(month: Date, through cutoff: Date, rows: (DateInterval, Date) -> [LedgerTransaction]) -> SpendingPace {
        guard let interval = calendar.dateInterval(of: .month, for: month), interval.start <= cutoff else {
            return SpendingPace(current: [], previous: [], daysInMonth: 0, month: month)
        }
        let length = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let elapsed = cutoff >= interval.end ? length : calendar.component(.day, from: cutoff)
        var previous: [Decimal] = []
        if let before = calendar.date(byAdding: .month, value: -1, to: interval.start),
           let earlier = calendar.dateInterval(of: .month, for: before) {
            let entries = rows(earlier, earlier.end)
            if !entries.isEmpty { previous = cumulative(entries, days: calendar.range(of: .day, in: .month, for: before)?.count ?? 0) }
        }
        return SpendingPace(current: cumulative(rows(interval, cutoff), days: elapsed),
                            previous: previous, daysInMonth: length, month: interval.start)
    }

    /// Net spending by category for each of the months ending with `date`'s, largest latest month first.
    /// Categories with nothing in the whole run are left out.
    public func categoryTrends(ending date: Date, months: Int = 6, through cutoff: Date? = nil) -> [CategoryTrend] {
        guard months > 0, let last = calendar.dateInterval(of: .month, for: date) else { return [] }
        var totals: [String: [Decimal]] = [:], toDate: [String: [Decimal]] = [:], names: [String: String] = [:]
        // When the latest month is not over, earlier months are compared through the same day of the month.
        let dayLimit = cutoff.flatMap { date -> Int? in
            guard date >= last.start, date < last.end,
                  let length = calendar.range(of: .day, in: .month, for: date)?.count else { return nil }
            let day = calendar.component(.day, from: date)
            return day < length ? day : nil
        }
        var covered = [Bool](repeating: false, count: months)
        for offset in 0..<months {
            guard let start = calendar.date(byAdding: .month, value: offset - months + 1, to: last.start),
                  let interval = calendar.dateInterval(of: .month, for: start) else { continue }
            covered[offset] = transactions.contains { $0.date >= interval.start && $0.date < interval.end && $0.date <= (cutoff ?? .distantFuture) }
            for row in spendingRows(in: interval, through: cutoff ?? .distantFuture, category: nil) {
                let name = CashTotals.expenseName(row), key = SpendingCategory.key(name)
                names[key] = min(names[key] ?? name, name)
                totals[key, default: [Decimal](repeating: 0, count: months)][offset] -= row.amount
                if dayLimit.map({ calendar.component(.day, from: row.date) <= $0 }) ?? true {
                    toDate[key, default: [Decimal](repeating: 0, count: months)][offset] -= row.amount
                }
            }
        }
        let earlier = (0..<(months - 1)).filter { covered[$0] && covered[months - 1] }
        return totals.filter { $0.value.contains { $0 != 0 } }.map { key, values in
            let compared = toDate[key] ?? [Decimal](repeating: 0, count: months)
            return CategoryTrend(category: names[key]!, months: values, basis: earlier.map { compared[$0] }, recorded: covered)
        }
            .sorted { $0.latest != $1.latest ? $0.latest > $1.latest : $0.category < $1.category }
    }

    /// The merchants that took the most in a month, after refunds.
    public func topMerchants(month: Date, through cutoff: Date, limit: Int = 8) -> [MerchantTotal] {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        struct Sum { var name: String; var amount = Decimal.zero; var count = 0; var categories: [String: Decimal] = [:] }
        var sums: [String: Sum] = [:]
        for row in spendingRows(in: interval, through: cutoff, category: nil) {
            let key = MerchantName.key(row.merchant)
            var sum = sums[key] ?? Sum(name: row.merchant)
            sum.amount -= row.amount
            sum.count += 1
            sum.categories[CashTotals.expenseName(row), default: 0] -= row.amount
            sums[key] = sum
        }
        return sums.values.filter { $0.amount > 0 }.map { sum in
            MerchantTotal(merchant: sum.name, category: sum.categories.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? "Uncategorized",
                          amount: sum.amount, count: sum.count)
        }.sorted { $0.amount != $1.amount ? $0.amount > $1.amount : $0.merchant < $1.merchant }.prefix(limit).map { $0 }
    }

    /// Average spending on each day of the week over the months ending with `date`'s. A day of the week
    /// that never came up in the period is left out. Bills paid monthly are included, so rent lands on its weekday.
    public func weekdaySpending(ending date: Date, months: Int = 3, through cutoff: Date) -> [WeekdaySpending] {
        guard months > 0, let last = calendar.dateInterval(of: .month, for: date),
              let start = calendar.date(byAdding: .month, value: 1 - months, to: last.start) else { return [] }
        let end = min(last.end, calendar.dateInterval(of: .day, for: cutoff)?.end ?? cutoff)
        let recorded = transactions.filter { $0.date >= start && $0.date < end && $0.date <= cutoff }
        guard let first = recorded.map(\.date).min() else { return [] }
        let monthsWithEntries = Set(recorded.compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
        var totals = [Int: Decimal](), occurrences = [Int: Int]()
        var day = calendar.startOfDay(for: first)
        while day < end {
            guard let period = calendar.dateInterval(of: .month, for: day) else { break }
            if !monthsWithEntries.contains(period.start) { day = period.end; continue }
            occurrences[calendar.component(.weekday, from: day), default: 0] += 1
            guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
            day = next
        }
        for row in spendingRows(in: DateInterval(start: start, end: end), through: cutoff, category: nil) {
            totals[calendar.component(.weekday, from: row.date), default: 0] -= row.amount
        }
        return occurrences.keys.sorted().map { WeekdaySpending(weekday: $0, average: (totals[$0] ?? 0) / Decimal(occurrences[$0]!)) }
    }
}
