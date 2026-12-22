import Foundation

/// How many simulated futures worked out. A share of simulations, never a promise about the real one.
public struct SimulatedOdds: Sendable, Equatable {
    public let successes: Int
    public let trials: Int
    /// True only where no draw could change the answer, so 0 and 100% are exact.
    public let certain: Bool

    public init(successes: Int, trials: Int, certain: Bool = false) {
        self.successes = successes
        self.trials = trials
        self.certain = certain
    }

    public var share: Double { trials > 0 ? Double(successes) / Double(trials) : 0 }

    /// "~83%". Never 0 or 100% unless that is certain: "less than 1%", "more than 99%".
    public var text: String {
        let percent = Int((share * 100).rounded())
        if certain { return "\(percent)%" }
        return percent <= 0 ? "less than 1%" : percent >= 100 ? "more than 99%" : "~\(percent)%"
    }
}

/// Repeatable draws. Each simulated future has its own stream, so looking further ahead never changes the months before.
struct SeededDraws {
    private var state: UInt64
    init(seed: UInt64, stream: Int) { state = seed &+ UInt64(stream) &* 0xD1B5_4A32_D192_ED03 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    /// Every index is equally likely, to within one part in 2^64 divided by the count.
    mutating func index(below count: Int) -> Int { Int(next().multipliedFullWidth(by: UInt64(count)).high) }
}

/// What the person kept in one whole month: income less spending.
public struct PastSaving: Sendable, Equatable, Identifiable {
    public let month: Date
    public let saved: Decimal
    public var id: Date { month }
}

/// A cash goal played out many times, each month saving what one of the person's own past months saved.
///
/// The goals take their planned amount from what a month saved. A month that saves less gives less, and later months
/// make up the difference when they can. So no future gets ahead of the plan, and the plan itself is the best case.
public struct GoalForecast: Sendable, Equatable {
    /// Whole months of income and spending needed before past saving says anything about the next months.
    public static let monthsNeeded = 6
    /// How many of the latest months to go by at first.
    public static let usualMonths = 12
    public static let trials = 1000
    /// Plans longer than this aren't simulated.
    public static let longest = 240

    public struct Band: Identifiable, Sendable, Equatable {
        /// Months from now.
        public let id: Int
        /// Eight in ten futures lie between `low` and `high`.
        public let low, middle, high: Decimal
    }

    /// How many futures reach the target by the date the plan gives.
    public let odds: SimulatedOdds
    /// The plan's own finish, in months from now.
    public let planned: Int
    /// The month by which eight in ten futures are there. Nil when that is beyond the months simulated.
    public let likely: Int?
    public let path: [Band]

    /// - Parameters:
    ///   - otherGoals: what the person's other goals take each month, which comes out of the same saving.
    ///   - past: what past months saved. Fewer than `monthsNeeded` gives nil.
    public static func simulate(_ goal: SavingsGoal, otherGoals: Decimal, past: [Decimal], currency: String, seed: UInt64 = 20_260_101) throws -> GoalForecast? {
        guard past.count >= monthsNeeded, let planned = goal.months, planned > 0, planned <= longest, otherGoals >= 0 else { return nil }
        // Whole minor units, so a future that keeps to the plan lands exactly on it.
        let unit = Decimal(sign: .plus, exponent: -CurrencyPrecision.digits(currency), significand: 1)
        func units(_ amount: Decimal) -> Int? {
            let whole = CurrencyPrecision.rounded(amount, currency: currency) / unit
            return abs(whole) < 1_000_000_000_000_000 ? NSDecimalNumber(decimal: whole).intValue : nil
        }
        guard let monthly = units(goal.monthlyContribution), monthly > 0, let others = units(otherGoals), let opening = units(goal.saved),
              let target = units(goal.target) else { return nil }
        let draws = past.compactMap(units)
        guard draws.count == past.count, let worst = draws.min(), let best = draws.max() else { return nil }
        let needed = target - opening, all = monthly + others
        func share(_ paid: Int) -> Int {
            let product = paid.multipliedFullWidth(by: monthly)
            return all.dividingFullWidth(product).quotient
        }

        let months = min(longest, max(planned * 2, planned + 12))
        var reached = [Int](repeating: 0, count: months + 1)
        var byMonth = [[Int]](repeating: [Int](repeating: 0, count: trials), count: months + 1)
        for trial in 0..<trials {
            try Task.checkCancellation()
            var stream = SeededDraws(seed: seed, stream: trial), kept = 0, paid = 0, done = false
            for month in 1...months {
                kept += draws[stream.index(below: draws.count)]
                let pay = max(0, min(kept, all * month - paid))
                paid += pay
                kept -= pay
                let funded = min(needed, share(paid))
                byMonth[month][trial] = funded
                if funded >= needed, !done { reached[month] += 1; done = true }
            }
        }
        let certain = worst >= all || share(max(0, min(all * planned, best * planned))) < needed
        var total = 0, likely: Int?
        for month in 0...months {
            total += reached[month]
            if likely == nil, total * 10 >= trials * 8 { likely = month }
        }
        let path = try byMonth.enumerated().map { month, amounts in
            try Task.checkCancellation()
            let sorted = amounts.sorted()
            func amount(_ index: Int) -> Decimal { Decimal(opening + sorted[index]) * unit }
            return Band(id: month, low: amount(trials / 10 - 1), middle: amount(trials / 2 - 1), high: amount(trials * 9 / 10 - 1))
        }
        return GoalForecast(odds: SimulatedOdds(successes: reached[0...planned].reduce(0, +), trials: trials, certain: certain),
                            planned: planned, likely: likely, path: path)
    }
}

extension LedgerAnalytics {
    /// Income less spending in the last whole months before `date` that have both on record, oldest first.
    /// A month without its income would read as pure loss, so it is left out.
    public func pastSaving(before date: Date, months count: Int = 24) -> [PastSaving] {
        let cash = cashCoverage(through: date)
        return recordedMonths(upTo: date, count: count, through: date).dropFirst().reversed().filter(cash.recordsIncome).map {
            PastSaving(month: $0, saved: cashFlow(containing: $0, through: date).netSavings)
        }
    }
}
