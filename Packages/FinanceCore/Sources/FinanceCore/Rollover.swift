import Foundation

/// A calendar month without a time zone, so a month chosen on one Mac is the same month on another.
/// Saved as one whole number.
public struct LedgerMonth: Codable, Hashable, Comparable, Sendable {
    public let index: Int

    public init(index: Int) { self.index = index }
    public init(_ date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        index = (parts.year ?? 0) * 12 + (parts.month ?? 1) - 1
    }
    public init(from decoder: any Decoder) throws { index = try decoder.singleValueContainer().decode(Int.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(index)
    }

    /// Before any month a ledger holds.
    public static let earliest = LedgerMonth(index: 0)
    public static func < (left: Self, right: Self) -> Bool { left.index < right.index }
    public func adding(_ months: Int) -> LedgerMonth { LedgerMonth(index: index + months) }
    public func start(in calendar: Calendar = .current) -> Date? {
        calendar.date(from: DateComponents(year: index / 12, month: index % 12 + 1, day: 1))
    }
}

/// Whether a budget carries what is left, or what was overspent, into the next month, and the limits it has had.
///
/// The carried amount is never saved. It is worked out from the ledger every time, so a corrected purchase in an
/// earlier month changes what every later month has to spend. What is saved is only what the ledger can't say:
/// - `start`, the first month whose result carries on.
/// - `periods`, what the limit was from which month. A limit that changes applies from the month it was changed
///   in, and earlier months keep the one they had. Before the first change on record, a month uses the oldest limit known.
public struct BudgetRollover: Codable, Equatable, Sendable {
    /// One limit and what it covered. `category` is nil for the budget's own category, which follows a rename.
    public struct Part: Codable, Equatable, Sendable {
        public var category: String?
        public var limit: Decimal
        public init(category: String? = nil, limit: Decimal) { self.category = category; self.limit = limit }
    }
    public struct Period: Codable, Equatable, Sendable {
        public let from: LedgerMonth
        /// More than one after budgets were combined: earlier months are judged by the budgets there were.
        public var parts: [Part]
        public init(from: LedgerMonth, parts: [Part]) { self.from = from; self.parts = parts }
    }

    /// The first month that counts. Its result is the first to carry. Nil while nothing carries.
    public private(set) var start: LedgerMonth?
    /// Oldest first. Empty until a limit changes or the rollover is turned on.
    public private(set) var periods: [Period]
    /// The month the budget was made in, where known. Changes within it replace the limit instead of adding to its past.
    public private(set) var made: LedgerMonth?

    public init(made: LedgerMonth? = nil) { start = nil; periods = []; self.made = made }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        start = try values.decodeIfPresent(LedgerMonth.self, forKey: .start)
        periods = try values.decodeIfPresent([Period].self, forKey: .periods) ?? []
        made = try values.decodeIfPresent(LedgerMonth.self, forKey: .made)
    }

    public var isOn: Bool { start != nil }

    /// The limits that applied in a month. Nil without any on record.
    public func parts(in month: LedgerMonth) -> [Part]? {
        (periods.last { $0.from <= month } ?? periods.first)?.parts
    }

    /// Starts carrying from `month`. The current limit stands for the past unless other limits are on record.
    public mutating func turnOn(from month: LedgerMonth, limit: Decimal) {
        if periods.isEmpty { periods = [Period(from: .earliest, parts: [Part(limit: limit)])] }
        start = month
    }

    /// Stops carrying. The limits on record stay, for when it is turned on again.
    public mutating func turnOff() { start = nil }

    /// Records a limit changed in `month`: earlier months keep the one they had.
    public mutating func changeLimit(from old: Decimal, to new: Decimal, in month: LedgerMonth) {
        if let made, month <= made {
            // A limit corrected in the month it was made was never in force.
            periods = isOn ? [Period(from: .earliest, parts: [Part(limit: new)])] : []
            return
        }
        if periods.isEmpty { periods = [Period(from: .earliest, parts: [Part(limit: old)])] }
        set([Part(limit: new)], from: month)
    }

    /// A budget pointed at another category starts again: its past was about something else.
    public mutating func restart(in month: LedgerMonth, limit: Decimal) {
        start = isOn ? month : nil
        made = month
        periods = isOn ? [Period(from: .earliest, parts: [Part(limit: limit)])] : []
    }

    /// Follows a renamed category. The budget's own category is not named here, so it needs nothing.
    public mutating func rename(_ old: String, to new: String) {
        for i in periods.indices {
            for j in periods[i].parts.indices where periods[i].parts[j].category.map(SpendingCategory.key) == SpendingCategory.key(old) {
                periods[i].parts[j].category = new
            }
        }
    }

    /// Only the limits settled before `month`, which a change made in `month` can't alter.
    public func settled(before month: LedgerMonth) -> BudgetRollover {
        var copy = self
        copy.periods.removeAll { $0.from >= month }
        return copy
    }

    /// Several budgets made into one in `month`. Earlier months are still judged by the budgets there were then, so
    /// spending none of them covered never turns up as overspending. What those that carried had left, carries on.
    public static func combining(_ budgets: [(budget: BudgetLimit, rollover: BudgetRollover?)], limit: Decimal, in month: LedgerMonth) -> BudgetRollover {
        let carrying = budgets.filter { $0.rollover?.isOn == true }
        let counted = carrying.isEmpty ? budgets : carrying
        var result = BudgetRollover()
        result.start = carrying.compactMap { $0.rollover?.start }.min()
        let lower = min(result.start ?? .earliest, month)
        let changes = counted.flatMap { ($0.rollover?.periods.map(\.from) ?? []) + [$0.rollover?.start].compactMap { $0 } }
        for from in Set(changes + [lower]).filter({ $0 >= lower && $0 < month }).sorted() {
            result.periods.append(Period(from: from, parts: counted.flatMap { item -> [Part] in
                if let start = item.rollover?.start, start > from { return [] }
                return (item.rollover?.parts(in: from) ?? [Part(limit: item.budget.limit)])
                    .map { Part(category: $0.category ?? item.budget.category, limit: $0.limit) }
            }))
        }
        result.set([Part(limit: limit)], from: month)
        return result
    }

    private mutating func set(_ parts: [Part], from month: LedgerMonth) {
        periods.removeAll { $0.from >= month }
        if periods.last?.parts != parts { periods.append(Period(from: month, parts: parts)) }
    }
}

/// One earlier month and what it passed on.
public struct CarriedMonth: Identifiable, Sendable, Equatable {
    /// The first moment of the month.
    public let month: Date
    public let limit: Decimal
    public let spent: Decimal
    /// False when the ledger doesn't cover the whole month. It then adds and takes nothing, and what came
    /// into it passes through unchanged.
    public let covered: Bool
    public var id: Date { month }
    /// What the month added to the next, below zero when it was overspent.
    public var left: Decimal { covered ? limit - spent : 0 }
}

/// One budget in one month. `room`, the limit with what was carried in, is the figure a budget is judged by everywhere.
public struct BudgetStanding: Identifiable, Sendable, Equatable {
    public let budget: BudgetLimit
    public let activity: BudgetActivity
    /// The months that carried into this one, oldest first. Empty without a rollover.
    public let trail: [CarriedMonth]
    /// The limit an earlier month had, where it was not today's.
    let settledLimit: Decimal?

    public init(budget: BudgetLimit, activity: BudgetActivity, trail: [CarriedMonth] = [], settledLimit: Decimal? = nil) {
        self.budget = budget
        self.activity = activity
        self.trail = trail
        self.settledLimit = settledLimit
    }

    public var id: UUID { budget.id }
    /// The month's own limit.
    public var limit: Decimal { settledLimit ?? budget.limit }
    /// False for an earlier month that keeps the limit it had.
    public var limitCanChange: Bool { settledLimit == nil }
    public var carried: Decimal { trail.reduce(0) { $0 + $1.left } }
    public var room: Decimal { limit + carried }
    public var left: Decimal { room - activity.spent }
    public var status: BudgetStatus { activity.status(limit: room) }
    /// Spent as a share of the room. Past 1 is over, including when earlier months used up all the room.
    public var fraction: Double {
        if room > 0 { return NSDecimalNumber(decimal: activity.spent / room).doubleValue }
        return left < 0 ? 2 : 0
    }

    /// The same month with another limit. What was carried in doesn't depend on it.
    public func with(_ budget: BudgetLimit) -> BudgetStanding {
        BudgetStanding(budget: budget, activity: activity, trail: trail, settledLimit: settledLimit)
    }
}

/// The months the ledger covers whole, for amounts that carry from month to month.
private struct MonthCoverage {
    let firstWhole: Date
    let recordedMonths: Set<Date>
    /// The last day anything in the ledger speaks for.
    let last: Date

    init?(_ analytics: LedgerAnalytics, through cutoff: Date) {
        let calendar = analytics.calendar
        let dates = analytics.transactions.lazy.map(\.date).filter { $0 <= cutoff }
        guard let earliest = dates.min(), let first = calendar.dateInterval(of: .month, for: earliest) else { return nil }
        firstWhole = calendar.component(.day, from: earliest) <= 3 ? first.start : first.end
        recordedMonths = Set(dates.compactMap { calendar.dateInterval(of: .month, for: $0)?.start })
        let ids = Set(analytics.accounts.map(\.id))
        let reports = analytics.accounts.map(\.asOf) + analytics.posted.map(\.date)
            + analytics.snapshot.balances.filter { ids.contains($0.accountID) }.map(\.date)
            + (analytics.snapshot.statementIntervals ?? []).filter { ids.contains($0.accountID) }.map(\.lastDay)
        last = reports.filter { $0 <= cutoff }.max() ?? earliest
    }

    /// Whole from its first day to its last, with something recorded in it.
    func covers(_ month: DateInterval, calendar: Calendar) -> Bool {
        guard month.start >= firstWhole, recordedMonths.contains(month.start),
              let lastDay = calendar.date(byAdding: .day, value: -1, to: month.end) else { return false }
        return last >= lastDay
    }
}

extension LedgerAnalytics {
    /// Every month a budget's rollover counts before `month`, with what each passed on.
    public func carriedMonths(into month: Date, budget: BudgetLimit, rollover: BudgetRollover, through cutoff: Date) -> [CarriedMonth] {
        carriedMonths(into: month, budget: budget, rollover: rollover, coverage: MonthCoverage(self, through: cutoff))
    }

    private func carriedMonths(into month: Date, budget: BudgetLimit, rollover: BudgetRollover, coverage: MonthCoverage?) -> [CarriedMonth] {
        guard let start = rollover.start, let coverage else { return [] }
        let target = LedgerMonth(month, calendar: calendar)
        // A ledger holds nothing before its first record, so an earlier start has nothing to add.
        let first = max(start, LedgerMonth(coverage.firstWhole, calendar: calendar))
        guard first < target, let opening = first.start(in: calendar), let end = target.start(in: calendar) else { return [] }
        let ids = first.index..<target.index
        var spent = [Decimal](repeating: 0, count: ids.count)
        let parts = ids.map { rollover.parts(in: LedgerMonth(index: $0)) ?? [.init(limit: budget.limit)] }
        for row in transactions where row.date >= opening && row.date < end && !CashTotals.isIncome(row) {
            let slot = LedgerMonth(row.date, calendar: calendar).index - first.index
            guard spent.indices.contains(slot) else { continue }
            let name = CashTotals.expenseName(row)
            if parts[slot].contains(where: { CategoryCatalog.covers($0.category ?? budget.category, category: name, placements: placements) }) {
                spent[slot] -= row.amount
            }
        }
        return ids.enumerated().compactMap { slot, index in
            guard let date = LedgerMonth(index: index).start(in: calendar), let interval = calendar.dateInterval(of: .month, for: date) else { return nil }
            return CarriedMonth(month: interval.start, limit: parts[slot].reduce(0) { $0 + $1.limit }, spent: spent[slot],
                                covered: coverage.covers(interval, calendar: calendar))
        }
    }

    /// Where budgets stand in a month, rollovers included.
    /// - Parameter today: a month before today's keeps the limit it had, once a budget carries over.
    public func standings(of budgets: [BudgetLimit], rollovers: [UUID: BudgetRollover] = [:],
                          month: Date, through cutoff: Date, today: Date) throws -> [BudgetStanding] {
        let coverage = rollovers.values.contains(where: \.isOn) ? MonthCoverage(self, through: max(cutoff, today)) : nil
        let viewed = LedgerMonth(month, calendar: calendar)
        let past = viewed < LedgerMonth(today, calendar: calendar)
        return try budgets.map { budget in
            try Task.checkCancellation()
            let activity = budgetActivity(category: budget.category, month: month, through: cutoff)
            guard let rollover = rollovers[budget.id], rollover.isOn else { return BudgetStanding(budget: budget, activity: activity) }
            let parts = past ? rollover.parts(in: viewed) : nil
            // Before budgets were combined there was no budget like this one, so the month is judged by the limit alone.
            if let parts, parts.contains(where: { $0.category != nil }) { return BudgetStanding(budget: budget, activity: activity) }
            return BudgetStanding(budget: budget, activity: activity,
                                  trail: carriedMonths(into: month, budget: budget, rollover: rollover, coverage: coverage),
                                  settledLimit: parts?.first?.limit)
        }
    }

    /// `month` itself, then the whole months before it that the ledger covers, newest first. A rollover can start from any.
    public func recordedMonths(upTo month: Date, count: Int = 24, through cutoff: Date) -> [Date] {
        guard let current = calendar.dateInterval(of: .month, for: month)?.start else { return [] }
        let coverage = MonthCoverage(self, through: cutoff)
        return [current] + (1...max(1, count)).compactMap { back in
            guard let date = calendar.date(byAdding: .month, value: -back, to: current), let interval = calendar.dateInterval(of: .month, for: date),
                  coverage?.covers(interval, calendar: calendar) == true else { return nil }
            return interval.start
        }
    }
}
