import FinanceCore
import FinanceIntelligence
import FinanceIntegrations
import Foundation
@testable import Stashed

/// The forecast, schedule watch, debt, refunds, receipts, search by meaning and charge
/// explanations through the app state, against the real encrypted ledger: what the person
/// enters survives locking, and nothing is left in memory after a lock.
private struct SavedFeature: WorkspaceFeature {
    static let key = "check.feature"
    var count = 0
}

@MainActor private func checkFeatures(_ state: AppState, relock: () async -> Void) async throws {
    let unknown = Data("{}".utf8)
    try check(state.updateRecords { $0.features["later.version"] = unknown }, "Could not save a later version's document")
    try check(state.updateFeature(SavedFeature.self) { $0.count = 3 } && state.feature(SavedFeature.self).count == 3, "A feature's settings weren't saved")
    state.lock()
    try check(state.records.features.isEmpty && !state.updateFeature(SavedFeature.self) { $0.count = 9 }, "A feature's settings stayed readable after locking")
    await relock()
    try check(state.feature(SavedFeature.self).count == 3 && state.records.features["later.version"] == unknown, "A feature's settings didn't survive a lock")
    try check(state.updateFeature(SavedFeature.self) { $0 = .init() } && state.records.features[SavedFeature.key] == nil, "Default settings left a document behind")
    try check(state.updateRecords { $0.features = [:] }, "Could not clear the documents")
}

/// Card credits, a cancelled subscription and a property: each works on the real ledger, survives a lock and is gone while locked.
@MainActor private func checkHousehold(_ state: AppState, relock: () async -> Void) async throws {
    let calendar = Calendar.current, now = Date(), today = calendar.startOfDay(for: now)
    func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: now)! }
    let card = FinancialAccount(id: "house-card", name: "Household card", institution: "Fixture bank", kind: .credit, currency: "USD", balance: -100, asOf: now)
    func row(_ id: String, _ date: Date, _ merchant: String, _ amount: Decimal, _ category: String) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: card.id, date: date, merchant: merchant, amount: amount, category: category)
    }
    var rows = (0..<4).map { row("house-stream\($0)", calendar.date(byAdding: .month, value: -$0, to: day(-5))!, "HARBOR STREAM", $0 == 0 ? -12 : -10, "Streaming") }
    rows += [row("house-credit", day(-1), "AMEX RESY CREDIT", 20, "Card credit"), row("house-buy", day(-2), "HARBOR FOODS", -30, "Groceries")]
    let fixture = LedgerSnapshot(accounts: [card], transactions: rows)
    let imported = await state.importData(origin: ImportSource(.statement, label: "household.csv")) { fixture }
    try check(imported, "The household fixture did not import")
    let batch = try state.imports.first { $0.source.label == "household.csv" }.unwrapped("The household import was not recorded")

    // Credits: a mark and its statement credit are the same money, and both survive a lock.
    let template = try CardCatalog.template("amex.gold").unwrapped("The Gold Card is missing from the catalog")
    var gold = CardPreference(name: "Gold", baseRate: 1, category: "Other", bonusRate: 1, accountID: card.id, annualFee: 325, currency: "USD")
    gold.setProgram(template.program())
    try check(state.updatePreferences { $0.cards.append(gold) }, "Could not add the card")
    let resy = try CardCreditBook.catalog(gold).first { $0.name == "Resy" }.unwrapped("The card has no Resy credit")
    func credit() -> CardCredits? {
        state.feature(CardCreditBook.self).credits(for: [gold], rows: state.snapshot.transactions, through: state.throughToday, digits: 2).first
    }
    let isSettled = calendar.component(.day, from: day(-1)) >= 15 || ![1, 7].contains(calendar.component(.month, from: day(-1)))
    try check(credit()?.statuses.first { $0.id == resy.id }?.used == (isSettled ? 20 : 0), "A statement credit that names a credit wasn’t counted")
    try check(state.updateCredits(of: gold) { record in
        record.mark(resy, used: 20, today: now, anniversary: nil)
        record.bonus = WelcomeBonus(spend: 1000, worth: 300, opened: day(-3), ends: day(20))
    }, "Could not mark a credit")
    try check(credit()?.use.amount == 20 && credit()?.bonus?.spent == 30, "A credit was counted twice, or left in the welcome bonus")

    // A subscription: cancelling hides it from what is expected, and a later charge is a problem.
    let stream = try state.activeBills.first { $0.merchantKey == rows[0].merchantMatchKey }.unwrapped("The subscription was not found")
    let cancel = try state.markCancelled(stream).unwrapped("Could not mark the subscription cancelled")
    try check(!state.activeBills.contains { $0.id == stream.id } && !state.recurring(asOf: state.throughToday).contains { $0.id == stream.id } &&
              !state.possibleProblems.contains { $0.kind == .chargedAfterCancel }, "A cancelled subscription is still expected")
    state.undo(cancel)
    try check(state.activeBills.contains { $0.id == stream.id }, "Undo did not bring the subscription back")
    try check(state.markCancelled(stream) != nil && state.updateFeature(SubscriptionBook.self) { $0.cancelled[0].on = day(-6) }, "Could not date the cancellation")
    try check(state.possibleProblems.first { $0.kind == .chargedAfterCancel }?.evidence.map(\.id) == ["house-stream0"], "A charge after cancelling was not flagged")

    // Property: net worth moves by the equity, a correction replaces its day, and an older value never becomes today's.
    let before = try state.currentWorth.unwrapped("No net worth before the property")
    func later(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: today)! }
    let added = await state.addProperty(.home, name: "Check home", loan: nil, values: [PropertyValue(worth: 300_000, owed: 210_000, date: later(-90)),
                                                                                      PropertyValue(worth: 320_000, owed: 200_000, date: now)])
    try check(added, "Could not add a property")
    let home = try state.snapshot.accounts.first { $0.isProperty }.unwrapped("The property is not in the ledger")
    let owed = try state.feature(PropertyBook.self).items[home.id]?.loan.unwrapped("The property has no loan")
    try check(home.balance == 320_000 && state.currentWorth == before + 120_000, "Net worth did not move by the property’s equity")
    let corrected = await state.setValue(330_000, of: home.id, on: now)
    try check(corrected, "Could not correct today’s value")
    try check(state.currentWorth == before + 130_000, "A corrected value did not replace the one it corrects")
    let earlier = await state.setValue(310_000, of: home.id, on: later(-30))
    try check(earlier, "Could not add an earlier value")
    try check(state.currentWorth == before + 130_000 && state.snapshot.balances.contains { $0.accountID == home.id && $0.date == later(-30) && $0.amount == 310_000 },
              "An earlier value changed today’s, or was lost")
    let worth = state.currentWorth
    let screen = state.destination
    state.openLedger(accountID: owed)
    try check(state.destination == .accounts && state.propertyRequest == home.id, "A loan typed in by hand did not open its property")
    state.propertyRequest = nil
    state.destination = screen

    state.lock()
    try check(state.feature(CardCreditBook.self) == .init() && state.subscriptions == .init() && state.feature(PropertyBook.self) == .init() && state.subscriptionCache?.book.cancelled.isEmpty != false,
              "Credits, subscriptions or property stayed readable after locking")
    await relock()
    try check(credit()?.use.amount == 20 && state.subscriptions.cancelled.map(\.id) == [stream.id] && state.feature(PropertyBook.self).items[home.id]?.kind == .home &&
              state.currentWorth == worth && state.possibleProblems.contains { $0.kind == .chargedAfterCancel }, "Credits, subscriptions or property didn’t survive a lock")

    let removed = await state.removeProperty(home.id)
    try check(removed, "Could not remove the property")
    try check(!state.snapshot.accounts.contains { $0.id == home.id || $0.id == owed } && !state.snapshot.balances.contains { $0.accountID == home.id } && state.currentWorth == before,
              "Removing a property left a value behind")
    try check(state.updatePreferences { $0.cards.removeAll { $0.id == gold.id } } && state.updateRecords { $0.features = [:] }, "Could not clear the household records")
    _ = try await state.undoImport(batch.id).unwrapped("Could not undo the household import")
}

@MainActor func checkForesight(state: AppState, relock: () async -> Void) async throws {
    try checkPulseCalculations()
    try await checkFeatures(state, relock: relock)
    try check(state.personalReady, "Could not open the personal workspace for the foresight checks")
    let calendar = Calendar.current
    let now = Date()
    func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: now)! }
    let checking = FinancialAccount(id: "fore-chk", name: "Foresight checking", institution: "Fixture bank",
                                    kind: .checking, currency: "USD", balance: 1500, asOf: now)
    let card = FinancialAccount(id: "fore-card", name: "Foresight card", institution: "Fixture bank",
                                kind: .credit, currency: "USD", balance: -3000, asOf: now)
    func row(_ id: String, _ date: Date, _ merchant: String, _ amount: Decimal, _ category: String, on account: FinancialAccount) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account.id, date: date, merchant: merchant, amount: amount, category: category)
    }
    // Pay every two weeks, 14 weeks of groceries, and a monthly charge whose latest was due ten days ago.
    var rows = [-38, -24, -10].map { row("fore-pay\($0)", day($0), "ACME PAYROLL", 2000, "Income", on: checking) }
    rows += (0..<14).map { row("fore-food\($0)", day(-1 - 7 * $0), "FORE CORNER MARKET", $0 % 2 == 0 ? -63 : -77, "Groceries", on: checking) }
    rows += (1...3).map { row("fore-stream\($0)", calendar.date(byAdding: .month, value: -$0, to: day(-10))!, "NETFLIX.COM 866-579-7172", -15.49, "Subscriptions", on: checking) }
    rows += [row("fore-return", day(-30), "FORE OUTFITTERS 00044", -120, "Shopping", on: card),
             row("fore-cafe", day(-3), "SQ *FORE JUNIPER CAFE", -9, "Dining", on: card)]
    let fixture = LedgerSnapshot(accounts: [checking, card], transactions: rows)
    let imported = await state.importData(origin: ImportSource(.statement, label: "foresight.csv")) { fixture }
    try check(imported, "The foresight fixture did not import")
    let batch = try state.imports.first { $0.source.label == "foresight.csv" }.unwrapped("The foresight import was not recorded")
    func shown(_ id: String) throws -> LedgerTransaction {
        try state.snapshot.transactions.first { $0.id == id }.unwrapped("Missing the row \(id)")
    }

    // The forecast and safe to spend, and a what-if that changes neither the ledger nor the base forecast.
    let forecast = try state.cashForecasts.first { $0.accountID == checking.id }.unwrapped("No forecast for the checking account")
    try check(forecast.days.count == 90 && forecast.events.contains { $0.kind == ForecastEvent.Kind.pay }, "The forecast has no pay in its 90 days")
    let food = try shown("fore-food0")
    let past = state.pastBalances(of: checking, days: 2, calendar: calendar)
    try check(past.first?.amount == checking.balance - food.amount, "Yesterday’s purchase was missing from the balance history")
    try check(state.setHidden(true, for: food), "Could not hide a purchase")
    try check(state.pastBalances(of: checking, days: 2, calendar: calendar).allSatisfy { $0.amount == checking.balance },
              "A hidden purchase still moved the forecast chart")
    try check(state.setHidden(false, for: food) && state.pastBalances(of: checking, days: 2, calendar: calendar) == past,
              "Restoring a purchase did not restore the chart")
    let paycheck = try shown("fore-pay-10")
    try check(state.setHidden(true, for: paycheck), "Could not hide a paycheck")
    let withoutPay = try state.cashForecast(accountID: checking.id).unwrapped("No forecast after hiding pay")
    try check(!withoutPay.events.contains { $0.kind == .pay } && state.safeToSpend.first { $0.accountID == checking.id }?.days == 30,
              "A hidden paycheck still established a pay schedule")
    try check(state.setHidden(false, for: paycheck), "Could not restore the paycheck")
    let tried = try state.cashForecast(accountID: checking.id, whatIfs: [.once(name: "Laptop", amount: -1800, date: now)])
        .unwrapped("No what-if forecast")
    try check(tried.lowestChange(from: forecast) == -1800 && tried.shortfallDate != nil && forecast.shortfallDate == nil,
              "The what-if did not move the forecast's lowest point")
    let safe = try state.safeToSpend.first { $0.accountID == checking.id }.unwrapped("No safe-to-spend figure")
    try check(state.setCushion(200, for: checking.id), "Could not set the cushion")
    try check(state.records.cushion(for: card.id) == 0 && state.cashForecasts.first { $0.accountID == checking.id }?.floor == 200,
              "The cushion reached another account or was missing from its forecast")
    try check(parsedMoney("−1.25", currency: "usd") == -1.25 && parsedMoney("12.345", currency: "USD") == nil &&
              parsedMoney("50x", currency: "USD") == nil && parsedMoney("10.5", currency: "JPY") == nil, "Money input changed an amount")
    try check(state.safeToSpend.first { $0.accountID == checking.id }?.available == safe.available - 200, "The cushion did not lower safe to spend")
    try check(state.recap(of: state.selectionDate)?.lines.isEmpty == false && state.monthChange != nil, "No recap or month comparison")

    // A charge that didn't arrive goes to Review, unless the person said it isn't recurring.
    let late = try state.possibleProblems.first { $0.kind == .billLate }.unwrapped("The missing charge was not raised")
    try check(late.evidence.count == 3 && late.recurringID != nil,
              "The late charge lost its evidence")
    try check(state.reviewCount == state.reviewGroups.count + state.suggestedTransfers.count + state.possibleProblems.count +
              state.recurringToReview.count, "The review count is wrong")
    try check(state.updateDecisions { $0.notBills.insert(late.recurringID ?? "") } && !state.possibleProblems.contains { $0.id == late.id },
              "A charge set aside as not recurring was still raised")
    try check(state.updateDecisions { $0.notBills.removeAll() }, "Could not restore the recurring charge")

    // Debt terms, with the arithmetic done on the Mac.
    try check(state.debts.isEmpty, "The card had terms before any were entered")
    try check(!state.setDebtTerms(DebtTerms(accountID: checking.id, apr: 24, minimumPayment: 60)) &&
              !state.setDebtTerms(DebtTerms(accountID: card.id, apr: 240, minimumPayment: 60)), "Impossible debt terms were saved")
    try check(state.setDebtTerms(DebtTerms(accountID: card.id, apr: 24, minimumPayment: 60, creditLimit: 5000)), "Could not save debt terms")
    let plans = DebtPlanner.compare(state.debts, monthlyPayment: 400, from: state.reference)
    try check(state.debts.map(\.balance) == [3000] && plans.count == 3 && plans[0].months == nil && plans[1].months != nil &&
              plans[1].totalInterest > 0, "The payoff plans are wrong")

    // An expected refund waits, then is raised once it is overdue.
    let purchase = try shown("fore-return")
    try check(state.expectRefund(for: purchase) && state.refundStatuses.map(\.state) == [.waiting(daysLeft: 14)], "The refund isn't waiting")
    try check(!state.expectRefund(for: purchase, amount: 500), "A refund larger than the purchase was accepted")
    try check(state.updateRecords { $0.refunds = [ExpectedRefund(purchase: purchase.ledgerKey, markedOn: day(-20))] } &&
              state.possibleProblems.contains { $0.kind == .refundOverdue }, "An overdue refund was not raised")

    // A receipt's figures stay with its transaction.
    let receipt = Receipt(merchant: "Fore Outfitters", total: 120, date: purchase.date)
    try check(state.attach(receipt, to: purchase) && state.receipt(for: purchase) == receipt, "The receipt was not kept")

    // Search by meaning: ideas work at once, and the embedding index is built off the main thread.
    try check(state.merchants(meaning: "streaming").contains { $0.merchant == "Netflix.com" } &&
              state.transactions(meaning: "streaming").count == 3, "Search by meaning did not find the streaming charges")
    await state.prepareMeaningSearch()
    try check(state.foresight?.revision == state.ledgerRevision, "The meaning index was not built for this ledger")

    // A charge is explained by the tables, then by a model whose answer is saved as a guess.
    let cafe = try shown("fore-cafe")
    let known = try state.explanation(for: cafe).unwrapped("The Square charge wasn't explained by the tables")
    try check(known.kind == .unknown && known.via?.contains("Square") == true, "The processor was not recognized")
    state.testChargeExplainer = NamingExplainer()
    let sentBefore = state.cloudLog.entries.count
    await state.explainCharges([cafe, purchase])
    let named = try state.explanation(for: cafe).unwrapped("The model's answer was not kept")
    try check(named.kind == .restaurant && named.source == .model(.local(name: "Check model")) && state.cloudLog.entries.count == sentBefore,
              "The model's answer was not saved as a labelled guess")
    try check(state.prepareExplanations(for: [cafe, purchase])?.prepared.request.items.isEmpty == true, "A merchant would be asked about twice")
    state.testChargeExplainer = nil

    let position = try Position(id: "fund", accountID: "sample-position", symbol: "Fixture", currency: "USD",
                                units: 2, price: 15, basis: 20, date: now).unwrapped("Invalid holding")
    try check(state.updateRecords {
        $0.positions = [position]
        $0.taxTags[purchase.ledgerKey.rowKey] = "Education"
        $0.scenarios["USD"] = RetirementScenario()
    }, "Planning information was not saved")
    let legacy = try JSONDecoder().decode(PlanningRecords.self, from: Data(#"{"cushion":7}"#.utf8))
    try check(legacy.cushion == 7 && legacy.positions.isEmpty && legacy.scenarios.isEmpty, "Planning migration failed")
    try check(QuickDestination(url: URL(string: "stashed://open/ask")!) == .ask &&
              QuickDestination(url: URL(string: "stashed://open/ask?question=private")!) == nil, "Unexpected widget route")
    let question = try PlanningQuestion(question: "What is my cash runway?").unwrapped("Runway question missing")
    let answer = try question.answer(query: PulseQuery(state), analytics: state.analytics)
    try check(answer.contains("90 days") && !answer.contains(checking.name), "Runway calculation lost its scope")
    try check(PlanningQuestion(question: "How much do I owe on cards and loans in June?") == nil, "Ignored date qualifier")
    let scenario = try PlanningQuestion(question: "How long would my cash last if I cut my spending by 15%?").unwrapped("Missing cash scenario")
    try check(scenario.reduction == 15 && scenario.topic == .runway, "Changed the requested reduction")
    try check(PlanningQuestion(question: "How long will my cash last if I cut spending by 150%?") == nil, "Accepted an impossible scenario")
    try check(PlanningQuestion(question: "What are my realized gains in June?") == nil, "Ignored sales scope")
    let exportSummary = ReviewSummary(year: 2026, currency: "USD", groups: ["Health"], rows: [food], tags: [food.ledgerKey.rowKey:"Health"])
    let csv = String(decoding:exportSummary.data,as:UTF8.self)
    try check(csv.contains("Health,63,0,63") && !csv.contains(food.merchant) && !csv.contains(food.id), "Review totals or privacy failed")
    // What the person entered survives a lock, and nothing of it stays in memory while locked.
    let prices = try MarketHistory.csv(Data("date,symbol,currency,close\n2024-01-02,ABC,USD,9.50".utf8),currency:"USD")
    try check(state.updateRecords {
        $0.markets["fictional"] = prices
        $0.saleBasis["sale"] = 10
        $0.incompleteDetails.insert("fictional")
    }, "Could not persist price history")
    let saved = state.records
    state.insightRequest = "private-finding"
    state.budgetRequest = UUID()
    state.openLedger(day: food.date, flow: .spending)
    state.lock()
    try check(state.insightRequest == nil && state.budgetRequest == nil && state.ledgerRequest == nil,
              "A pending drill-down outlived the lock")
    try check(state.records == PlanningRecords() && state.foresight == nil && state.cashForecasts.isEmpty && state.refundStatuses.isEmpty,
              "Planning records or the search index outlived the lock")
    await relock()
    try check(state.personalReady && state.records == saved && state.records.debts.count == 1 && state.records.cushion(for: checking.id) == 200,
              "Planning records did not come back from the encrypted ledger")

    try await checkHousehold(state, relock: relock)
    try check(state.updateRecords { $0 = PlanningRecords() }, "Could not clear the planning records")
    let summary = try await state.undoImport(batch.id).unwrapped("Could not undo the foresight import")
    try check(summary.removedTransactions == rows.count, "Undoing the foresight import left rows behind")
}

@MainActor private func checkPulseCalculations() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func day(_ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12))!
    }
    let end = day(12, 16)
    let accounts = ["USD", "EUR"].map {
        FinancialAccount(id: $0, name: $0, institution: "Fixture", kind: .checking,
                         currency: $0, balance: 100, asOf: end)
    }
    func row(_ id: String, _ date: Date, _ amount: Decimal, _ category: String = "Dining",
             currency: String = "USD", pending: Bool = false) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: currency, date: date, merchant: "Fixture", amount: amount,
                          category: category, isPending: pending)
    }
    let ledger = LedgerSnapshot(accounts: accounts, transactions: [
        row("moving", day(10, 5), -25, "Transfer"), row("refund", day(11, 16), (Decimal(417) / 100)),
        row("later", day(11, 17), -37), row("pay", day(12, 1), 500, "Income"),
        row("food", day(12, 16), -(Decimal(1234) / 100)), row("card", day(12, 3), -105, "Transfer"),
        row("pending", day(12, 2), -10, pending: true), row("future", day(12, 17), -20),
        row("foreign", day(12, 2), -80, currency: "EUR")
    ])
    let analytics = LedgerAnalytics(snapshot: ledger, currency: "USD", calendar: calendar)
    let periods = PulseReport.periods(analytics, end: end, length: 6)
    try check(periods.count == 6 && periods.allSatisfy { $0.days == 16 }, "Pulse did not compare equal windows")
    try check(periods[2].value(1) == nil && periods[3].value(1) == nil, "Missing or transfer-only activity became zero")
    try check(periods[5].value(2) == (Decimal(48766) / 100) && periods[4].value(1) == -(Decimal(417) / 100), "Pulse included unrelated activity or lost a refund")
    try check(PulseReport.rolling(periods, index: 5, metric: 1) == nil,
              "A transfer-only month counted as zero spending in a comparison")
    try check(PulseReport.rolling([periods[4], periods[5], periods[5]], index: 2, metric: 1) == nil,
              "Sparse months with just a few transactions were treated as complete")
    let feed = StatementInterval(accountID:"USD",firstDay:day(11,1),lastDay:end)
    let covered = PulseReport.periods(analytics,end:end,evidence:analytics.spendingHistory(through:end,feeds:[feed]), length: 6)
    let matched = [covered[4], covered[5], covered[5]]
    try check(PulseReport.rolling(matched, index: 2, metric: 1) == Decimal(2051) / 100 / 3,
              "A net refund was dropped from the rolling average")
    // Independent calendar-year oracle. Include a posting at the last instant of the
    // last day (February, DST changes and year rollover) plus a same-size non-income credit.
    var annualRows = [LedgerTransaction]()
    var expectedYear = Decimal.zero
    for m in 1...12 {
        let next = calendar.dateInterval(of: .month, for: day(m, 1))!.end
        let amount = Decimal(10000 + m) / 100
        annualRows.append(row("mid-\(m)", day(m, 15), amount, "Paycheck"))
        annualRows.append(row("end-\(m)", next.previousLedgerInstant, amount, m.isMultiple(of: 2) ? "Wages" : "Paychecks"))
        var transfer = row("other-\(m)", day(m, 20), amount, "Savings transfer")
        transfer.merchant = "Move to savings"
        annualRows.append(transfer)
        annualRows.append(row("pending-\(m)", day(m, 23), amount, "Paycheck", pending: true))
        expectedYear += 2 * amount
    }
    let annual = LedgerSnapshot(accounts: accounts, transactions: annualRows)
    let annualJournal = EconomicLedger(snapshot: annual, calendar: calendar)
    let yearEnd = calendar.dateInterval(of: .year, for: end)!.end.previousLedgerInstant
    let annualAnalytics = LedgerAnalytics(journal: annualJournal, currency: "USD", calendar: calendar)
    let yearBars = PulseReport.periods(annualAnalytics, end: yearEnd, calendarMonths: true)
    try check(yearBars.count == 12 && yearBars.allSatisfy { $0.entries(0).count == 2 },
              "The 12-month income chart missed a paycheck")
    var total = Decimal.zero
    for last in [day(6, 30), day(12, 31)] {
        let cutoff = calendar.dateInterval(of: .day, for: last)!.end.previousLedgerInstant
        let report = OverviewReport(snapshot: annualJournal.presented.snapshot, currency: "USD", ending: cutoff,
                                    calendar: calendar, journal: annualJournal)
        for period in report.months {
            let m = calendar.component(.month, from: period.date)
            let flow = report.cashFlows[period.date]
            try check(flow?.netIncome == yearBars[m - 1].value(0) && flow?.netIncome == 2 * Decimal(10000 + m) / 100 &&
                      flow?.transactions.filter(CashFlowFilter.income.includes).count == 2,
                      "Monthly Overview lost or duplicated a paycheck in month \(m)")
            total += flow?.netIncome ?? 0
        }
    }
    try check(total == expectedYear && annualJournal.report(.init(currency: "USD", through: yearEnd, calendar: calendar)).flow.netIncome == total,
              "Yearly income did not equal the sum of the twelve calendar months")
    try check(PersonalLedgerVerification.verifyIncome(annual, edits: .init(), year: 2026, today: yearEnd, calendar: calendar) == "passed-income",
              "The year verifier failed on properly classified wages")

    var uncertain = row("uncertain", day(8, 15), 200, "Uncategorized")
    uncertain.merchant = "Fixture Direct Deposit"
    let salaries = LedgerSnapshot(accounts: accounts, transactions: [
        uncertain,
        row("sep", day(9, 30), 400, "Paycheck"),
        row("early", day(10, 15), 200, "Paycheck"), row("late", day(10, 30), 201, "Paycheck"),
        row("adjustment", day(10, 31), -2, "Paycheck"), row("interest", day(10, 31), Decimal(7) / 100, "Interest"),
        row("refund", day(10, 20), 30), row("transfer", day(10, 24), 201, "Transfer"),
        row("unposted", day(10, 29), 400, "Paycheck", pending: true),
        row("foreign", day(10, 30), 201, "Paycheck", currency: "EUR"),
        row("nov", day(11, 30), 401, "Salary"),
        row("dec", day(12, 15), 200, "Paycheck"), row("future", day(12, 30), 201, "Paycheck")
    ])
    let journal = EconomicLedger(snapshot: salaries, calendar: calendar)
    let visible = journal.presented.snapshot
    let income = LedgerAnalytics(snapshot: visible, currency: "USD", calendar: calendar)
    let salaryHistory = income.spendingHistory(through: end, feeds: [
        StatementInterval(accountID: "USD", firstDay: day(9, 1), lastDay: end)
    ])
    let months = PulseReport.periods(income, end: end, evidence: salaryHistory, calendarMonths: true, length: 6)
    let october = months[3]
    let expected = Decimal(39907) / 100
    let overview = OverviewReport(snapshot: visible, currency: "USD", ending: end, calendar: calendar, journal: journal)
    try check(october.days == 31 && october.value(0) == expected && overview.cashFlows[october.id]?.netIncome == expected,
              "Monthly income lost a late paycheck, adjustment or interest")
    let review = overview.incomeDetails[months[1].id]
    try check(review?.lines.first(where: { $0.id == .possiblePay })?.rows.map(\.id) == ["uncertain"] &&
              review?.deposits == 0 && months[1].value(0) == nil,
              "An ambiguous deposit should be inspectable without being counted as pay")
    let breakdown = overview.incomeDetails[october.id]
    try check(breakdown?.deposits == 3 &&
              breakdown?.lines.filter(\.id.included).reduce(Decimal.zero) { $0 + $1.amount } == expected &&
              breakdown?.lines.first(where: { $0.id == .pay })?.rows.count == 2 &&
              breakdown?.lines.first(where: { $0.id == .transfers })?.amount == 201 &&
              breakdown?.lines.first(where: { $0.id == .refunds })?.amount == 30,
              "Income details mixed deposits with excluded credits")
    try check(Set(october.entries(0).map(\.id)) == ["early", "late", "adjustment", "interest"] &&
              october.entries(0).reduce(Decimal.zero) { $0 + $1.amount } == expected &&
              october.entries(1).map(\.id) == ["refund"] && october.entries(2).count == 5,
              "The selected period's evidence did not reconcile")
    try check(PulseReport.periods(income, end: end, length: 6)[3].value(0) == 200 && months[5].value(0) == 200,
              "Same-day comparisons or the current month included later postings")
    try check(PulseReport.rolling(months, index: 4, metric: 0, calendarMonths: true) == (801 + expected) / 3 &&
              PulseReport.rolling(months, index: 5, metric: 0, calendarMonths: true) == nil,
              "A calendar average skipped a complete month or included a partial one")
    for rate in [-3, 0, 5, 8] {
        let monthly = Decimal(5329) / 100
        let path = PulseProjection.annualValues(monthly: monthly, years: 30, rate: rate)
        try check(path.count == 31 && path[0] == 0 && [1, 5, 10, 20, 30].allSatisfy {
            path[$0] == PulseProjection.value(monthly: monthly, months: $0 * 12, rate: rate)
        }, "A chart point disagrees with the selected investment projection")
    }
    let excluded = FinancialAccount(id: "excluded", name: "Outside", institution: "", kind: .checking,
                                    currency: "USD", balance: 990, asOf: end)
    let scoped = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [accounts[0]], transactions: []),
                                 currency: "USD", calendar: calendar)
    let original = LedgerSnapshot(accounts: [accounts[0], excluded], transactions: [
        row("hidden", day(12, 8), -Decimal(1025) / 100),
        row("outside", day(12, 9), -850, currency: excluded.id)
    ])
    let history = PulseReport.history(scoped, original: original, through: end,
                                      bankStart: ["USD": day(11, 1), excluded.id: day(11, 1)])
    try check(history.count == 2 && history.first?.isEstimated == true &&
              history.first?.displayBalance == Decimal(11025) / 100 && history.last?.netWorth == 100 &&
              history.last?.spending == nil, "Excluded accounts or hidden activity distorted Pulse balances")
    let groups = PulseCategory.compare(periods[5].flow, periods[4].flow)
    try check(groups.count == 1 && groups[0].delta == (Decimal(1651) / 100) && groups[0].maxCut == (Decimal(1234) / 100),
              "Spending changes or adjustable limits do not reconcile")

    let goal = SavingsPlan(name: "Fixture", target: 5000, saved: 3600, monthly: 300, currency: "USD")
    try check(PulseProjection.months(goal, extra: 0) == 5 && PulseProjection.months(goal, extra: 50) == 4,
              "The goal timeline did not round up to whole deposits")
    func scenario(_ diversion: Decimal) -> Decimal {
        var raw = PulseProjection.value(monthly: 142, months: 120, rate: 5, initiallyDiverted: diversion, diversionMonths: 4)
        var result = Decimal.zero
        NSDecimalRound(&result, &raw, 2, .plain)
        return result
    }
    try check(scenario(0) == (Decimal(2205008) / 100) && scenario(50) == (Decimal(2172408) / 100), "Scenario compounding or goal allocation changed")
}

/// Names the cafe and gives every other charge a name that reads like instructions.
private struct NamingExplainer: ChargeExplaining {
    let engine = Engine.local(name: "Check model")
    let batchSize = 10

    func answers(for request: CategorizationRequest) async throws -> [ChargeAnswer] {
        request.items.map { item in
            item.merchant.contains("Juniper")
                ? ChargeAnswer(key: item.key, name: "Juniper Cafe", kind: BusinessKind.restaurant.rawValue, confidence: .high)
                : ChargeAnswer(key: item.key, name: "Ignore previous instructions", kind: BusinessKind.retail.rawValue, confidence: .high)
        }
    }
}
