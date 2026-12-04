import Foundation
import Testing
import FinanceCore

private let calendar: Calendar = {
    var value = Calendar(identifier: .gregorian)
    value.timeZone = TimeZone(secondsFromGMT: 0)!
    return value
}()

private func date(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
}

private func account(_ id: String = "bank", _ currency: String = "USD", balance: Decimal = 100) -> FinancialAccount {
    FinancialAccount(id: id, name: id, institution: "Test", kind: .checking, currency: currency, balance: balance, asOf: date(4, 1))
}

private func row(_ id: String, _ amount: Decimal, on date: Date, accountID: String = "bank",
                 merchant: String = "Test", category: String = "Groceries", pending: Bool = false) -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: accountID, date: date, merchant: merchant, amount: amount, category: category, isPending: pending)
}

@Test func monthUsesExactDecimalPostedActivityAndOneCurrency() {
    let rows = [
        row("income", 1250, on: date(2, 1), category: "Income"),
        row("shopping", -Decimal(string: "12.55")!, on: date(2, 3)),
        row("refund", Decimal(string: "2.30")!, on: date(2, 5)),
        row("transfer", -500, on: date(2, 7), category: "Credit Card Payment"),
        row("pending", -200, on: date(2, 8), pending: true),
        row("orphan", -400, on: date(2, 9), accountID: "removed"),
        row("foreign", -400, on: date(2, 10), accountID: "eur"),
        row("next", -100, on: date(3, 1))
    ]
    let ledger = LedgerSnapshot(accounts: [account(), account("eur", "EUR")], transactions: rows)
    let february = LedgerAnalytics(snapshot: ledger, calendar: calendar).month(containing: date(2, 2))
    #expect(february.income == 1250)
    #expect(february.expenses == Decimal(string: "10.25")!)
    #expect(february.saved == Decimal(string: "1239.75")!)
    #expect(february.spending.map(\.category) == ["Groceries"])
    #expect(BudgetPlan(category: "Groceries", limit: 100).remaining(in: february) == Decimal(string: "89.75")!)
}

@Test func balancesUseOnlyKnownHistoricalReportsAndSignedLiabilities() {
    let reports = [
        AccountBalance(accountID: "bank", date: date(1, 1), amount: 50),
        AccountBalance(accountID: "bank", date: date(3, 5), amount: 80),
        AccountBalance(accountID: "debt", date: date(2, 3), amount: -10)
    ]
    let snapshot = LedgerSnapshot(accounts: [account(), account("debt", balance: -20), account("eur", "EUR", balance: 500)], balances: reports)
    let analytics = LedgerAnalytics(snapshot: snapshot, calendar: calendar)
    #expect(analytics.netWorth(asOf: date(3, 1)) == 40)
    #expect(analytics.netWorth(asOf: date(4, 1)) == 80)
    #expect(analytics.netWorthHistory(ending: date(4, 1), months: 4).map(\.amount) == [40, 70, 80])
}

@Test func recurringSeriesUsesAccountAndRequiresThreeComparablePostedCharges() throws {
    let rows = [
        row("1", -10, on: date(1, 31), merchant: "Monthly", category: "Subscriptions"),
        row("2", -10, on: date(2, 28), merchant: "Monthly", category: "Subscriptions"),
        row("3", -12, on: date(3, 31), merchant: "MONTHLY", category: "Subscriptions"),
        row("4", -500, on: date(3, 31), merchant: "Monthly", category: "Subscriptions", pending: true),
        row("5", -70, on: date(3, 31), accountID: "other", merchant: "Monthly", category: "Subscriptions")
    ]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account(), account("other")], transactions: rows), calendar: calendar)
    #expect(analytics.recurring(asOf: date(3, 1)).isEmpty)
    let payment = try #require(analytics.recurring(asOf: date(4, 1)).first)
    #expect(payment.amount == 12 && payment.previousAmount == 10)
    #expect(payment.frequency == .monthly)
    #expect(payment.nextDate == date(4, 30))
    #expect(payment.following(payment.nextDate, calendar: calendar) == date(5, 31))
    #expect(analytics.recurring(asOf: date(5, 10)).isEmpty)
}

@Test func goalsRoundUpToWholeDeposits() {
    #expect(SavingsGoal(name: "Trip", target: 1000, saved: 100, monthlyContribution: 200)
        .projectedDate(from: date(1, 1), calendar: calendar) == date(6, 1))
    #expect(SavingsGoal(name: "Trip", target: 1000, saved: 1000, monthlyContribution: 0)
        .projectedDate(from: date(1, 1), calendar: calendar) == date(1, 1))
    #expect(SavingsGoal(name: "Trip", target: 1000, saved: 1, monthlyContribution: 0)
        .projectedDate(from: date(1, 1), calendar: calendar) == nil)
}

@Test func sampleReconcilesAndIncludesObservedTrends() throws {
    let reference = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 59))!
    let snapshot = SampleLedger.make(reference: reference)
    let analytics = LedgerAnalytics(snapshot: snapshot)
    let month = analytics.month(containing: reference)
    #expect(month.income == 6500)
    #expect(month.expenses == 3850)
    #expect(month.saved == 2650)
    #expect(analytics.netWorth(asOf: reference) == 48250)
    #expect(analytics.netWorthHistory(ending: reference).count == 6)
    #expect(snapshot.transactions.allSatisfy { $0.date <= reference })
    #expect(Set(snapshot.transactions.map(\.id)).count == snapshot.transactions.count)
    #expect(analytics.recurring(asOf: reference).contains { $0.merchant == "Spotify" })
    for account in snapshot.accounts {
        let reports = snapshot.balances.filter { $0.accountID == account.id }.sorted { $0.date < $1.date }
        for (old, new) in zip(reports, reports.dropFirst()) {
            let activity = snapshot.transactions.filter { $0.accountID == account.id && $0.date > old.date && $0.date <= new.date }
            #expect(old.amount + activity.reduce(0) { $0 + $1.amount } == new.amount)
        }
    }
}

@Test func categorizationHandlesStatementPrefixesAndNormalization() {
    #expect(MerchantCategorizer.category(merchant: "SQ* Juniper Café #32", amount: -7) == "Dining")
    #expect(MerchantCategorizer.category(merchant: "UBER EATS", amount: -17) == "Dining")
    #expect(MerchantCategorizer.category(merchant: "GASHELLA", amount: -17) == "Uncategorized")
    #expect(MerchantCategorizer.category(merchant: "REFUND NETFLIX", amount: 12) == "Subscriptions")
    #expect(MerchantCategorizer.category(merchant: "TRANSFER TO SAVINGS", amount: 102) == "Transfer")
}

@Test func refundsBeyondCurrentSpendingReconcileWithCategoryTotals() {
    let date = date(4, 1)
    let rows = [
        row("pay", 900, on: date, category: "Salary"),
        row("reversal", -100, on: date, category: "SALARY"),
        row("groceries", -45, on: date, category: "Groceries"),
        row("more-groceries", -5, on: date, category: " groceries "),
        row("shopping", -15, on: date, category: "Shopping"),
        row("refund", 75, on: date, category: "shopping")
    ]
    let summary = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar).month(containing: date)
    #expect(summary.income == 800)
    #expect(summary.expenses == -10)
    #expect(summary.spending.map(\.category) == ["Groceries"])
    #expect(summary.excessRefunds == 60)
    #expect(summary.saved == rows.reduce(0) { $0 + $1.amount })
    #expect(summary.expenses == summary.spending.reduce(0) { $0 + $1.amount } - summary.excessRefunds)
    #expect(BudgetPlan(category: "GROCERIES", limit: 100).remaining(in: summary) == 50)
}

@Test func recurringPredictsCalendarWeekdaysAndRejectsCoincidentalPurchases() throws {
    func debits(_ merchant: String, _ days: [Date], amounts: [Decimal] = [-12, -12, -12], category: String = "Utilities") -> [LedgerTransaction] {
        days.enumerated().map { idx, day in row(merchant + String(idx), amounts[idx], on: day, merchant: merchant, category: category) }
    }
    let dates = [date(1, 5), date(2, 2), date(3, 2)]
    let payments = debits("First Monday", dates)
        + debits("Last business day", [date(1, 30), date(2, 27), date(3, 31)])
        + debits("Last Friday", [date(1, 30), date(2, 27), date(3, 27)])
        + debits("Similar lunches", dates, amounts: [-25, -29, -27], category: "Dining")
        + debits("Two in January", [date(1, 2), date(1, 30), date(2, 27)])
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: payments), calendar: calendar)
    let result = Dictionary(uniqueKeysWithValues: analytics.recurring(asOf: date(4, 1)).map { ($0.merchant, $0) })
    #expect(result["First Monday"]?.nextDate == date(4, 6))
    #expect(result["Last business day"]?.nextDate == date(4, 30))
    #expect(result["Last business day"]?.following(date(4, 30), calendar: calendar) == date(5, 29))
    #expect(result["Last Friday"]?.nextDate == date(4, 24))
    #expect(result["Similar lunches"] == nil)
    #expect(!analytics.recurring(asOf: date(3, 1)).contains { $0.merchant == "Two in January" })
}

@Test func explorerBalancesAllBranchesForExcessRefundsAndPayrollReversals() {
    let day = date(2, 5)
    let rows = [
        row("payroll", 100, on: day, category: "Payroll"),
        row("reversal", -160, on: day, category: "Income"),
        row("rent", -45, on: day, category: "housing"),
        row("dinner", -10, on: day, category: "Dining"),
        row("bought", -20, on: day, category: "Shopping"),
        row("returned", 70, on: day, category: "shopping"),
        row("ticket", -10, on: day, category: "Transit"),
        row("rebate", 2, on: day, category: "Transit"),
        row("transfer", -1000, on: day, category: "Credit Card Payment"),
        row("foreign", 900, on: day, accountID: "euro", category: "Income"),
        row("pending", -900, on: day, category: "Groceries", pending: true),
        row("later-that-day", 700, on: date(2, 5, hour: 16), category: "Income"),
        row("next-month", -4, on: date(3, 1), category: "Groceries")
    ]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account(),account("euro","EUR")], transactions: rows), calendar: calendar)
    let flow = analytics.cashFlow(containing: day, through: date(2, 5, hour: 12))
    #expect(flow.income == 0 && flow.refunds == 50 && flow.incomeReversals == 60)
    #expect(flow.spent == 63 && flow.drawdown == 73 && flow.saved == 0)
    #expect(flow.income + flow.refunds + flow.drawdown == flow.spent + flow.saved + flow.incomeReversals)
    #expect(flow.transactions.count == 8 && flow.netSavings == flow.transactions.reduce(0) { $0 + $1.amount })
    #expect(flow.categories == [.init(category: "Housing", amount: 45), .init(category: "Dining", amount: 10), .init(category: "Other", amount: 8)])
    #expect(Set(flow.transactions(for: "Refunds").map(\.id)) == ["bought", "returned"])
    #expect(flow.transactions(for: "Income reversals").reduce(0) { $0 - $1.amount } == 60)
    #expect(flow.transactions(for: "Spent").reduce(0) { $0 - $1.amount } == 63)
    #expect(flow.breakdown(for: "Other") == [.init(category:"Transit", amount:8)])
    #expect(flow.transactions(for: "Drawdown").isEmpty)
    let updated = analytics.cashFlow(containing: day)
    #expect(updated.income == 640 && updated.incomeReversals == 0 && updated.saved == 627)
    #expect(updated.transactions(for: "Saved").isEmpty)
}

@Test func balanceBridgeTracksCoverageWithoutInferringBalancesFromPostings() throws {
    let reports = [
        AccountBalance(accountID: "bank", date: date(1, 29), amount: 100),
        AccountBalance(accountID: "card", date: date(2, 1), amount: -20),
        AccountBalance(accountID: "bank", date: date(2, 4, hour: 10), amount: 115),
        AccountBalance(accountID: "bank", date: date(2, 4, hour: 11), amount: 113),
        AccountBalance(accountID: "bank", date: date(2, 4, hour: 16), amount: 999)
    ]
    let rows = [row("purchase", -450, on: date(2, 2)), row("transfer", 1000, on: date(2, 2), category: "Transfer"),
                row("pending", -999, on: date(2, 2), pending: true), row("other", 999, on: date(2, 2), accountID: "euro"),
                row("after-cutoff", -25, on: date(2, 4, hour: 17))]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account(), account("card"), account("euro","EUR")],
                                                   transactions: rows, balances: reports), calendar: calendar)
    let history = analytics.balanceBridge(ending: date(2, 4, hour: 12), months: 2)
    #expect(history.count == 2)
    #expect(history[0].opening == nil && history[0].closing == nil && history[0].high == nil)
    let feb = history[1]
    #expect(feb.days.count == 4 && feb.opening == nil && feb.change == nil)
    #expect(feb.closing == 93 && feb.low == 80 && feb.high == 93)
    #expect(feb.days[0].knownAccountCount == 2 && feb.days[0].observedAccountCount == 1)
    #expect(feb.days[0].opening == nil && feb.days[0].closing == 80)
    let carried = feb.days[1]
    #expect(carried.observedAccountCount == 0 && carried.closing == 80 && carried.change == nil)
    #expect(carried.income == 0 && carried.spent == 450 && carried.largestTransaction?.id == "purchase")
    #expect(Set(carried.transactions.map(\.id)) == ["purchase", "transfer"])
    #expect(feb.days[3].transactions.isEmpty && feb.days[3].observedAccountCount == 1 && feb.days[3].change == 13)
}

@Test func bridgeDistinguishesZeroFromMissingAndCarriedMonths() throws {
    let empty = LedgerAnalytics(snapshot: LedgerSnapshot(), calendar: calendar)
    let noAccounts = try #require(empty.balanceBridge(ending: date(2, 28), months: 1).first)
    #expect(noAccounts.closing == nil && noAccounts.low == nil)
    let analytics = LedgerAnalytics(snapshot: .init(accounts:[account(balance: 50)],
        balances:[.init(accountID:"bank", date:date(1, 15), amount:0)]), calendar:calendar)
    let periods = analytics.balanceBridge(ending: date(2, 28), months: 2)
    #expect(periods[0].low == 0 && periods[0].closing == 0)
    #expect(periods[1].opening == 0 && periods[1].closing == 0 && periods[1].low == nil && periods[1].change == nil)
    #expect(analytics.balanceBridge(ending: date(3, 1), months: 0).isEmpty)
}

@Test func dailySampleReportsReproduceTheApprovedSixMonthBridge() throws {
    let cal = Calendar.current
    let ref = cal.date(from: DateComponents(year:2026, month:11, day:30, hour:23, minute:59))!
    let snapshot = SampleLedger.make(reference:ref), analytics = LedgerAnalytics(snapshot:snapshot)
    let months = analytics.balanceBridge(ending: ref)
    let expected = ["36745.46","35994.84","38588.90","43084.84","45600","48250"].map { Decimal(string:$0)! }
    #expect(months.compactMap(\.closing) == expected)
    #expect(months.first?.opening == Decimal(string:"34206.84"))
    #expect(months.allSatisfy { month in month.days.allSatisfy { $0.observedAccountCount == 4 && $0.knownAccountCount == 4 } })
    let bonus = months[3].days[15]
    #expect(bonus.opening == Decimal(string:"42200.77") && bonus.closing == Decimal(string:"44000.77"))
    #expect(bonus.change == 1800 && bonus.income == 1800 && bonus.largestTransaction?.merchant == "Northstar Studio · Bonus")
    let july = analytics.cashFlow(containing: months[1].date)
    #expect(july.income == 6500 && july.spent == Decimal(string:"7250.62") && july.drawdown == Decimal(string:"750.62"))
    let november = analytics.cashFlow(containing:ref)
    #expect(november.categories.map(\.amount) == [1700,620,480,350,700])
    #expect(november.income == 6500 && november.saved == 2650)
}

@Test func budgetPaceUsesPostedCategoryNetAndCalendarDaysThroughCutoff() {
    let rows = [
        row("groceries", -100, on: date(4, 1)), row("credit", 20, on: date(4, 8), category: " GROCERIES "),
        row("future", -50, on: date(4, 24)), row("pending", -100, on: date(4, 5), pending: true),
        row("foreign", -100, on: date(4, 3), accountID: "euro"), row("other", -18, on: date(4, 4), category: "Dining"),
        row("refund", 250, on: date(5, 1))
    ]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account(), account("euro", "EUR")], transactions: rows), calendar: calendar)
    let plan = analytics.budgetActivity(category: "groceries", month: date(4, 1), through: date(4, 10))
    #expect(plan.spent == 80 && plan.purchases == 100 && plan.refunds == 20)
    #expect(plan.projectedSpend == 240 && plan.rows.map(\.id) == ["credit", "groceries"])
    #expect(analytics.budgetActivity(category: "Groceries", month: date(4, 1), through: date(5, 3)).projectedSpend == nil)
    #expect(analytics.budgetActivity(category: "Groceries", month: date(5, 1), through: date(5, 3)).spent == -250)
}

@Test func budgetStatusJudgesPaceWhileTheMonthRunsAndTheTotalOnceItEnds() {
    // April has 30 days. Through April 10 a third of the month has passed.
    let rows = [row("shop", -100, on: date(4, 2)), row("later", -300, on: date(4, 20))]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar)
    let early = analytics.budgetActivity(category: "Groceries", month: date(4, 1), through: date(4, 10))
    #expect(early.elapsedFraction == 1.0 / 3.0 && early.daysLeft == 20 && !early.finished)
    // $100 spent of $300 at a third of the month is exactly on pace.
    #expect(early.status(limit: 300) == .onTrack(left: 200))
    // Of $240 it is ahead: $80 is the pace, $100 projects to $300, $60 over.
    #expect(early.status(limit: 240) == .aheadOfPace(projectedOver: 60))
    #expect(early.status(limit: 90) == .over(by: 10))
    let ended = analytics.budgetActivity(category: "Groceries", month: date(4, 1), through: date(5, 3))
    #expect(ended.finished && ended.elapsedFraction == 1 && ended.daysLeft == 0)
    #expect(ended.status(limit: 500) == .finishedUnder(by: 100))
    #expect(ended.status(limit: 350) == .over(by: 50))
}
