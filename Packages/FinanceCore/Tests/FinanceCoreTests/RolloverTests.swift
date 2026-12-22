import Foundation
import Testing
@testable import FinanceCore

private let calendar: Calendar = {
    var value = Calendar(identifier: .gregorian)
    value.timeZone = TimeZone(secondsFromGMT: 0)!
    return value
}()
private func date(_ month: Int, _ day: Int, _ year: Int = 2026) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day))! }
private func month(_ number: Int) -> LedgerMonth { LedgerMonth(date(number, 1), calendar: calendar) }
private func row(_ id: String, _ amount: Decimal, _ on: Date, _ category: String = "Groceries", merchant: String? = nil) -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: "bank", date: on, merchant: merchant ?? "Shop " + id, amount: amount, category: category)
}
private func book(_ rows: [LedgerTransaction], asOf: Date = date(11, 20)) -> LedgerAnalytics {
    LedgerAnalytics(snapshot: .init(accounts: [FinancialAccount(id: "bank", name: "Bank", institution: "", kind: .checking, currency: "USD", balance: 0, asOf: asOf)],
                                    transactions: rows), calendar: calendar)
}
private let groceries = BudgetLimit(category: "Groceries", limit: 500, currency: "USD")
private let today = date(11, 20)

private func standing(_ analytics: LedgerAnalytics, _ budget: BudgetLimit = groceries, _ rollover: BudgetRollover? = nil, in number: Int = 11) throws -> BudgetStanding {
    let end = min(today, date(number + 1, 1).addingTimeInterval(-1))
    return try #require(try analytics.standings(of: [budget], rollovers: rollover.map { [budget.id: $0] } ?? [:], month: date(number, 1), through: end, today: today).first)
}
private func carrying(from number: Int, limit: Decimal = 500) -> BudgetRollover {
    var value = BudgetRollover()
    value.turnOn(from: month(number), limit: limit)
    return value
}

private let steady = [row("a", -400, date(8, 2)), row("b", -550, date(9, 5)), row("c", -430.25, date(10, 9)), row("d", -100, date(11, 3))]

@Test func rolloverCarriesWhatIsLeftAndWhatWasOverspent() throws {
    let analytics = book(steady)
    // August left 100, September went 50 over, October left 69.75.
    let now = try standing(analytics, groceries, carrying(from: 8))
    #expect(now.trail.map(\.left) == [100, -50, 69.75] && now.carried == 119.75)
    #expect(now.room == 619.75 && now.left == 519.75 && now.status == .onTrack(left: 519.75))
    #expect(now.left == now.limit + now.trail.reduce(0) { $0 + $1.limit - $1.spent } - now.activity.spent)
    #expect(try standing(analytics, groceries, carrying(from: 10)).carried == 69.75)
    // The month it starts in, and months before that, stand on their own limit.
    #expect(try standing(analytics, groceries, carrying(from: 11)).carried == 0)
    #expect(try standing(analytics, groceries, carrying(from: 10), in: 9).room == 500)
    // Each month's spending is the same one its own screen shows.
    for (number, item) in zip(8...10, now.trail) { #expect(try standing(analytics, in: number).activity.spent == item.spent) }
}

@Test func withoutRolloverNothingChanges() throws {
    let analytics = book(steady)
    var off = carrying(from: 8)
    off.turnOff()
    for rollover in [nil, off, BudgetRollover()] {
        let now = try standing(analytics, groceries, rollover)
        #expect(now.room == 500 && now.trail.isEmpty && now.left == 400)
        #expect(now.activity == analytics.budgetActivity(category: "Groceries", month: today, through: today))
        #expect(now.status == now.activity.status(limit: 500))
        #expect(try standing(analytics, groceries, rollover, in: 9).limit == 500)
    }
}

@Test func laterCorrectionsFlowThrough() throws {
    let refunded = book(steady + [row("late", 30, date(9, 28))])
    #expect(try standing(refunded, groceries, carrying(from: 8)).carried == 149.75)
    let moved = book(steady.map { $0.id == "b" ? row("b", -550, date(9, 5), "Dining") : $0 })
    #expect(try standing(moved, groceries, carrying(from: 8)).carried == 669.75)
}

@Test func uncoveredMonthsPassTheAmountThrough() throws {
    // Nothing at all is recorded in September, so it says nothing about what was spent.
    let gap = try standing(book(steady.filter { $0.id != "b" }), groceries, carrying(from: 8))
    #expect(gap.trail.map(\.covered) == [true, false, true] && gap.carried == 169.75)
    // A month with other spending and none in this category is a month with its whole limit left.
    let quiet = try standing(book(steady.map { $0.id == "b" ? row("b", -550, date(9, 5), "Dining") : $0 }), groceries, carrying(from: 9))
    #expect(quiet.trail.map(\.left) == [500, 69.75])
    // Records that begin mid-month leave that month out, however early the start is set.
    let late = try standing(book([row("a", -400, date(8, 14))] + steady.dropFirst()), groceries, carrying(from: 1))
    #expect(late.trail.map(\.month) == [date(9, 1), date(10, 1)] && late.carried == 19.75)
    // Records that stop mid-October can't say October is finished.
    let stale = book(steady.filter { $0.id != "d" }, asOf: date(10, 12))
    let unfinished = try standing(stale, groceries, carrying(from: 9))
    #expect(unfinished.trail.map(\.covered) == [true, false] && unfinished.carried == -50)
    #expect(try standing(book([]), groceries, carrying(from: 8)).trail.isEmpty)
}

@Test func aChangedLimitLeavesEarlierMonthsAlone() throws {
    let analytics = book(steady)
    var rollover = carrying(from: 8)
    rollover.changeLimit(from: 500, to: 450, in: month(10))
    rollover.changeLimit(from: 450, to: 600, in: month(11))
    var budget = groceries
    budget.limit = 600
    let now = try standing(analytics, budget, rollover)
    #expect(now.trail.map(\.limit) == [500, 500, 450] && now.carried == 69.75 && now.room == 669.75 && now.limitCanChange)
    // An earlier month shows the limit it had, and that limit can't be dragged.
    let october = try standing(analytics, budget, rollover, in: 10)
    #expect(october.limit == 450 && october.carried == 50 && !october.limitCanChange)
    // Changing today's limit never moves what came in, which is what lets a drag skip the ledger.
    #expect(try standing(analytics, budget, rollover.settled(before: month(11))) == now)
    var other = budget
    other.limit = 50
    #expect(now.with(other).carried == now.carried && now.with(other).left == 50 + now.carried - 100)
    // Putting a limit back in the same month leaves no trace.
    var undone = carrying(from: 8)
    let before = undone
    undone.changeLimit(from: 500, to: 620, in: month(11))
    undone.changeLimit(from: 620, to: 500, in: month(11))
    #expect(undone == before)
}

@Test func aNewBudgetsFirstLimitIsNotHistory() {
    var fresh = BudgetRollover(made: month(11))
    fresh.changeLimit(from: 5000, to: 500, in: month(11))
    #expect(fresh.periods.isEmpty)
    fresh.turnOn(from: month(9), limit: 500)
    fresh.changeLimit(from: 500, to: 450, in: month(11))
    #expect(fresh.parts(in: month(9)) == [.init(limit: 450)])
    fresh.changeLimit(from: 450, to: 480, in: month(12))
    #expect(fresh.parts(in: month(11)) == [.init(limit: 450)] && fresh.parts(in: month(12)) == [.init(limit: 480)])
    fresh.restart(in: month(12), limit: 300)
    #expect(fresh.start == month(12) && fresh.periods.count == 1)
}

@Test func usedUpRoomReadsAsOver() throws {
    let spent = try standing(book([row("a", -1300, date(10, 2)), row("z", -1, date(11, 2), "Dining")]), groceries, carrying(from: 10))
    #expect(spent.room == -300 && spent.activity.spent == 0 && spent.status == .over(by: 300) && spent.fraction > 1)
}

@Test func movingLimitsUsesTheMonthsRoom() throws {
    let analytics = book(steady), dining = BudgetLimit(category: "Dining", limit: 200, currency: "USD")
    func move(_ amount: Decimal, _ carried: Decimal) -> [BudgetLimit]? {
        analytics.movingLimit(amount, from: groceries.id, to: dining.id, in: [groceries, dining], month: today, through: today, carried: [groceries.id: carried])
    }
    #expect(move(420, 0) == nil && move(420, 119.75)?.map(\.limit) == [80, 620])
    #expect(move(350, -100) == nil && move(300, -100) != nil)
    // Room carried in can't be moved for good: the limit itself has to stay above zero.
    #expect(move(500, 119.75) == nil)
}

@Test func combinedBudgetsKeepWhatEachHadLeft() throws {
    let dining = BudgetLimit(category: "Dining", limit: 200, currency: "USD")
    let analytics = book(steady + [row("e", -150, date(9, 8), "Dining"), row("f", -260, date(10, 8), "Dining"), row("g", -90, date(9, 9), "Coffee"),
                                   row("h", -40, date(11, 8), "Coffee")])
    let own = carrying(from: 8), other = carrying(from: 9, limit: 200)
    let apart = try standing(analytics, groceries, own).carried + standing(analytics, dining, other).carried
    let food = BudgetLimit(id: groceries.id, category: "Food", limit: 700, currency: "USD")
    let combined = BudgetRollover.combining([(groceries, own), (dining, other)], limit: 700, in: month(11))
    let now = try standing(analytics, food, combined)
    // The coffee no budget covered in September never becomes overspending, and November counts all of Food.
    #expect(now.carried == apart && apart == 109.75 && now.activity.spent == 140 && now.left == 669.75)
    // Only the budgets that carried bring anything in.
    let one = BudgetRollover.combining([(groceries, own), (dining, nil)], limit: 700, in: month(11))
    #expect(try standing(analytics, food, one).carried == 119.75)
    #expect(BudgetRollover.combining([(groceries, nil), (dining, nil)], limit: 700, in: month(11)).isOn == false)
    // A rename reaches the old names, and a month after the change is judged as one budget.
    var renamed = combined
    renamed.rename("Dining", to: "Eating out")
    #expect(renamed.parts(in: month(10))?.compactMap(\.category) == ["Groceries", "Eating out"])
    #expect(renamed.parts(in: month(12)) == [.init(limit: 700)])
}

@Test func rolloverSurvivesSavingAndOlderDocuments() throws {
    var rollover = carrying(from: 8)
    rollover.changeLimit(from: 500, to: Decimal(string: "612.35")!, in: month(11))
    #expect(try JSONDecoder().decode(BudgetRollover.self, from: JSONEncoder().encode(rollover)) == rollover)
    #expect(try JSONDecoder().decode(BudgetRollover.self, from: Data("{}".utf8)) == BudgetRollover())
    #expect(month(12).adding(1).start(in: calendar) == date(1, 1, 2027))
}

// MARK: One number for the month

private let mixed: [LedgerTransaction] = (6...11).flatMap { number -> [LedgerTransaction] in
    [row("rent\(number)", -1500, date(number, 1), "Housing", merchant: "Parkside"),
     row("gym\(number)", -45, date(number, 7), "Health", merchant: "Movement Club"),
     row("food\(number)", -Decimal(300 + number * 10), date(number, 9)),
     row("pills\(number)", -Decimal(20 + number), date(number, 12), "Health", merchant: "Pharmacy \(number)"),
     row("pay\(number)", 4000, date(number, 1), "Income"),
     row("move\(number)", -900, date(number, 15), "Transfer")]
} + [row("back", 25, date(11, 14)), row("fix", 5, date(11, 16), "Health", merchant: "Movement Club")]

@Test func billsAndFlexibleSpendingAddUpToTheMonth() {
    let analytics = book(mixed)
    for number in 6...11 {
        let end = min(today, date(number + 1, 1).addingTimeInterval(-1)), whole = analytics.cashFlow(containing: date(number, 1), through: end)
        let split = analytics.flexibleMonth(date(number, 1), through: end)
        #expect(split.total == whole.netSpending && split.activity.spent == split.flexible.reduce(0) { $0 + $1.amount })
        #expect(split.pace.spent == split.activity.spent)
        #expect(split.activity.rows.count + split.billRows.count == whole.transactions.filter { !CashTotals.isIncome($0) }.count)
        #expect(Set(split.activity.rows.map(\.id)).isDisjoint(with: split.billRows.map(\.id)))
    }
    // Rent is a bill by category; the gym by its schedule, with its refund. Food, the pharmacy and the transfer are not.
    let now = analytics.flexibleMonth(today, through: today)
    #expect(now.billsSpent == 1540 && now.activity.spent == 410 - 25 + 31)
    // Before the third charge there was no schedule to read, so the first months count it as flexible.
    #expect(analytics.flexibleMonth(date(7, 1), through: date(7, 31)).billsSpent == 1500)
}

@Test func thePersonDecidesWhatIsABill() throws {
    let analytics = book(mixed)
    var rule = FlexibleRule(limit: 900)
    rule.count("Groceries", asBills: true)
    rule.count("Housing", asBills: false)
    let now = analytics.flexibleMonth(today, through: today, rule: rule)
    #expect(now.bills.contains { $0.category == "Groceries" } && now.flexible.contains { $0.category == "Housing" })
    #expect(now.total == analytics.cashFlow(containing: today, through: today).netSpending)
    let gym = try #require(analytics.recurring(asOf: today).first { $0.merchant == "Movement Club" })
    #expect(analytics.flexibleMonth(today, through: today, notBills: [gym.id]).billsSpent == 1500)
    rule.count("Groceries", asBills: false)
    #expect(!rule.asBills.contains("groceries") && rule.asFlexible == ["groceries", "housing"])
    rule.rename("Groceries", to: "Food shop")
    #expect(rule.asFlexible == ["food shop", "housing"])
    #expect(try JSONDecoder().decode(FlexibleRule.self, from: JSONEncoder().encode(rule)) == rule)
}

@Test func flexiblePerDayAndSuggestion() throws {
    let analytics = book(mixed)
    let now = analytics.flexibleMonth(today, through: today)
    // 484 left over the 11 days from the 20th to the 30th.
    #expect(now.perDay(limit: 900, currency: "USD") == 44)
    #expect(now.perDay(limit: 416, currency: "USD") == nil)
    let found = try #require(analytics.suggestedFlexible(asOf: today))
    #expect(found.months.map(\.month) == (6...10).map { date($0, 1) })
    // Each month it rests on is that month's own flexible spending.
    for item in found.months {
        let end = calendar.date(byAdding: .month, value: 1, to: item.month)!.addingTimeInterval(-1)
        #expect(analytics.flexibleMonth(item.month, through: end).activity.spent == item.spent)
    }
    #expect(found.typical == found.months.map(\.spent).sorted()[2] && found.suggested >= found.typical)
    #expect(analytics.suggestedFlexible(asOf: date(8, 20)) == nil)
}
