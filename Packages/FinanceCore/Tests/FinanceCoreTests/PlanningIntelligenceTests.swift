import Foundation
import Testing
@testable import FinanceCore

private let calendar: Calendar = {
    var value = Calendar(identifier: .gregorian)
    value.timeZone = TimeZone(secondsFromGMT: 0)!
    return value
}()

/// `date(11, 3)` is in 2026; `date(2027, 1, 12)` names the year.
private func date(_ a: Int, _ b: Int, _ c: Int? = nil) -> Date {
    calendar.date(from: c.map { DateComponents(year: a, month: b, day: $0) } ?? DateComponents(year: 2026, month: a, day: b))!
}

private func account(_ id: String = "bank", kind: AccountKind = .checking, balance: Decimal = 100) -> FinancialAccount {
    FinancialAccount(id: id, name: id, institution: "Test", kind: kind, currency: "USD", balance: balance, asOf: date(12, 1))
}

private func row(_ id: String, _ amount: Decimal, on date: Date, accountID: String = "bank",
                 merchant: String = "Test", category: String = "Utilities", pending: Bool = false) -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: accountID, date: date, merchant: merchant, amount: amount, category: category, isPending: pending)
}

private func analytics(_ rows: [LedgerTransaction], accounts: [FinancialAccount] = [account()]) -> LedgerAnalytics {
    LedgerAnalytics(snapshot: .init(accounts: accounts, transactions: rows), calendar: calendar)
}

// MARK: Recurring

@Test func recurringFindsYearlyFromTwoQuarterlyAndTwiceMonthly() throws {
    let rows = [
        row("y1", -99, on: date(2025, 12, 20), merchant: "Domain Renewal"),
        row("y2", -109, on: date(12, 19), merchant: "Domain Renewal"),
        // Two purchases a year apart at different prices aren't a renewal.
        row("g1", -80, on: date(2025, 12, 10), merchant: "Gift Shop", category: "Shopping"),
        row("g2", -95, on: date(2026, 12, 10), merchant: "Gift Shop", category: "Shopping"),
        row("q1", -45, on: date(4, 12), merchant: "Water Co"), row("q2", -47, on: date(7, 12), merchant: "Water Co"),
        row("q3", -46, on: date(10, 12), merchant: "Water Co"),
        row("s1", -300, on: date(10, 1), merchant: "Loan Co"), row("s2", -300, on: date(10, 15), merchant: "Loan Co"),
        row("s3", -300, on: date(11, 1), merchant: "Loan Co"), row("s4", -300, on: date(11, 15), merchant: "Loan Co"),
        // Every two weeks on a Friday stays fortnightly.
        row("f1", -20, on: date(10, 23), merchant: "Cleaner"), row("f2", -20, on: date(11, 6), merchant: "Cleaner"),
        row("f3", -20, on: date(11, 20), merchant: "Cleaner"), row("f0", -20, on: date(10, 9), merchant: "Cleaner"),
    ]
    let found = Dictionary(uniqueKeysWithValues: analytics(rows).recurring(asOf: date(11, 25)).map { ($0.merchant, $0) })
    #expect(found["Gift Shop"] == nil)
    #expect(found["Water Co"]?.frequency == .quarterly)
    #expect(found["Water Co"]?.nextDate == date(2027, 1, 12))
    let loan = try #require(found["Loan Co"])
    #expect(loan.frequency == .semimonthly && loan.occurrences == 4)
    #expect(loan.nextDate == date(12, 1))
    #expect(loan.following(date(12, 1), calendar: calendar) == date(12, 15))
    #expect(loan.monthlyCost == 600)
    #expect(found["Cleaner"]?.frequency == .fortnightly)

    // The yearly charge is known once its second year posts.
    let later = analytics(rows).recurring(asOf: date(12, 21))
    let domain = try #require(later.first { $0.merchant == "Domain Renewal" })
    #expect(domain.frequency == .annually && domain.occurrences == 2)
    #expect(domain.nextDate == date(2027, 12, 19))
    #expect(analytics(rows).renewals(asOf: date(12, 21), within: 30).map(\.merchant) == ["Water Co"])
}

@Test func lapsedRecurringSeparatesLateFromStoppedAndTrustsPending() throws {
    func monthly(_ merchant: String, _ months: [Int], day: Int = 3) -> [LedgerTransaction] {
        months.map { row(merchant + String($0), -15, on: date($0, day), merchant: merchant, category: "Subscriptions") }
    }
    var rows = monthly("Late Co", [8, 9, 10]) + monthly("Gone Co", [6, 7, 8]) + monthly("Old Co", [1, 2, 3]) + monthly("Fine Co", [9, 10, 11], day: 20)
        + monthly("Pending Co", [8, 9, 10])
    rows.append(row("p", -15, on: date(11, 4), merchant: "Pending Co", category: "Subscriptions", pending: true))
    let lapses = Dictionary(uniqueKeysWithValues: analytics(rows).lapsedRecurring(asOf: date(11, 20)).map { ($0.payment.merchant, $0) })
    #expect(Set(lapses.keys) == ["Late Co", "Gone Co"])
    #expect(lapses["Late Co"]?.kind == .late)
    #expect(lapses["Late Co"]?.missed == 1)
    #expect(lapses["Late Co"]?.payment.nextDate == date(11, 3))
    #expect(lapses["Gone Co"]?.kind == .stopped)
    #expect(lapses["Gone Co"]?.missed == 3)
    // Inside the grace days nothing is late yet.
    #expect(analytics(rows).lapsedRecurring(asOf: date(11, 6)).map(\.payment.merchant) == ["Gone Co"])
}

// MARK: Why spending changed

@Test func spendingChangeSplitsCountFromPriceAndNamesMerchants() throws {
    let rows = [
        row("a1", -10, on: date(10, 2), merchant: "Cafe One", category: "Dining"), row("a2", -10, on: date(10, 9), merchant: "Cafe One", category: "Dining"),
        row("a3", -40, on: date(10, 20), merchant: "Old Bistro", category: "Dining"),
        row("b1", -12, on: date(11, 2), merchant: "Cafe One", category: "Dining"), row("b2", -12, on: date(11, 9), merchant: "Cafe One", category: "Dining"),
        row("b3", -12, on: date(11, 16), merchant: "Cafe One", category: "Dining"), row("b4", -84, on: date(11, 20), merchant: "New Grill", category: "Dining"),
        row("r1", -1200, on: date(10, 1), merchant: "Landlord", category: "Housing"), row("r2", -1200, on: date(11, 1), merchant: "Landlord", category: "Housing"),
        row("g1", -90, on: date(10, 5), merchant: "Market", category: "Groceries"), row("g2", -60, on: date(11, 5), merchant: "Market", category: "Groceries"),
        row("g3", 20, on: date(11, 6), merchant: "Market", category: "Groceries"),
        row("pay", 3000, on: date(11, 1), merchant: "Payroll", category: "Income"),
    ]
    let change = analytics(rows).spendingChange(from: DateInterval(start: date(10, 1), end: date(11, 1)),
                                                to: DateInterval(start: date(11, 1), end: date(12, 1)))
    #expect(change.spentBefore == 1350 && change.spentAfter == 1360)
    #expect(change.categories.map(\.category) == ["Dining", "Groceries"])
    #expect(change.categories.reduce(0) { $0 + $1.change } == change.change)
    let dining = try #require(change.categories.first)
    #expect(dining.change == 60)
    // One more purchase at October's average of 20, and 40 from higher prices.
    #expect(dining.fromCount == 20 && dining.fromPrice == 40)
    #expect(dining.drivers.map(\.merchant) == ["New Grill", "Old Bistro", "Cafe One"])
    #expect(dining.drivers.map(\.kind) == [.new, .gone, .more])
    #expect(change.categories[1].change == -50)
    #expect(change.incomeAfter == 3000)
}

@Test func monthChangeComparesTheSameNumberOfDays() throws {
    let rows = [
        row("o1", -50, on: date(10, 5), category: "Dining"), row("o2", -500, on: date(10, 25), category: "Dining"),
        row("n1", -80, on: date(11, 5), category: "Dining"),
    ]
    let change = try #require(analytics(rows).monthChange(containing: date(11, 10), through: date(11, 10)))
    #expect(change.before == DateInterval(start: date(10, 1), end: date(10, 11)))
    #expect(change.spentBefore == 50 && change.spentAfter == 80)
    let whole = try #require(analytics(rows).monthChange(containing: date(11, 10), through: date(12, 5)))
    #expect(whole.spentBefore == 550)
}

// MARK: Suggested budgets

@Test func budgetSuggestionsUseWholeMonthsAndQuestionOnlyLimitsThatMiss() throws {
    var rows: [LedgerTransaction] = []
    let groceries: [Decimal] = [410, 380, 455, 430, 390, 620]
    for (index, amount) in groceries.enumerated() {
        let month = 5 + index
        rows.append(row("g\(month)", -amount, on: date(month, 4), category: "Groceries"))
        rows.append(row("d\(month)", -Decimal(180 + index * 10), on: date(month, 9), category: "Dining"))
        rows.append(row("s\(month)", -30, on: date(month, 12), category: "Subscriptions"))
    }
    rows.append(row("once", -900, on: date(7, 2), category: "Travel"))
    rows.append(row("now", -999, on: date(11, 20), category: "Groceries"))
    let budgets = [BudgetPlan(category: "Dining", limit: 150), BudgetPlan(category: "subscriptions", limit: 100)]
    let found = analytics(rows).suggestedBudgets(asOf: date(11, 20), budgets: budgets)
    // May starts on the 4th, so it isn't a whole month; November isn't over.
    #expect(found.first?.months == [380, 455, 430, 390, 620])
    #expect(found.map(\.category) == ["Groceries", "Dining", "subscriptions"])
    #expect(found[0].reason == BudgetSuggestion.Reason.noBudget)
    #expect(found[0].typical == 430 && found[0].suggested == 430)
    #expect(found[1].reason == BudgetSuggestion.Reason.oftenOver(months: 5, of: 5))
    #expect(found[1].suggested == 210 && found[1].current == 150)
    #expect(found[2].reason == BudgetSuggestion.Reason.alwaysUnder(highest: 30))
    #expect(found[2].suggested == 30)
    #expect(analytics(rows).suggestedBudgets(asOf: date(8, 20)).isEmpty)
}

// MARK: Debt

@Test func payoffPlansCompareStrategiesWithExactInterest() throws {
    let debts = [
        Debt(id: "store", name: "Store card", balance: 500, apr: 12, minimumPayment: 25),
        Debt(id: "visa", name: "Visa", balance: 3000, apr: 24, minimumPayment: 60, creditLimit: 5000),
    ]
    #expect(debts[1].utilization == Decimal(string: "0.6"))
    #expect(debts[1].monthlyInterest == 60)
    let plans = DebtPlanner.compare(debts, monthlyPayment: 400, from: date(12, 1), calendar: calendar)
    let minimums = plans[0], avalanche = plans[1], snowball = plans[2]
    // Visa's minimum equals its interest, so minimums never clear it.
    #expect(minimums.months == nil && minimums.debts.first { $0.id == "store" }?.months == 23)
    #expect(avalanche.monthlyPayment == 400)
    #expect(avalanche.debts.first { $0.id == "visa" }?.firstPayment == 375)
    #expect(snowball.debts.first { $0.id == "store" }?.firstPayment == 340)
    let months = try #require(avalanche.months)
    #expect(months == 10 && avalanche.payoffDate == date(2027, 10, 1))
    #expect(avalanche.totalInterest < snowball.totalInterest)
    #expect(avalanche.balances.last == 0 && avalanche.balances.count == months)
    // Every cent paid is principal or interest.
    #expect(Decimal(months - 1) * 400 < 3500 + avalanche.totalInterest && 3500 + avalanche.totalInterest <= Decimal(months) * 400)

    let ledger = LedgerSnapshot(accounts: [account("visa", kind: .credit, balance: -3000), account("paid", kind: .credit, balance: 0)],
                                transactions: [row("i1", -58, on: date(11, 28), accountID: "visa", merchant: "INTEREST CHARGE ON PURCHASES", category: "Fees"),
                                               row("i2", -40, on: date(11, 2), accountID: "visa", merchant: "Shop", category: "Shopping")])
    let terms = [DebtTerms(accountID: "visa", apr: 24, minimumPayment: 60), DebtTerms(accountID: "paid", apr: 20, minimumPayment: 25)]
    #expect(DebtPlanner.debts(in: ledger, terms: terms).map(\.balance) == [3000])
    let charged = LedgerAnalytics(snapshot: ledger, calendar: calendar).interestCharged(accountID: "visa", from: date(1, 1), to: date(12, 1))
    #expect(charged.total == 58 && charged.rows.map(\.id) == ["i1"])
}

// MARK: Receipts

@Test func receiptsReadTotalDateAndMerchantThenFindTheCharge() throws {
    let receipt = ReceiptParser.parse(lines: [
        "BLUE BOTTLE COFFEE", "300 Webster St, Oakland CA 94607", "11/14/2026 10:42 AM",
        "Latte 5.50", "Croissant 4.25", "Subtotal 9.75", "Tax 0.98", "Total 10.73", "Visa XXXX1234 10.73", "Change 0.00",
    ], calendar: calendar)
    #expect(receipt.merchant == "Blue Bottle Coffee")
    #expect(receipt.date == date(11, 14))
    #expect(receipt.total == Decimal(string: "10.73"))
    #expect(receipt.items?.map(\.name) == ["Latte", "Croissant", "Tax"])
    #expect(receipt.items?.reduce(Decimal.zero, { $0 + $1.amount }) == receipt.total)
    #expect(ReceiptParser.parse(lines: ["Corner Diner", "14 Nov 2026", "Burger 18.00", "TOTAL DUE 1,018.00"], calendar: calendar).total == 1018)
    #expect(ReceiptParser.parse(lines: ["2026-11-14", "25/12/2026"], calendar: calendar).date == date(11, 14))
    #expect(ReceiptParser.date(in: "25/12/2026", calendar: calendar) == date(12, 25))
    #expect(ReceiptParser.date(in: "02/30/2026", calendar: calendar) == nil)

    let ledger = LedgerSnapshot(accounts: [account()], transactions: [
        row("exact", -Decimal(string: "10.73")!, on: date(11, 15), merchant: "SQ *BLUE BOTTLE COFFEE #0423 OAKLAND CA", category: "Dining"),
        row("tipped", -Decimal(string: "12.73")!, on: date(11, 14), merchant: "BLUE BOTTLE", category: "Dining"),
        row("other", -Decimal(string: "12.00")!, on: date(11, 14), merchant: "PARKING", category: "Transport"),
        row("early", -Decimal(string: "10.73")!, on: date(11, 2), merchant: "BLUE BOTTLE", category: "Dining"),
    ])
    #expect(ReceiptMatcher.matches(for: receipt, in: ledger, asOf: date(12, 1), calendar: calendar).map(\.row.id) == ["exact", "tipped"])
}

@Test func groupSuggestionsReconcileToSignedBudgetActivityAndSkipGaps() throws {
    var rows: [LedgerTransaction] = []
    for month in [6, 8, 10] {
        rows.append(row("purchase\(month)", -120, on: date(month, 1), category: "Groceries"))
        rows.append(row("refund\(month)", 25, on: date(month, 2), category: "Dining"))
    }
    rows.append(row("transfer", -60, on: date(9, 1), category: "Transfer"))
    let book = analytics(rows)
    let suggestions = book.suggestedBudgets(asOf: date(11, 1), budgets: [.init(category: "Food", limit: 70)])
    let suggestion = try #require(suggestions.first)
    #expect(suggestions.count == 1 && suggestion.category == "Food" && suggestion.suggested == 95)
    #expect(suggestion.months == [95, 95, 95])
    #expect(suggestion.months.last == book.budgetActivity(category: "Food", month: date(10, 1), through: date(10, 31)).spent)
}
