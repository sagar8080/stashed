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

@Test func currentBalanceWinsTimestampTiesAcrossAccountAndPortfolioViews() {
    let bank = account(balance: 100)
    let reports = [
        AccountBalance(accountID: bank.id, date: bank.asOf, amount: 20),
        AccountBalance(accountID: bank.id, date: date(4, 2), amount: 125),
        AccountBalance(accountID: bank.id, date: date(3, 31), amount: 90)
    ]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [bank], balances: reports), calendar: calendar)
    #expect(bank.monthlyBalances(in: reports, through: bank.asOf, calendar: calendar)[date(4, 1)]?.amount == 100)
    #expect(analytics.reportedAccounts(asOf: bank.asOf) == [bank])
    #expect(analytics.netWorth(asOf: bank.asOf) == 100)
    #expect(analytics.netWorthHistory(ending: bank.asOf, months: 2).map(\.amount) == [90, 100])
    #expect(analytics.balanceBridge(ending: bank.asOf, months: 1).last?.closing == 100)
    #expect(analytics.balanceBridge(ending: date(5, 1), months: 1).first?.opening == 125)
    #expect(bank.monthlyBalances(in: reports, through: date(5, 1), calendar: calendar)[date(4, 1)]?.amount == 125)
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
    // The account's records end on April 1, so the April 30 charge is taken to have happened.
    #expect(analytics.recurring(asOf: date(5, 10)).map(\.nextDate) == [date(5, 31)])
    #expect(analytics.lapsedRecurring(asOf: date(5, 10)).isEmpty)
    // With a balance from May 10 the ledger should show that charge, and it doesn't.
    var current = account()
    current.asOf = date(5, 10)
    let fresh = LedgerAnalytics(snapshot: .init(accounts: [current, account("other")], transactions: rows), calendar: calendar)
    #expect(fresh.recurring(asOf: date(5, 10)).isEmpty)
    // Records more than 45 days old say too little to assume anything.
    #expect(analytics.recurring(asOf: date(6, 20)).isEmpty)
}

@Test func goalsRoundUpToWholeDeposits() {
    #expect(SavingsGoal(name: "Trip", target: 1000, saved: 100, monthlyContribution: 200)
        .projectedDate(from: date(1, 1), calendar: calendar) == date(6, 1))
    #expect(SavingsGoal(name: "Trip", target: 1000, saved: 1000, monthlyContribution: 0)
        .projectedDate(from: date(1, 1), calendar: calendar) == date(1, 1))
    #expect(SavingsGoal(name: "Trip", target: 1000, saved: 1, monthlyContribution: 0)
        .projectedDate(from: date(1, 1), calendar: calendar) == nil)
    // The contribution for a chosen finish: whole when it can be, never short, never later than asked.
    let trip = SavingsGoal(name: "Trip", target: 15_000, saved: 10_800, monthlyContribution: 0)
    #expect(trip.contribution(finishingIn: 10) == 420)
    #expect(trip.contribution(finishingIn: 9) == 467)
    #expect(trip.contribution(finishingIn: 0) == nil)
    #expect(SavingsGoal(name: "Trip", target: 100, saved: 100, monthlyContribution: 5).contribution(finishingIn: 3) == nil)
    #expect(SavingsGoal(name: "Small", target: 10, saved: 0, monthlyContribution: 0).contribution(finishingIn: 9) == Decimal(string: "1.12"))
    for months in 1...120 {
        let amount = trip.contribution(finishingIn: months)!
        #expect(amount * Decimal(months) >= 4_200)
        #expect(SavingsGoal(name: "Trip", target: 15_000, saved: 10_800, monthlyContribution: amount).months! <= months)
    }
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
    #expect(MerchantCategorizer.category(merchant: "UBER EATS", amount: -17) == "Delivery")
    #expect(MerchantCategorizer.category(merchant: "GASHELLA", amount: -17) == "Uncategorized")
    #expect(MerchantCategorizer.category(merchant: "REFUND NETFLIX", amount: 12) == "Streaming")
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
    #expect(flow.categories == [.init(category: "Housing", amount: 45), .init(category: "Dining", amount: 10), .init(category: "Transit", amount: 8)])
    #expect(Set(flow.transactions(for: "Refunds").map(\.id)) == ["bought", "returned"])
    #expect(flow.transactions(for: "Income reversals").reduce(0) { $0 - $1.amount } == 60)
    #expect(flow.transactions(for: "Spent").reduce(0) { $0 - $1.amount } == 63)
    #expect(flow.breakdown(for: "Transit") == [.init(category:"Test", amount:8)])
    #expect(flow.transactions(for: "Drawdown").isEmpty)
    let updated = analytics.cashFlow(containing: day)
    #expect(updated.income == 640 && updated.incomeReversals == 0 && updated.saved == 627)
    #expect(updated.transactions(for: "Saved").isEmpty)
}

@Test func cashFlowComparesSignedCategoriesWithoutMovingRefundRibbons() {
    let rows = [
        row("purchase", -20, on: date(1, 1), category: "Shopping"),
        row("credit", 70, on: date(1, 3), category: " shopping "),
        row("fare", 5, on: date(1, 4), category: "Transit"),
        row("shop", -30, on: date(2, 1), category: "Shopping"),
        row("other", -10, on: date(2, 2), category: "Utilities"),
        row("return", 2, on: date(2, 3), category: "Transit")
    ]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar)
    let before = analytics.cashFlow(containing: date(1, 1))
    let now = analytics.cashFlow(containing: date(2, 1))
    #expect(before.categories.isEmpty && before.refunds == 55)
    #expect(now.change(for: "Shopping", from: before) == 80)
    #expect(now.change(for: "Utilities", from: before) == 10)
    #expect(now.change(for: "Transit", from: before) == 3)
    #expect(now.change(for: "Other", from: before) == 0)
    #expect(now.change(for: "Spent", from: before) == 40)
    #expect(now.change(for: "Refunds", from: before) == -53)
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
    #expect(november.categories.map(\.category) == ["Housing", "Groceries", "Dining", "Shopping", "Utilities", "Transport", "Health", "Subscriptions"])
    #expect(november.categories.map(\.amount) == ["1700","620","480","350","283.03","275","100","41.97"].map { Decimal(string: $0)! })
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
    // No earlier month is on record, so there is nothing to estimate the rest of the month from.
    #expect(plan.projectedSpend == nil && plan.rows.map(\.id) == ["credit", "groceries"])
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
    // With no earlier month to estimate from, being under the limit is on track.
    #expect(early.status(limit: 240) == .onTrack(left: 140))
    #expect(early.status(limit: 90) == .over(by: 10))
    let ended = analytics.budgetActivity(category: "Groceries", month: date(4, 1), through: date(5, 3))
    #expect(ended.finished && ended.elapsedFraction == 1 && ended.daysLeft == 0)
    #expect(ended.status(limit: 500) == .finishedUnder(by: 100))
    #expect(ended.status(limit: 350) == .over(by: 50))
}


@Test func budgetEstimateAddsWhatEarlierMonthsSpentLaterInTheMonthNotAStraightLine() {
    // Rent on the 1st of March, April and May. On May 2 the old straight line said 1800 x 31 / 2 = 27,900.
    let rent = [row("m", -1800, on: date(3, 1), category: "Housing"), row("a", -1800, on: date(4, 1), category: "Housing"),
                row("y", -1800, on: date(5, 1), category: "Housing")]
    let housing = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rent), calendar: calendar)
        .budgetActivity(category: "Housing", month: date(5, 1), through: date(5, 2))
    #expect(housing.projectedSpend == 1800 && housing.status(limit: 1800) == .onTrack(left: 0))

    // Groceries: 100 early and 300 late in March and April; 100 so far in May. The estimate is 100 + 300.
    var rows: [LedgerTransaction] = []
    for month in 3...4 {
        rows.append(row("e\(month)", -100, on: date(month, 2)))
        rows.append(row("l\(month)", -300, on: date(month, 20)))
    }
    rows.append(row("now", -100, on: date(5, 2)))
    let groceries = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar)
        .budgetActivity(category: "Groceries", month: date(5, 1), through: date(5, 10))
    #expect(groceries.projectedSpend == 400)
    #expect(groceries.status(limit: 300) == .aheadOfPace(projectedOver: 100) && groceries.status(limit: 400) == .onTrack(left: 300))
}

@Test func interestChargedIsSpendingAndInterestEarnedIsIncome() {
    let rows = [row("pay", 5000, on: date(4, 1), category: "Salary"), row("earned", 3, on: date(4, 2), category: "Interest"),
                row("charged", -300, on: date(4, 3), category: "Interest")]
    let month = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar).month(containing: date(4, 1))
    #expect(month.income == 5003 && month.expenses == 300)
}

@Test func aBillAFewDaysLateIsStillOwedThenLeftToReview() {
    // Rent on the 1st of January to March; other activity shows the account is current through April 3, then April 9.
    var rows = (1...3).map { row("rent\($0)", -1800, on: date($0, 1), merchant: "Parkside Apartments", category: "Housing") }
    rows.append(row("coffee", -4, on: date(4, 3), merchant: "Juniper Cafe", category: "Coffee"))
    let soon = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar)
    #expect(soon.recurring(asOf: date(4, 3)).map(\.nextDate) == [calendar.startOfDay(for: date(4, 3))])
    rows.append(row("coffee2", -4, on: date(4, 9), merchant: "Juniper Cafe", category: "Coffee"))
    let late = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar)
    #expect(late.recurring(asOf: date(4, 9)).isEmpty && late.lapsedRecurring(asOf: date(4, 9)).count == 1)
}

@Test func aRefundFiledUnderOtherOffsetsItInsteadOfCountingAsIncome() {
    let rows = [row("buy", -200, on: date(4, 2), category: "Other"), row("back", 200, on: date(4, 9), category: "Other"),
                row("loose", 75, on: date(4, 10), category: "Uncategorized")]
    let month = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar).month(containing: date(4, 1))
    #expect(month.income == 75 && month.expenses == 0)
}

@Test func cashFlowRanksActualCategoriesAndKeepsEveryCentAndRow() {
    let d = date(2, 1)
    let rows = [
        row("clinic", -2400, on: d, merchant: "Clinic", category: "Health"),
        row("credit", 400, on: d, merchant: "Benefit", category: " health "),
        row("flight", -1200, on: d, category: "Flights"),
        row("course", -800, on: d, category: "Evening classes"),
        row("bus", -40, on: d, category: "Transit"),
        row("other", -10, on: d, category: "Other"),
        row("unknown", -75, on: d, category: ""),
        row("tiny", -0.01, on: d, category: "Fees"),
        row("refund", 100, on: d, category: "Pharmacy"),
        row("fare", -10, on: d, category: "Parking & Tolls")
    ]
    let flow = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar).cashFlow(through: d)
    #expect(flow.categories.map(\.category) == ["Health", "Flights", "Evening classes", "Uncategorized", "Transit", "Other", "Parking & Tolls", "Fees"])
    #expect(flow.amount(for: .category("Other")) == 10)
    #expect(flow.transactions(for: .category("Other")).map(\.id) == ["other"])
    #expect(flow.merchants(for: .category("Health")).map(\.amount) == [2400, -400])
    #expect(flow.netSpending == flow.spent - 100)
    #expect(flow.spendingBranches(limit: 7).count == 8)
    #expect(flow.spendingBranches(limit: 6).last == .remainder(after: 6))
    for branches in [flow.spendingBranches(limit: 6), flow.spendingBranches()] {
        #expect(branches.reduce(Decimal.zero) { $0 + flow.amount(for: $1) } == flow.spent)
        #expect(branches.flatMap { flow.transactions(for: $0) }.map(\.id).sorted() == flow.transactions(for: .spent).map(\.id).sorted())
        for branch in branches {
            #expect(flow.transactions(for: branch).reduce(Decimal.zero) { $0 - $1.amount } == flow.amount(for: branch))
        }
    }
}

@Test func cashFlowCategoryNamesCannotAliasTotalsOrCredits() {
    let d = date(2, 1)
    let rows = [row("a", -30, on: d, category: "Spent"), row("b", -15, on: d, category: "Refunds"),
                row("c", -10, on: d, category: "Saved"), row("d", 5, on: d, category: "Dining")]
    let flow = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar).cashFlow(through: d)
    #expect(flow.transactions(for: .spent).count == 3)
    #expect(flow.transactions(for: .category("Spent")).map(\.id) == ["a"])
    #expect(flow.transactions(for: .refunds).map(\.id) == ["d"])
    #expect(flow.transactions(for: .category("Refunds")).map(\.id) == ["b"])
    #expect(flow.transactions(for: .category("Saved")).map(\.id) == ["c"])
}

@Test func diagramIncludesOnlyNetTransfersAndKeepsPurchasesSeparate() {
    let rows = [
        row("pay", 900, on: date(3, 1), category: "Salary"),
        row("purchase", -150, on: date(3, 2), accountID: "card"),
        row("out", -150, on: date(3, 3), category: "Card Payments"),
        row("in", 150, on: date(3, 4), accountID: "card", category: "Internal transfer"),
        row("external", -800, on: date(3, 5), category: "Credit Card Payment"),
        row("pending", 800, on: date(3, 6), category: "Transfer", pending: true),
        row("foreign", 800, on: date(3, 6), accountID: "eur", category: "Transfer"),
        row("later", 800, on: date(4, 1), category: "Transfer")
    ]
    let ledger = LedgerSnapshot(accounts: [account(), account("card"), account("eur", "EUR")], transactions: rows)
    let engine = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    let flow = engine.cashFlow(through: date(3, 31))
    #expect(flow.netSavings == 750 && flow.spent == 150)
    #expect(flow.amount(for: .netTransfers) == -800)
    #expect(flow.transactions(for: .netTransfers).map(\.id) == ["external", "in", "out"])
    #expect(flow.amount(for: .netActivity) == -50)
    #expect(flow.transactions(for: .netActivity).reduce(0) { $0 + $1.amount } == flow.netActivity)
    #expect(engine.cashFlow(containing: date(3, 1), through: date(3, 4)).netTransfers == 0)
    let april = engine.cashFlow(containing: date(4, 1))
    #expect(april.transactions.isEmpty && april.netActivity == 800)
    #expect(april.change(for: .netActivity, from: flow) == 850)
}

@Test func comparisonOnlyChecksPostingsBetweenReportedCloses() throws {
    let rows = [
        row("earlier", 9, on: date(1, 3)),
        row("same-day", 11, on: date(2, 1), category: "Income"),
        row("transfer", -25, on: date(2, 3), category: "Transfer"),
        row("late", -5, on: date(2, 28)),
        row("pending", -1, on: date(2, 20), pending: true)
    ]
    let balances = [
        AccountBalance(accountID: "bank", date: date(2, 1), amount: 110),
        AccountBalance(accountID: "bank", date: date(2, 1, hour: 18), amount: 120),
        AccountBalance(accountID: "bank", date: date(2, 27), amount: 95),
        AccountBalance(accountID: "bank", date: date(4, 1), amount: 300)
    ]
    let ledger = LedgerSnapshot(accounts: [account(), account("eur", "EUR")], transactions: rows, balances: balances)
    let engine = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    let check = engine.balanceComparison(through: date(2, 28), hidden: [row("hidden", 22, on: date(2, 20))])
    let bank = try #require(check.accounts.first)
    #expect(check.closing == 95 && bank.first?.amount == 120)
    #expect(bank.activity == -25 && check.difference == 0)
    #expect(check.outside.map(\.id) == ["late", "same-day", "earlier"] && check.outsideAmount == 15 && check.hiddenCount == 1)
    let current = engine.balanceComparison(through: date(4, 1))
    #expect(current.closing == 100 && current.difference == 10)
    let month = engine.balanceComparison(from: date(3, 1), through: date(3, 31))
    #expect(month.closing == 95 && month.difference == nil)
}

@Test func comparisonNeverInfersMissingBalancesOrNetsAwayAccountMismatches() {
    let ledger = LedgerSnapshot(accounts: [account(), account("card", balance: -40)], balances: [
        AccountBalance(accountID: "bank", date: date(3, 31), amount: 90),
        AccountBalance(accountID: "card", date: date(3, 31), amount: -30)
    ])
    let engine = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    #expect(engine.balanceComparison(through: date(3, 10)).closing == nil)
    let first = engine.balanceComparison(through: date(3, 31))
    #expect(first.closing == 60 && first.uncheckedCount == 2 && first.difference == nil)
    let next = engine.balanceComparison(from: date(4, 1), through: date(4, 1))
    #expect(next.mismatchCount == 2 && next.difference == 0)
    #expect(next.accounts.compactMap(\.difference) == [10, -10])
}

@Test func monthlyComparisonDoesNotChargeEarlierPostingsToThisMonth() throws {
    let ledger = LedgerSnapshot(accounts: [account()], transactions: [
        row("prior", 45, on: date(2, 22)), row("current", -20, on: date(3, 3))
    ], balances: [
        AccountBalance(accountID: "bank", date: date(2, 20), amount: 100),
        AccountBalance(accountID: "bank", date: date(3, 5), amount: 90),
        AccountBalance(accountID: "bank", date: date(3, 5), amount: 125)
    ])
    let engine = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    let end = date(3, 31)
    let month = engine.balanceComparison(from: date(3, 1), through: end)
    #expect(month.difference == 0 && month.outside.isEmpty)
    #expect(month.earlier.map(\.id) == ["prior"] && month.earlierAmount == 45)
    #expect(month.accounts.first?.activity == 25)
    #expect(engine.cashFlow(containing: end).netActivity == -20)
    #expect(month.closing == 125 && engine.netWorth(asOf: end) == 125)
    #expect(engine.balanceComparison(through: end).difference == 0)
}

@Test func diagramConservesValueAcrossTransfersReversalsAndNetCredits() {
    let day = date(3, 12)
    for income: Decimal in [-100, 0, 100] {
        for shopping: Decimal in [-40, 0, 40] {
            for moved: Decimal in [-150, -60, 0, 60, 150] {
                let rows = [
                    row("pay", income, on: day, category: "Salary"),
                    row("shop", shopping, on: day),
                    row("move", moved, on: day, category: "Transfer")
                ]
                let ledger = LedgerSnapshot(accounts: [account()], transactions: rows)
                let flow = LedgerAnalytics(snapshot: ledger, calendar: calendar).cashFlow(through: day)
                let (sources, uses) = flow.diagramBranches
                func width(_ branches: [CashFlowBranch]) -> Decimal {
                    branches.reduce(0) { $0 + abs(flow.amount(for: $1)) }
                }
                #expect(width(sources) == width(uses))
                #expect(flow.netActivity == income + shopping + moved)
                #expect(sources.contains(.netActivity) == (flow.netActivity < 0))
                #expect(uses.contains(.netActivity) == (flow.netActivity > 0))
                #expect(sources.contains(.transfersIn) == (moved > 0))
                #expect(uses.contains(.transfersOut) == (moved < 0))
            }
        }
    }
}

@Test func transferBreakdownExplainsGrossAmountsAndOnlyCancelsReciprocalPairs() throws {
    var out = row("1", -300, on: date(2, 28), category: "Transfer")
    var into = row("1", 300, on: date(3, 1), accountID: "reserve", category: "Transfer")
    out.transferPeer = TransactionKey(into)
    into.transferPeer = TransactionKey(out)
    let rows = [
        out, into,
        row("pay", -500, on: date(2, 7), merchant: "CardCo", category: "Card Payment"),
        row("again", -200, on: date(2, 11), merchant: "CardCo", category: "Card Payment"),
        row("elsewhere", -100, on: date(2, 12), accountID: "reserve", merchant: "CardCo", category: "Card Payment"),
        row("credit", 100, on: date(2, 13), merchant: "CardCo", category: "Card Payment"),
        row("waiting", -50, on: date(2, 22), category: "Transfer", pending: true)
    ]
    let ledger = LedgerSnapshot(accounts: [account(), account("reserve")], transactions: rows)
    let engine = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    let names = ["bank": "Daily", "reserve": "Savings"]
    let all = engine.cashFlow(through: date(3, 31))
    let detail = TransferBreakdown(flow: all, accounts: names)
    #expect(detail.sent == 1100 && detail.received == 400 && detail.net == all.netTransfers)
    #expect(detail.cardPaymentCount == 3 && detail.cardPayments == 800)
    #expect(detail.incoming == 100 && detail.otherSent == 0)
    #expect(detail.incoming - detail.otherSent - detail.cardPayments == detail.net)
    #expect(detail.linked.map(\.amount) == [300])
    #expect(detail.linked.first?.rows.map(\.amount) == [300, -300])
    #expect(detail.unpaired.map(\.amount) == [-700, 100, -100])
    #expect(detail.unpaired.first?.rows.map(\.id) == ["again", "pay"])
    #expect(detail.unpaired.reduce(0) { $0 + $1.amount } == detail.net)
    let feb = TransferBreakdown(flow: engine.cashFlow(containing: date(2, 1)), accounts: names)
    #expect(feb.linked.isEmpty && feb.net == -1000)
    let acrossMonths = try #require(feb.unpaired.first { $0.amount == -300 })
    #expect(acrossMonths.detail.contains("Savings"))
    #expect(acrossMonths.rows == [out])
}

@Test func transferBreakdownDoesNotClaimAConnectionFromNetZeroOrStaleLinks() {
    var debit = row("debit", -80, on: date(2, 2), category: "Transfer")
    var credit = row("credit", 80, on: date(2, 2), accountID: "other", category: "Transfer")
    func breakdown(_ rows: [LedgerTransaction]) -> TransferBreakdown {
        let snapshot = LedgerSnapshot(accounts: [account(), account("other")], transactions: rows)
        let flow = LedgerAnalytics(snapshot: snapshot, calendar: calendar).cashFlow(through: date(3, 1))
        return TransferBreakdown(flow: flow, accounts: [:])
    }
    let equal = breakdown([debit, credit])
    #expect(equal.net == 0 && equal.linked.isEmpty && equal.unpaired.count == 2)
    debit.transferPeer = TransactionKey(credit)
    #expect(breakdown([debit, credit]).linked.isEmpty)
    credit.transferPeer = TransactionKey(debit)
    credit.amount = 75
    let unequal = breakdown([debit, credit])
    #expect(unequal.linked.isEmpty && unequal.net == -5)
    #expect(unequal.unpaired.flatMap(\.rows).count == 2)
}

@Test func customSavingsAndOneSidedPaymentsStayTraceableInCheckingOnlyHistory() {
    let day = date(2, 11)
    let ledger = LedgerSnapshot(accounts: [account()], transactions: [
        row("pay", 900, on: day, category: "Income"),
        row("move", -150, on: day, category: "High-yield savings"),
        row("other", -50, on: day, category: "HYSA"),
        row("fee", -11, on: day, category: "Savings account fees"),
        row("bill", -330, on: day, category: "Credit Card Bill Payment"),
        row("from", 65, on: day, category: "Transfer"),
        row("to", -35, on: day, category: "Transfer")
    ])
    let flow = LedgerAnalytics(snapshot: ledger, calendar: calendar).cashFlow(through: day)
    let detail = TransferBreakdown(flow: flow, accounts: ["bank": "Checking"])
    #expect(flow.transactions(for: .savingsOut).count == 2)
    #expect(flow.netSpending == 11 && flow.netActivity == 389)
    #expect(flow.amount(for: .savingsOut) == -200 && detail.toSavings == 200)
    #expect(flow.diagramBranches.uses == [.spent, .cardPayments, .savingsOut, .transfersOut, .netActivity])
    #expect(flow.diagramBranches.sources == [.income, .transfersIn])
    #expect(detail.cardPayments == 330 && detail.cardPaymentCount == 1)
    #expect(detail.incoming == 65 && detail.otherSent == 35)
    #expect(detail.net == -500 && detail.linked.isEmpty)
}

@Test func savingsPrincipalIsExcludedFromSpendingButInterestAndFeesRemain() {
    let d = date(2, 5)
    let rows = [
        row("to", -600, on: d, category: " HYSA "),
        row("back", 25, on: d, category: "High-Yield Savings Account"),
        row("fee", -2, on: d, category: "HYSA fees"),
        row("yield", 7, on: d, category: "Interest"),
        row("pending", -12, on: d, category: "HYSA", pending: true)
    ]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account()], transactions: rows), calendar: calendar)
    let flow = analytics.cashFlow(through: d)
    #expect(flow.netIncome == 7 && flow.netSpending == 2 && flow.netSavings == 5)
    #expect(flow.netActivity == -570 && flow.netTransfers == -575)
    #expect(flow.amount(for: .savingsIn) == 25 && flow.amount(for: .savingsOut) == -600)
    #expect(flow.merchants(for: .savingsOut).first?.amount == -600)
    #expect(analytics.month(containing: d).expenses == 2)
    #expect(analytics.budgetActivity(category: "HYSA", month: d, through: d).rows.isEmpty)
    #expect(CategoryCatalog.group(of: "hysa") == "Transfers")
    #expect(!SpendingCategory.isTransfer("HYSA interest"))
    #expect(!SpendingCategory.isTransfer("Savings account fee"))
    #expect(!SpendingCategory.isTransfer("Savings on groceries"))
}

@Test func savingsWithBothAccountsLinkedDoesNotChangeNetActivity() {
    var out = row("debit", -120, on: date(2, 28), category: "HYSA")
    var into = row("credit", 120, on: date(3, 1), accountID: "other", category: "Transfer")
    out.transferPeer = TransactionKey(into)
    into.transferPeer = TransactionKey(out)
    let snapshot = LedgerSnapshot(accounts: [account(), account("other")], transactions: [out, into])
    let analytics = LedgerAnalytics(snapshot: snapshot, calendar: calendar)
    let flow = analytics.cashFlow(through: date(3, 1))
    #expect(flow.netActivity == 0 && flow.diagramBranches.sources.isEmpty && flow.diagramBranches.uses.isEmpty)
    #expect(TransferBreakdown(flow: flow, accounts: [:]).linked.count == 1)
    #expect(analytics.cashFlow(containing: date(2, 1)).amount(for: .savingsOut) == -120)
}

@Test func midmonthClosesReconcileEarlierActivityWithoutLeakingItIntoTheChart() {
    let ledger = LedgerSnapshot(accounts: [account(), account("second"), account("foreign", "EUR")], transactions: [
        row("included in close", 10, on: date(2, 8, hour: 19)),
        row("prior", 40, on: date(2, 12)),
        row("pending", -90, on: date(2, 20), pending: true),
        row("other", 120, on: date(2, 15), accountID: "second"),
        row("foreign", 900, on: date(2, 28), accountID: "foreign"),
        row("current", -30, on: date(3, 3), category: "HYSA"),
        row("after", 12, on: date(3, 19))
    ], balances: [
        AccountBalance(accountID: "bank", date: date(2, 8), amount: 50),
        AccountBalance(accountID: "bank", date: date(3, 16), amount: 60),
        AccountBalance(accountID: "second", date: date(2, 21), amount: 100),
        AccountBalance(accountID: "second", date: date(3, 20), amount: 100)
    ])
    let engine = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    let month = engine.balanceComparison(from: date(3, 1), through: date(3, 31))
    #expect(month.difference == 0 && month.closing == 160)
    #expect(month.earlier.map(\.id) == ["prior"] && month.earlierAmount == 40)
    #expect(month.outside.map(\.id) == ["after"] && month.outsideAmount == 12)
    #expect(engine.cashFlow(containing: date(3, 1)).netActivity == -18)
    #expect(engine.balanceComparison(through: date(3, 31)).earlier.isEmpty)
}
