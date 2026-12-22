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

public struct RetirementScenario: Codable, Equatable, Sendable {
    public var years = 25
    public var retirementYears = 30
    public var contribution: Decimal = 500
    public var spending: Decimal = 3000
    public var growth = 4
    public var volatility = 12
    public var feePercent: Decimal?
    public var withdrawalTaxPercent: Decimal?
    public var otherMonthlyIncome: Decimal?
    public var drawRate: Int?
    public var requiredMonthlyWithdrawal: Decimal {
        let tax = withdrawalTaxPercent ?? 0
        guard tax >= 0, tax < 100 else { return .nan }
        return max(0, spending - (otherMonthlyIncome ?? 0)) / (1 - tax / 100)
    }
    public init() {}

    public struct Band: Identifiable, Sendable, Equatable {
        public let id: Int
        public let low, middle, high: Double
    }
    public struct Result: Sendable, Equatable {
        public let path: [Band]
        public let successes: Int
        public let trials: Int
    }

    /// Illustrative real returns. Use the same random draws across edits for meaningful comparisons.
    /// End-of-month cash flows, returns net of proportional fees. Once a withdrawal fails the path stays exhausted.
    public func simulate(start: Decimal) throws -> Result? {
        guard (1...60).contains(years), (1...50).contains(retirementYears), (-5...12).contains(growth),
              (0...40).contains(volatility), start >= 0, start <= 1_000_000_000_000_000,
              contribution >= 0, contribution <= 1_000_000_000, spending > 0, spending <= 1_000_000_000 else { return nil }
        guard (0...100).contains(feePercent ?? 0), (feePercent ?? 0) < 100,
              (0...95).contains(withdrawalTaxPercent ?? 0), (1...10).contains(drawRate ?? 4),
              (0...1_000_000_000).contains(otherMonthlyIncome ?? 0) else { return nil }
        var seed: UInt64 = 314159265
        func uniform() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 12) + 0.5) / 4503599627370496
        }
        let initial = NSDecimalNumber(decimal: start).doubleValue
        let saving = NSDecimalNumber(decimal: contribution).doubleValue
        let withdrawal = NSDecimalNumber(decimal: requiredMonthlyWithdrawal).doubleValue
        let sigma = Double(volatility) / 100 / sqrt(12)
        let fee = NSDecimalNumber(decimal: feePercent ?? 0).doubleValue / 100
        let mu = (log1p(Double(growth) / 100) + log1p(-fee)) / 12 - sigma * sigma / 2
        let trials = 1000
        var balances = Array(repeating: initial, count: trials)
        var path = [Band(id: 0, low: initial, middle: initial, high: initial)]
        var failed = Set<Int>()
        for year in 1...(years + retirementYears) {
            try Task.checkCancellation()
            for _ in 0..<12 {
                try Task.checkCancellation()
                for i in balances.indices {
                    // Always consume the same two draws so changing a plan never shifts other paths.
                    let z = sqrt(-2 * log(uniform())) * cos(2 * Double.pi * uniform())
                    guard !failed.contains(i) else { continue }
                    let value = balances[i] * exp(mu + sigma * z) + (year <= years ? saving : -withdrawal)
                    if value < -0.000001 { failed.insert(i) }
                    balances[i] = max(0, value)
                }
            }
            let sorted = balances.sorted()
            path.append(Band(id: year, low: sorted[99], middle: sorted[499], high: sorted[899]))
        }
        return Result(path: path, successes: trials - failed.count, trials: trials)
    }
}
