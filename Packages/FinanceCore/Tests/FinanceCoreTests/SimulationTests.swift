import Foundation
import Testing
@testable import FinanceCore

@Test func oddsNeverRoundToCertain() {
    #expect(SimulatedOdds(successes: 3, trials: 1000).text == "less than 1%")
    #expect(SimulatedOdds(successes: 0, trials: 1000).text == "less than 1%")
    #expect(SimulatedOdds(successes: 997, trials: 1000).text == "more than 99%")
    #expect(SimulatedOdds(successes: 1000, trials: 1000).text == "more than 99%")
    #expect(SimulatedOdds(successes: 834, trials: 1000).text == "~83%")
    #expect(SimulatedOdds(successes: 0, trials: 1000, certain: true).text == "0%")
    #expect(SimulatedOdds(successes: 1000, trials: 1000, certain: true).text == "100%")
}

private func scenario(_ change: (inout RetirementScenario) -> Void = { _ in }) -> RetirementScenario {
    var plan = RetirementScenario.standard
    plan.years = 20
    plan.retirementYears = 25
    plan.contribution = 900
    plan.spending = 3500
    change(&plan)
    return plan
}

@Test func withoutVariationEveryFutureIsTheSingleLine() throws {
    let plan = scenario { $0.variation = 0 }
    let result = try #require(try plan.simulate(start: 120_000))
    #expect(result.path.count == 46)
    #expect(result.path.allSatisfy { $0.low == $0.steady && $0.middle == $0.steady && $0.high == $0.steady })
    #expect(result.odds.certain && (result.steadyRunsOut == nil) == (result.odds.share == 1))
    // The single line itself, worked out by the closed formula for equal deposits.
    let growth: Double = pow(1.09 / 1.031, 1.0 / 12)
    let whole: Double = pow(growth, 240)
    let expected: Double = 120_000 * whole + 900 * (whole - 1) / (growth - 1)
    #expect(abs(result.path[20].steady / expected - 1) < 1e-9)
    // It doesn't depend on the variation.
    #expect(try scenario().simulate(start: 120_000)?.path.map(\.steady) == result.path.map(\.steady))
}

@Test func moreVariationWidensTheRange() throws {
    let widths = try [0, 5, 12, 20, 30].map { percent -> Double in
        let result = try #require(try scenario { $0.variation = Decimal(percent) }.simulate(start: 120_000))
        #expect(result.path.allSatisfy { $0.low <= $0.middle && $0.middle <= $0.high })
        return log(result.path[20].high / result.path[20].low)
    }
    #expect(widths[0] == 0 && zip(widths, widths.dropFirst()).allSatisfy { $0 < $1 })
}

@Test func impossibleAndCertainRetirements() throws {
    let impossible = try #require(try scenario { $0.contribution = 0 }.simulate(start: 0))
    #expect(impossible.odds.text == "0%" && impossible.steadyRunsOut == 21)
    let covered = try #require(try scenario { $0.otherMonthlyIncome = 3500 }.simulate(start: 0))
    #expect(covered.odds.text == "100%")
    // Overwhelming, but returns vary, so it is never written as certain.
    #expect(try scenario { $0.spending = 1 }.simulate(start: 10_000_000)?.odds.text == "more than 99%")
    #expect(try scenario { $0.contribution = 1; $0.spending = 100_000 }.simulate(start: 1)?.odds.text == "less than 1%")
    let a = try scenario().simulate(start: 120_000), b = try scenario().simulate(start: 120_000)
    #expect(a == b)
}

@Test func inflationComesOffTheReturn() throws {
    // 4% after inflation, saved before inflation had its own figure, is the same plan as 4% with none.
    let saved = try JSONDecoder().decode(RetirementScenario.self, from: Data(#"{"years":10,"retirementYears":5,"contribution":100,"spending":500,"growth":4,"volatility":12}"#.utf8))
    #expect(saved.averageReturn == 4 && saved.variation == 12 && saved.inflation == 0)
    var same = saved
    same.averageReturn = Decimal(string: "9.2")!
    same.inflation = 5
    let left = try #require(try saved.simulate(start: 5000)), right = try #require(try same.simulate(start: 5000))
    #expect(zip(left.path, right.path).allSatisfy { abs($0.steady - $1.steady) <= 1e-6 * max(1, $0.steady) })
    #expect(try JSONDecoder().decode(RetirementScenario.self, from: JSONEncoder().encode(same)) == same)
    var wrong = saved
    wrong.inflation = 40
    #expect(try wrong.simulate(start: 5000) == nil)
}

private let trip = SavingsGoal(name: "Trip", target: 3000, saved: 600, monthlyContribution: 200)
private func forecast(_ goal: SavingsGoal = trip, others: Decimal = 0, past: [Decimal]) throws -> GoalForecast? {
    try GoalForecast.simulate(goal, otherGoals: others, past: past, currency: "USD")
}

@Test func steadySavingIsExactlyThePlan() throws {
    let result = try #require(try forecast(past: Array(repeating: 200, count: 6)))
    #expect(result.planned == 12 && result.likely == 12 && result.odds.text == "100%")
    for band in result.path {
        let line: Decimal = min(3000, 600 + Decimal(band.id) * 200)
        #expect([band.low, band.middle, band.high] == [line, line, line])
    }
    // Two goals sharing the same saving each keep to their own plan, to the cent.
    let odd = SavingsGoal(name: "Bike", target: 1000, saved: 0, monthlyContribution: Decimal(string: "33.33")!)
    let shared = try #require(try forecast(odd, others: 450, past: Array(repeating: Decimal(string: "483.33")!, count: 8)))
    #expect(shared.path[7].low == Decimal(string: "233.31")! && shared.odds.text == "100%" && shared.planned == odd.months)
}

@Test func impossibleAndUncertainGoals() throws {
    #expect(try forecast(past: [100, 90, 80, 100, 60, 100])?.odds.text == "0%")
    #expect(try forecast(past: [-50, -20, 0, -5, -9, -100])?.odds.text == "0%")
    #expect(try forecast(past: [100, 90, 80, 100, 60, 100])?.likely == nil)
    // One month in eight costs more than the next can make up; the rest leave plenty.
    let past: [Decimal] = [700, 650, -900, 720, 610, 690, 640, 700]
    let result = try #require(try forecast(past: past))
    #expect(!result.odds.certain && result.odds.share > 0.5 && result.odds.share < 1)
    #expect(try forecast(past: past) == result)
    #expect(result.path.allSatisfy { $0.low <= $0.middle && $0.middle <= $0.high && $0.high <= trip.target })
    // No future gets ahead of the plan, and money already saved never falls.
    for band in result.path {
        let line: Decimal = 600 + Decimal(band.id) * 200
        #expect(band.high <= line && band.low >= 600)
    }
    // Other goals taking from the same saving can only lower the odds.
    let crowded = try #require(try forecast(others: 350, past: past))
    #expect(crowded.odds.successes < result.odds.successes)
    #expect(try #require(result.likely) >= result.planned)
}

@Test func goalsWithoutEnoughToGoOnAreNotSimulated() throws {
    #expect(try forecast(past: [200, 200, 200, 200, 200]) == nil)
    #expect(try forecast(SavingsGoal(name: "", target: 100, saved: 100, monthlyContribution: 5), past: Array(repeating: 9, count: 9)) == nil)
    #expect(try forecast(SavingsGoal(name: "", target: 100, saved: 0, monthlyContribution: 0), past: Array(repeating: 9, count: 9)) == nil)
}

@Test func pastSavingLeavesOutMonthsItCannotJudge() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func day(_ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: day))! }
    func row(_ month: Int, _ on: Int, _ amount: Decimal, _ category: String, account: String = "bank") -> LedgerTransaction {
        LedgerTransaction(id: "\(month)-\(on)-\(category)", accountID: account, date: day(month, on), merchant: "M", amount: amount, category: category)
    }
    var rows = [row(3, 20, 3000, "Income")]
    for month in 4...10 where month != 7 { rows += [row(month, 1, 3000, "Income"), row(month, 9, -Decimal(2000 + month), "Dining"), row(month, 12, -500, "Transfer")] }
    rows += [row(7, 9, -2000, "Dining", account: "card"), row(11, 1, 3000, "Income")]
    let account = FinancialAccount(id: "bank", name: "Bank", institution: "", kind: .checking, currency: "USD", balance: 0, asOf: day(11, 20))
    let card = FinancialAccount(id: "card", name: "Card", institution: "", kind: .credit, currency: "USD", balance: 0, asOf: day(11, 20))
    let past = LedgerAnalytics(snapshot: .init(accounts: [account, card], transactions: rows), calendar: calendar).pastSaving(before: day(11, 20))
    // March starts late, July has nothing from the account pay goes to and November is still running.
    #expect(past.map(\.month) == [4, 5, 6, 8, 9, 10].map { day($0, 1) })
    #expect(past.map(\.saved) == [4, 5, 6, 8, 9, 10].map { 1000 - Decimal($0) })
}
