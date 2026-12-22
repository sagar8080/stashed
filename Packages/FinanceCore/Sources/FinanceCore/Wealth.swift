import Foundation

/// Positions explain a reported balance. They never become additional ledger postings.
public struct Position: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let accountID: String
    public let symbol: String
    public let currency: String
    public let units: Decimal
    public let price: Decimal
    public let value: Decimal
    public let basis: Decimal?
    public let date: Date
    public let linked: Bool
    public var gain: Decimal? { basis.map { value - $0 } }

    public init?(id: String, accountID: String, symbol: String, currency: String, units: Decimal,
                 price: Decimal, basis: Decimal?, date: Date, reported: Decimal? = nil) {
        let label = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CurrencyPrecision.isValid(currency), units * price <= 1_000_000_000_000_000,
              !id.isEmpty, !accountID.isEmpty, !label.isEmpty, label.count <= 80,
              !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              units > 0, units <= 1_000_000_000_000, price >= 0, price <= 1_000_000_000,
              (basis ?? 0) >= 0, (basis ?? 0) <= 1_000_000_000_000_000,
              (reported ?? 0) >= 0, (reported ?? 0) <= 1_000_000_000_000_000 else { return nil }
        self.id = id
        self.accountID = accountID
        self.symbol = label
        self.currency = currency.uppercased()
        self.units = units
        self.price = price
        self.date = date
        self.basis = basis.map { CurrencyPrecision.rounded($0, currency: currency) }
        self.value = CurrencyPrecision.rounded(reported ?? units * price, currency: currency)
        linked = reported != nil
    }
}

/// A plan for living off investments, played out many times.
///
/// Amounts are in today's money: a year's return is its average less inflation. Defaults for the return, how much it
/// varies and inflation come from one published record over the same years. See `standard`.
public struct RetirementScenario: Codable, Equatable, Sendable {
    public var years = 25
    public var retirementYears = 30
    public var contribution: Decimal = 500
    public var spending: Decimal = 3000
    /// Whole percents, as first saved: growth after inflation, and volatility. The three below replace them once set.
    public var growth = 4
    public var volatility = 12
    public var feePercent: Decimal?
    public var withdrawalTaxPercent: Decimal?
    public var otherMonthlyIncome: Decimal?
    public var drawRate: Int?
    var returnPercent: Decimal?
    var variationPercent: Decimal?
    var inflationPercent: Decimal?

    /// The average yearly return in percent, before inflation and fees. A plan saved before inflation had its own
    /// figure holds growth after inflation, and its inflation is 0, which comes to the same.
    public var averageReturn: Decimal { get { returnPercent ?? Decimal(growth) } set { returnPercent = newValue } }
    /// How far a typical year lands from the average, in percent (one standard deviation).
    public var variation: Decimal { get { variationPercent ?? Decimal(volatility) } set { variationPercent = newValue } }
    public var inflation: Decimal { get { inflationPercent ?? 0 } set { inflationPercent = newValue } }

    public var requiredMonthlyWithdrawal: Decimal {
        let tax = withdrawalTaxPercent ?? 0
        guard tax >= 0, tax < 100 else { return .nan }
        return max(0, spending - (otherMonthlyIncome ?? 0)) / (1 - tax / 100)
    }
    public init() {}

    /// 60% US shares (S&P 500) and 40% US 10-year Treasury bonds, rebalanced yearly, 1928 to 2025: an average of 9.0% a
    /// year, varying by 12.1%, with 3.1% inflation. After inflation the average was 5.9% and the variation 12.4%.
    /// Worked out from Aswath Damodaran, NYU Stern, "Historical Returns on Stocks, Bonds and Bills", read December 22, 2026:
    /// https://pages.stern.nyu.edu/~adamodar/New_Home_Page/datafile/histretSP.html
    public static let standard: RetirementScenario = {
        var plan = RetirementScenario()
        plan.averageReturn = 9
        plan.variation = 12
        plan.inflation = Decimal(sign: .plus, exponent: -1, significand: 31)
        return plan
    }()

    public struct Band: Identifiable, Sendable, Equatable {
        public let id: Int
        public let low, middle, high: Double
        /// The single line: the same plan with every year exactly average.
        public let steady: Double
    }
    public struct Result: Sendable, Equatable {
        public let path: [Band]
        public let odds: SimulatedOdds
        /// The year in which the single line runs out, or nil when it lasts.
        public let steadyRunsOut: Int?
        public var successes: Int { odds.successes }
        public var trials: Int { odds.trials }
    }

    /// Illustrative returns after inflation. Use the same random draws across edits for meaningful comparisons.
    /// End-of-month cash flows, returns net of proportional fees. Once a withdrawal fails the path stays exhausted.
    public func simulate(start: Decimal) throws -> Result? {
        guard (1...60).contains(years), (1...50).contains(retirementYears), (-20...30).contains(averageReturn),
              (0...60).contains(variation), (-5...20).contains(inflation), start >= 0, start <= 1_000_000_000_000_000,
              contribution >= 0, contribution <= 1_000_000_000, spending > 0, spending <= 1_000_000_000 else { return nil }
        guard (0...100).contains(feePercent ?? 0), (feePercent ?? 0) < 100,
              (0...95).contains(withdrawalTaxPercent ?? 0), (1...10).contains(drawRate ?? 4),
              (0...1_000_000_000).contains(otherMonthlyIncome ?? 0) else { return nil }
        var seed: UInt64 = 314159265
        func uniform() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 12) + 0.5) / 4503599627370496
        }
        func number(_ amount: Decimal) -> Double { NSDecimalNumber(decimal: amount).doubleValue }
        let initial = number(start), saving = number(contribution), withdrawal = number(requiredMonthlyWithdrawal)
        let sigma = number(variation) / 100 / sqrt(12)
        let drift = (log1p(number(averageReturn) / 100) - log1p(number(inflation) / 100) + log1p(-number(feePercent ?? 0) / 100)) / 12
        let mu = drift - sigma * sigma / 2
        let trials = 1000
        // The single line takes the same steps as a simulated path, so without variation the two are one.
        let steadyFactor = exp(drift)
        var steady = initial, steadyRunsOut: Int?
        var balances = Array(repeating: initial, count: trials)
        var path = [Band(id: 0, low: initial, middle: initial, high: initial, steady: initial)]
        var failed = [Bool](repeating: false, count: trials)
        for year in 1...(years + retirementYears) {
            let flow = year <= years ? saving : -withdrawal
            for _ in 0..<12 {
                try Task.checkCancellation()
                if steadyRunsOut == nil {
                    let value = steady * steadyFactor + flow
                    if value < -0.000001 { steadyRunsOut = year }
                    steady = max(0, value)
                }
                for i in 0..<trials {
                    // Always consume the same two draws so changing a plan never shifts other paths.
                    let first = uniform(), second = uniform()
                    if failed[i] { continue }
                    let factor = sigma == 0 ? steadyFactor : exp(mu + sigma * (sqrt(-2 * log(first)) * cos(2 * Double.pi * second)))
                    let value = balances[i] * factor + flow
                    if value < -0.000001 { failed[i] = true }
                    balances[i] = max(0, value)
                }
            }
            let sorted = balances.sorted()
            path.append(Band(id: year, low: sorted[99], middle: sorted[499], high: sorted[899], steady: steady))
        }
        // Certain only where no return could change the answer: none vary, nothing is ever withdrawn, or there is nothing to draw on.
        let certain = variation == 0 || withdrawal == 0 || (initial == 0 && saving == 0)
        return Result(path: path, odds: SimulatedOdds(successes: failed.count { !$0 }, trials: trials, certain: certain), steadyRunsOut: steadyRunsOut)
    }
}
