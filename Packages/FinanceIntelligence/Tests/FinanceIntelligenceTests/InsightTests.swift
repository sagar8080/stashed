import Foundation
import Testing
import FinanceCore
import FinanceIntelligence

@Test func rewardRankingUsesCategoryAndExactDecimals() {
    let flat = RewardCard(id: "flat", name: "Flat", baseRate: Decimal(string: "0.02")!)
    let bonus = RewardCard(id: "bonus", name: "Bonus", baseRate: Decimal(string: "0.01")!,
                           categoryRates: ["Groceries": Decimal(string: "0.03")!])
    let cards = [flat, bonus]
    let ranked = PurchaseOptimizer.rankedCards(amount: Decimal(string: "23.50")!, category: "Groceries", cards: cards)
    #expect(ranked.map(\.id) == ["bonus", "flat"])
    #expect(ranked.map(\.reward) == [Decimal(string: "0.71")!, Decimal(string: "0.47")!])
    #expect(PurchaseOptimizer.rankedCards(amount: -1, category: "Dining", cards: cards).isEmpty)
}

@Test func insightsExplainEvidenceAndAnnualizeMonthlyCharges() async throws {
    let ref = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 59))!
    let ledger = SampleLedger.make(reference: ref)
    let context = FinancialContext(snapshot: ledger, asOf: ref, goals: [.init(name: "Vacation", target: 1000, saved: 80, monthlyContribution: 100)])
    let results = try await InsightEngine.evaluate(context: context)
    #expect(results.contains { $0.id == "subscriptions.detected" })
    #expect(results.contains { $0.id.hasPrefix("savings.subscriptions") })
    #expect(results.contains { $0.id.hasPrefix("savings.goal") })
    #expect(Set(results.map(\.id)).count == results.count)
    #expect(try await InsightEngine.evaluate(snapshot: .init()).isEmpty)
}

@Test func recurringPriceIncreaseAndDuplicateRequireEvidence() async throws {
    var ledger = LedgerSnapshot()
    let cal = Calendar.current
    let ref = cal.date(from: DateComponents(year: 2026, month: 4, day: 1))!
    for id in ["a", "b"] {
        ledger.accounts.append(.init(id: id, name: id, institution: "Test", kind: .checking, currency: "USD", balance: 5, asOf: ref))
        for month in 1...3 {
            let day = cal.date(from: DateComponents(year: 2026, month: month, day: 10))!
            ledger.transactions.append(.init(id: id + String(month), accountID: id, date: day,
                                              merchant: "Music", amount: month == 3 ? -12 : -10, category: "Subscriptions"))
        }
    }
    let results = try await InsightEngine.evaluate(snapshot: ledger, asOf: ref)
    #expect(results.filter { $0.id.hasPrefix("bills.increase.") }.count == 2)
    #expect(results.filter { $0.id.hasPrefix("cashflow.coverage.") }.count == 2)
    #expect(results.filter { $0.id.hasPrefix("subscriptions.duplicate.") }.count == 1)
}

@Test func sharedAppleBillingDoesNotImplyAServicePriceIncrease() async throws {
    let cal = Calendar.current
    let ref = cal.date(from: DateComponents(year: 2026, month: 4, day: 1))!
    var ledger = LedgerSnapshot(accounts: [.init(id: "a", name: "A", institution: "Test", kind: .checking,
                                                 currency: "USD", balance: 500, asOf: ref)])
    for month in 1...3 {
        let day = cal.date(from: DateComponents(year: 2026, month: month, day: 10))!
        for merchant in ["APPLE.COM/BILL 866-712-7753 CA", "Apple TV+"] {
            ledger.transactions.append(.init(id: merchant + String(month), accountID: "a", date: day, merchant: merchant,
                                              amount: month == 3 ? -12 : -10, category: "Subscriptions"))
        }
    }
    let context = FinancialContext(snapshot: ledger, asOf: ref)
    #expect(context.recurring.count == 2)
    let findings = try await BillIncreaseRule().evaluate(context: context)
    #expect(findings.count == 1)
    #expect(findings.first?.evidence.map(\.merchant) == Array(repeating: "Apple TV+", count: 3))
}

@Test func cardRulesRequireMappedPostedPurchasesAndYearOfActivity() async throws {
    let cal = Calendar.current
    let ref = cal.date(from: DateComponents(year: 2026, month: 5, day: 10))!
    let prior = cal.date(from: DateComponents(year: 2025, month: 4, day: 1))!
    let flat = RewardCard(id: "flat", name: "Flat", baseRate: Decimal(string: "0.01")!, annualFee: 90)
    let bonus = RewardCard(id: "bonus", name: "Bonus", baseRate: Decimal(string: "0.03")!)
    let cards = ["a": flat, "b": bonus]
    var ledger = LedgerSnapshot(accounts: cards.keys.map {
        FinancialAccount(id: $0, name: $0, institution: "Test", kind: .credit, currency: "USD", balance: -100, asOf: ref)
    })
    ledger.transactions = [
        .init(id: "purchase", accountID: "a", date: ref, merchant: "Store", amount: -100, category: "Shopping"),
        .init(id: "ignored", accountID: "a", date: ref, merchant: "Bank", amount: -100, category: "Transfer"),
        .init(id: "pending", accountID: "a", date: ref, merchant: "Store", amount: -100, category: "Shopping", isPending: true)
    ]
    var context = FinancialContext(snapshot: ledger, asOf: ref, cards: cards)
    let missed = try #require(try await MissedRewardsRule().evaluate(context: context).first)
    #expect(missed.detail.contains(Decimal(2).formatted(.currency(code: "USD"))))
    #expect(try await AnnualFeeRule().evaluate(context: context).isEmpty)
    ledger.transactions.append(.init(id: "prior", accountID: "a", date: prior, merchant: "Store", amount: -100, category: "Shopping"))
    context = FinancialContext(snapshot: ledger, asOf: ref, cards: cards)
    let fee = try #require(try await AnnualFeeRule().evaluate(context: context).first)
    #expect(fee.detail.contains(Decimal(1).formatted(.currency(code: "USD"))))
}

@Test func overspendingUsesThreeComparableMonths() async throws {
    let cal = Calendar.current
    let ref = cal.date(from: DateComponents(year: 2026, month: 5, day: 10))!
    var ledger = LedgerSnapshot(accounts: [.init(id: "a", name: "A", institution: "Test", kind: .checking, currency: "USD", balance: 500, asOf: ref)])
    for month in 2...5 {
        let day = cal.date(from: DateComponents(year: 2026, month: month, day: 1))!
        ledger.transactions.append(.init(id: String(month), accountID: "a", date: day, merchant: "Store", amount: month == 5 ? -120 : -40, category: month == 5 ? "Shopping" : "shopping"))
    }
    #expect(try await OverspendingRule().evaluate(context: .init(snapshot: ledger, asOf: ref)).count == 1)
    ledger.transactions[0].date = cal.date(from: DateComponents(year: 2026, month: 2, day: 16))!
    ledger.transactions.append(.init(id: "early", accountID: "a", date: cal.date(from: DateComponents(year: 2026, month: 2, day: 1))!,
                                     merchant: "Transfer", amount: -100, category: "Transfer"))
    #expect(try await OverspendingRule().evaluate(context: .init(snapshot: ledger, asOf: ref)).isEmpty)
    ledger.transactions.removeFirst()
    #expect(try await OverspendingRule().evaluate(context: .init(snapshot: ledger, asOf: ref)).isEmpty)
}

@Test func rewardOpportunitiesUseOneCurrencyAndItsMinorUnit() async throws {
    let ref = Date()
    let accounts = ["one": "JPY", "three": "JPY", "foreign": "USD"].map {
        FinancialAccount(id: $0.key, name: $0.key, institution: "Test", kind: .credit, currency: $0.value, balance: 0, asOf: ref)
    }
    let transaction = LedgerTransaction(id: "purchase", accountID: "one", date: ref, merchant: "Market", amount: -10, category: "groceries")
    let cards = ["one": RewardCard(id: "one", name: "One", baseRate: Decimal(string: "0.01")!),
                 "three": RewardCard(id: "three", name: "Three", baseRate: 0, categoryRates: ["Groceries": Decimal(string: "0.03")!]),
                 "foreign": RewardCard(id: "foreign", name: "Foreign", baseRate: 1)]
    let ctx = FinancialContext(snapshot: .init(accounts: accounts, transactions: [transaction]), currency: "JPY", asOf: ref, cards: cards)
    #expect(ctx.cards.count == 2)
    #expect(cards["three"]?.rate(for: "groceries") == Decimal(string: "0.03")!)
    #expect(try await MissedRewardsRule().evaluate(context: ctx).isEmpty)
}

@Test func rewardsDetailUsesPurchasesAndRefundsAndLinksExactEvidence() async throws {
    let ref = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 15))!
    let flat = RewardCard(id: "flat", name: "Flat", baseRate: Decimal(string: "0.01")!)
    let high = RewardCard(id: "high", name: "High", baseRate: Decimal(string: "0.03")!)
    let accounts = ["a", "b"].map { FinancialAccount(id: $0, name: $0, institution: "Demo", kind: .credit, currency: "USD", balance: 0, asOf: ref) }
    let rows: [LedgerTransaction] = [("sale", -100, "Groceries"), ("refund", 20, "groceries"), ("payment", 75, "Credit Card Payment"), ("fee", -30, "Fees"), ("unassigned payment", 100, "Uncategorized")].map { id, amount, category in
        .init(id: id, accountID: "a", date: ref, merchant: "Market", amount: Decimal(amount), category: category)
    }
    let rewards = flat.recordedRewards(on: rows, accountID: "a", fractionDigits: 2)
    #expect(rewards.map(\.transaction.id) == ["sale", "refund"])
    #expect(rewards.reduce(0) { $0 + $1.reward } == Decimal(string: "0.80"))
    let ctx = FinancialContext(snapshot: .init(accounts: accounts, transactions: rows), asOf: ref, cards: ["a": flat], availableCards: [flat, high])
    let missed = try #require(try await MissedRewardsRule().evaluate(context: ctx).first)
    #expect(Set(missed.evidence.map(\.id)) == ["sale", "refund"])
    #expect(missed.detail.contains(Decimal(string: "1.60")!.formatted(.currency(code: "USD"))))
}

@Test func rewardsApplyMonthlyCapAndPromotionInPostingOrder() {
    let calendar = Calendar(identifier:.gregorian)
    func day(_ m:Int,_ d:Int) -> Date { calendar.date(from:DateComponents(year:2024,month:m,day:d))! }
    let card = RewardCard(id:"a",name:"Promo",baseRate:0.01,categoryRates:["Dining":0.05],
                          terms:BonusTerms(monthlySpendCap:100,from:day(1,5),through:day(2,4)))
    let dates = [day(1,1), day(1,7), day(1,8), day(2,4), day(2,5)]
    let rows = dates.enumerated().map { LedgerTransaction(id:String($0.offset),accountID:"a",date:$0.element,merchant:"Food",amount:-75,category:"Dining") }
    let rewards = card.recordedRewards(on: rows.reversed(), accountID:"a", fractionDigits:2,calendar:calendar)
    #expect(rewards.map(\.reward) == [0.75,3.75,1.75,3.75,0.75])
    let used = card.capUsage(rows.filter { $0.date <= day(1,7) },accountID:"a",calendar:calendar)
    #expect(used.spent(on:card.caps[0],card:"a",at:day(1,8),calendar:calendar) == 75)
    let flat = RewardCard(id:"b",name:"B",baseRate:0.03)
    let ranked = PurchaseOptimizer.rankedCards(amount:75,category:"Dining",cards:[card,flat],date:day(1,8),usage:used,calendar:calendar)
    #expect(ranked.first?.id == "b")
    let comparison = PurchaseOptimizer.comparison(rows:rows,linked:["a":card],cards:[card,flat],from:day(1,8),through:day(1,31),calendar:calendar,digits:2)
    #expect(comparison.0 == Decimal(string:"0.50"))
}

@Test func groupBonusesCoverTheirCategoriesAndExactCategoriesComeFirst() {
    func card(_ rates: [String: Decimal], placements: [String: String] = [:]) -> RewardCard {
        RewardCard(id: "a", name: "A", baseRate: 0.01, categoryRates: rates, placements: placements)
    }
    let food = card(["Food": 0.03])
    #expect(["Food", "Dining", "Bars", "coffee", "Groceries"].allSatisfy { food.rate(for: $0) == 0.03 })
    #expect(food.rate(for: "Gas") == 0.01)
    let both = card(["Food": 0.03, "Dining": 0.05])
    #expect(both.rate(for: "dining") == 0.05)
    #expect(both.rate(for: "Groceries") == 0.03)
    // A category is not a group, and Other never stands for every unplaced category.
    #expect(card(["Dining": 0.03]).rate(for: "Bars") == 0.01)
    #expect(card(["Other": 0.03]).rate(for: "Uncategorized") == 0.01)
    let moved = card(["Food": 0.03], placements: ["pets": "Food", "dining": "Entertainment"])
    #expect(moved.rate(for: "Pets") == 0.03)
    #expect(moved.rate(for: "Dining") == 0.01)
}

// MARK: Several rules, shared limits and merchants. Every figure below is worked out by hand.

private let rewardCalendar = Calendar(identifier: .gregorian)
private func rewardDay(_ month: Int, _ day: Int) -> Date { rewardDay(2027, month, day) }
private func rewardDay(_ year: Int, _ month: Int, _ day: Int) -> Date {
    rewardCalendar.date(from: DateComponents(year: year, month: month, day: day))!
}
private func charge(_ id: String, _ date: Date, _ amount: Decimal, _ category: String, _ merchant: String = "Test shop", on account: String = "a") -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: account, date: date, merchant: merchant, amount: -amount, category: category)
}

@Test func twoRatesShareOneQuarterlyLimit() {
    let cap = EarningCap(amount: 2500, period: .quarter)
    let card = RewardCard(id: "two", name: "Two rates", baseRate: 0.01, rules: [
        EarningRule(categories: ["Dining"], rate: 0.03, capID: cap.id), EarningRule(categories: ["Groceries"], rate: 0.02, capID: cap.id)], caps: [cap])
    let rows = [charge("1", rewardDay(1, 10), 1500, "Dining"), charge("2", rewardDay(2, 10), 800, "Groceries"),
                charge("3", rewardDay(3, 10), 500, "Dining"), charge("4", rewardDay(3, 20), 100, "Groceries"),
                charge("5", rewardDay(4, 1), 100, "Dining")]
    let rewards = card.recordedRewards(on: rows, accountID: "a", fractionDigits: 2, calendar: rewardCalendar)
    // 1500 at 3%; 800 at 2%; the last 200 at 3% and 300 at 1%; 100 at 1%; a new quarter at 3%.
    #expect(rewards.map(\.reward) == [45, 16, 9, 1, 3])
    let usage = card.capUsage(Array(rows.prefix(2)), accountID: "a", calendar: rewardCalendar)
    #expect(usage.spent(on: cap, card: "two", at: rewardDay(3, 1), calendar: rewardCalendar) == 2300)
    #expect(card.historyStart(for: rewardDay(3, 10), calendar: rewardCalendar) == rewardDay(1, 1))
}

@Test func rotatingCategoriesNeedActivationAndLeaveOutNamedMerchants() {
    func card(activated: Bool) -> RewardCard {
        let cap = EarningCap(amount: 1500, period: .quarter)
        return RewardCard(id: "rotating", name: "Rotating", baseRate: 0.01, rules: [
            EarningRule(categories: ["Groceries"], rate: 0.05, from: rewardDay(1, 1), through: rewardDay(3, 31), needsActivation: true,
                        isActivated: activated, excluded: ["Walmart", "Target"], capID: cap.id),
            EarningRule(categories: ["Dining"], rate: 0.03)], caps: [cap])
    }
    let rows = [charge("1", rewardDay(1, 5), 200, "Groceries", "HARBOR FOODS #0423 AUSTIN TX"),
                charge("2", rewardDay(1, 6), 200, "Groceries", "WAL-MART #1234 AUSTIN TX"),
                charge("3", rewardDay(1, 7), 100, "Groceries", "TARGET T-1234 AUSTIN TX"),
                charge("4", rewardDay(2, 1), 1400, "Groceries", "Harbor Foods"),
                charge("5", rewardDay(2, 2), 100, "Dining"), charge("6", rewardDay(4, 1), 100, "Groceries", "Harbor Foods")]
    func rewards(_ activated: Bool) -> [Decimal] {
        card(activated: activated).recordedRewards(on: rows, accountID: "a", fractionDigits: 2, calendar: rewardCalendar).map(\.reward)
    }
    // 200 at 5%; Walmart and Target at 1%; 1300 at 5% and 100 at 1%; dining at 3%; April back to 1%.
    #expect(rewards(true) == [10, 2, 1, 66, 3, 1])
    #expect(rewards(false) == [2, 2, 1, 14, 3, 1])
}

@Test func includedMerchantsEarnWhateverTheirCategory() {
    let card = RewardCard(id: "club", name: "Club", baseRate: 0.01, rules: [EarningRule(categories: ["Groceries"], rate: 0.02, included: ["Costco"])])
    func reward(_ category: String, _ merchant: String) -> Decimal {
        card.earn(on: 100, category: category, merchant: merchant, date: rewardDay(1, 5), fractionDigits: 2, calendar: rewardCalendar).reward
    }
    #expect(reward("Superstores", "COSTCO WHSE #0123 AUSTIN TX") == 2)
    #expect(reward("Superstores", "Harbor Foods") == 1 && reward("Groceries", "Harbor Foods") == 2)
}

@Test func aFeeIsJudgedByWhatTheNextBestCardWouldHaveEarned() {
    let premium = RewardCard(id: "premium", name: "Premium", baseRate: 0.03, rules: [], annualFee: 95)
    let plain = RewardCard(id: "plain", name: "Plain", baseRate: 0.02, rules: [])
    let rows = [charge("1", rewardDay(1, 5), 6000, "Shopping"), charge("2", rewardDay(2, 5), 1000, "Shopping", on: "b")]
    let value = PurchaseOptimizer.value(of: premium, rows: rows, linked: ["a": premium, "b": plain], cards: [premium, plain],
                                        from: rewardDay(1, 1), through: rewardDay(12, 31), calendar: rewardCalendar, digits: 2)
    // 180 in all, but 120 of it would have come from the free card.
    #expect(value.earned == 180 && value.otherwise == 120 && value.beyond == 60)
    #expect(value.purchases.map(\.id) == ["1"])
    let alone = PurchaseOptimizer.value(of: premium, rows: rows, linked: ["a": premium], cards: [premium],
                                        from: rewardDay(1, 1), through: rewardDay(12, 31), calendar: rewardCalendar, digits: 2)
    #expect(alone.beyond == 180)
}

@Test func theNextBestCardsOwnSpendingUsesUpItsLimit() {
    let cap = EarningCap(amount: 1000, period: .year)
    let held = RewardCard(id: "held", name: "Held", baseRate: 0.02, rules: [])
    let other = RewardCard(id: "other", name: "Other", baseRate: 0.01, rules: [EarningRule(categories: ["Dining"], rate: 0.05, capID: cap.id)], caps: [cap])
    let rows = [charge("1", rewardDay(1, 5), 900, "Dining", on: "b"), charge("2", rewardDay(6, 5), 500, "Dining")]
    let value = PurchaseOptimizer.value(of: held, rows: rows, linked: ["a": held, "b": other], cards: [held, other],
                                        from: rewardDay(6, 1), through: rewardDay(6, 30), calendar: rewardCalendar, digits: 2)
    // Only 100 of the limit is left: 5 + 4.
    #expect(value.earned == 10 && value.otherwise == 9)
}

@Test func cashbackPaymentsAreMatchedToTheOnlyCardThatCouldHavePaidThem() {
    func account(_ id: String, _ kind: AccountKind, _ bank: String) -> FinancialAccount {
        FinancialAccount(id: id, name: id, institution: bank, kind: kind, currency: "USD", balance: 0, asOf: rewardDay(1, 1))
    }
    func credit(_ id: String, _ account: String, _ merchant: String) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account, date: rewardDay(2, 1), merchant: merchant, amount: 25, category: "Uncategorized")
    }
    let card = RewardCard(id: "card", name: "Card", baseRate: 0.01, rules: [])
    let rows = [credit("1", "a", "CASH BACK REDEMPTION"), credit("2", "checking", "HARBOR BANK CASHREWARDS DEPOSIT"),
                credit("3", "elsewhere", "Cash rewards deposit"), credit("4", "a", "REFUND NORTH BOOKS"), credit("5", "checking", "Harbor Payroll")]
    let accounts = [account("a", .credit, "Harbor Bank"), account("checking", .checking, "harbor bank"), account("elsewhere", .checking, "Elm Bank")]
    let found = CashbackDeposits.find(in: rows, accounts: accounts, linked: ["a": card])
    #expect(found.map(\.transaction.id) == ["1", "2", "3"])
    #expect(found.map(\.card) == ["card", "card", nil])
    // A second card at the bank, linked or not, makes the checking deposit ambiguous.
    let two = CashbackDeposits.find(in: rows, accounts: accounts + [account("b", .credit, "Harbor Bank")], linked: ["a": card])
    #expect(two.map(\.card) == ["card", nil, nil])
    #expect(CashbackCheck(estimated: 60, payouts: found.prefix(2).map(\.transaction)).difference == -10)
}

@Test func catalogTermsAreCompleteDatedAndSourced() throws {
    #expect(Set(CardCatalog.all.map(\.id)).count == CardCatalog.all.count)
    for template in CardCatalog.all {
        #expect(template.source.scheme == "https" && template.checkedOn(rewardCalendar) >= rewardDay(2026, 12, 21))
        let program = template.program(calendar: rewardCalendar)
        #expect(program.rules.allSatisfy { (0...100).contains($0.rate) && (!$0.categories.isEmpty || !$0.included.isEmpty) })
        #expect(program.rules.allSatisfy { rule in rule.capID == nil || program.caps.contains { $0.id == rule.capID } })
        #expect(program.rules.flatMap(\.categories).allSatisfy { CategoryCatalog.builtInGroup(of: $0) != nil })
    }
    #expect(!CardTemplate.isStale(rewardDay(2026, 12, 21), asOf: rewardDay(3, 1), calendar: rewardCalendar))
    #expect(CardTemplate.isStale(rewardDay(2026, 12, 21), asOf: rewardDay(3, 22), calendar: rewardCalendar))
}

@Test func theCardPlanPicksTheBestCardAndMovesOnWhenALimitIsUsed() {
    let cap = EarningCap(amount: 1000, period: .quarter)
    let grocery = RewardCard(id: "grocery", name: "Grocery", baseRate: 0.01, rules: [EarningRule(categories: ["Groceries"], rate: 0.05, capID: cap.id)],
                             caps: [cap], annualFee: 50)
    let flat = RewardCard(id: "flat", name: "Flat", baseRate: 0.02, rules: [])
    func account(_ id: String, _ kind: AccountKind) -> FinancialAccount {
        FinancialAccount(id: id, name: id, institution: "Harbor Bank", kind: kind, currency: "USD", balance: 0, asOf: rewardDay(3, 1))
    }
    func plan(_ rows: [LedgerTransaction]) -> CardPlan {
        CardPlan(analytics: LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account("a", .credit), account("b", .credit), account("checking", .checking)],
                                                                     transactions: rows), currency: "USD", calendar: rewardCalendar),
                 cards: [grocery, flat], linked: ["a": grocery, "b": flat], fees: ["grocery": rewardDay(2020, 3, 20)], through: rewardDay(3, 1), digits: 2)
    }
    let early = charge("0", rewardDay(2026, 1, 5), 10, "Dining"), rent = charge("rent", rewardDay(1, 2), 1500, "Rent", on: "checking")
    let first = plan([early, rent, charge("1", rewardDay(1, 5), 850, "Groceries"), charge("2", rewardDay(1, 6), 100, "Dining")])
    #expect(first.picks.map(\.category) == ["Groceries"] && first.picks.first?.card == "grocery" && first.picks.first?.rate == Decimal(5) / 100)
    #expect(first.everythingElse?.card == "flat" && first.everythingElse?.rate == Decimal(2) / 100)
    // 42.50 + 1 earned. Dining would have earned 2 on the other card.
    #expect(first.earned == Decimal(4350) / 100 && first.missed == 1 && first.cardSpending == 950)
    #expect(first.limits.map(\.left) == [150] && first.limits.first?.lastDay == rewardDay(3, 31))
    // 85% of the limit is used, and the fee falls due on March 20 each year.
    #expect(first.reminders.map(\.id).sorted().map { $0.prefix(3) } == ["fee", "lim"])
    // 43.50 against the 19 the flat card would have paid leaves 24.50, less than the fee.
    let review = first.reviews.first { $0.id == "grocery" }
    #expect(review?.value?.beyond == Decimal(2450) / 100 && review?.advice == .downgrade)
    #expect(first.reviews.first { $0.id == "flat" }?.advice == .keepNoFee)

    let second = plan([early, charge("1", rewardDay(1, 5), 1000, "Groceries")])
    #expect(second.picks.isEmpty && second.limits.map(\.left) == [0])
    // Without a year of records the fee isn't judged.
    let short = plan([charge("1", rewardDay(1, 5), 100, "Groceries")])
    #expect(short.reviews.first { $0.id == "grocery" }?.advice == .tooEarly(since: rewardDay(1, 5)))
}

@Test func activationRemindersRunFromTwoWeeksBeforeAQuarterUntilItEnds() {
    func reminders(on day: Date, activated: Bool = false) -> Int {
        let card = RewardCard(id: "r", name: "R", baseRate: 0.01, rules: [EarningRule(categories: ["Groceries"], rate: 0.05, from: rewardDay(1, 1),
                                                                                     through: rewardDay(3, 31), needsActivation: true, isActivated: activated)])
        return CardPlan(analytics: LedgerAnalytics(snapshot: LedgerSnapshot(accounts: []), currency: "USD", calendar: rewardCalendar), cards: [card],
                        linked: [:], through: day, digits: 2).reminders.count
    }
    #expect(reminders(on: rewardDay(2026, 12, 17)) == 0 && reminders(on: rewardDay(2026, 12, 18)) == 1)
    #expect(reminders(on: rewardDay(3, 31)) == 1 && reminders(on: rewardDay(4, 1)) == 0)
    #expect(reminders(on: rewardDay(2, 1), activated: true) == 0)
}

/// A catalog card as the app builds it from saved terms.
private func held(_ id: String, value: Decimal? = nil, credits: Decimal = 0) throws -> RewardCard {
    let template = try #require(CardCatalog.template(id))
    let program = template.program(calendar: rewardCalendar)
    let points = template.points == nil ? nil : try #require(value ?? program.pointValue)
    let scale = (points ?? 1) / 100
    return RewardCard(id: id, name: template.name, baseRate: template.baseRate * scale, rules: program.rules.map { rule in
        var rule = rule
        rule.rate *= scale
        return rule
    }, caps: program.caps, annualFee: template.annualFee ?? 0, pointValue: points, creditsUsed: credits)
}
private func earned(_ card: RewardCard, _ amount: Decimal, _ category: String, _ merchant: String = "Test shop", on date: Date = rewardDay(2, 10), usage: CapUsage = .init()) -> Decimal {
    card.earn(on: amount, category: category, merchant: merchant, date: date, usage: usage, fractionDigits: 2, calendar: rewardCalendar).reward
}

@Test func theCatalogHoldsTheCardsPeopleCarryAndFindsThemByName() throws {
    for id in ["chase.sapphire-preferred", "chase.sapphire-reserve", "chase.prime-visa", "amex.gold", "amex.platinum", "amex.blue-cash-preferred",
               "capitalone.venture-x", "citi.costco", "discover.it-cash-back", "apple.card"] { #expect(CardCatalog.template(id) != nil, "\(id)") }
    func found(_ text: String) -> [String] { CardCatalog.all.filter { $0.matches(text) }.map(\.id) }
    #expect(found("sapphire res") == ["chase.sapphire-reserve"])
    #expect(found("amex gold") == ["amex.gold", "amex.delta-gold"] && found("nothing like it").isEmpty)
    for template in CardCatalog.all {
        // A value the issuer doesn't state is left for the person, and every points card says where its value comes from.
        if let points = template.points { #expect(!points.basis.isEmpty && points.value.map { $0 > 0 && $0 <= 1 } ?? true) }
        #expect(!template.highlights(on: rewardDay(2, 10), calendar: rewardCalendar).isEmpty)
    }
}

@Test func pointsCountAtWhatTheyAreWorth() throws {
    // 3 points at 1¢ on dining, 2 on travel, 1 on the rest.
    let sapphire = try held("chase.sapphire-preferred")
    #expect(earned(sapphire, 100, "Dining") == 3 && earned(sapphire, 100, "Flights") == 2 && earned(sapphire, 100, "Clothing") == 1)
    #expect(earned(sapphire, 100, "Rideshare", "Lyft") == 5 && earned(sapphire, 100, "Rideshare", "Lyft", on: rewardDay(10, 1)) == 1)
    // 4 points at 0.6¢ is 2.4%, so a flat 2.5% card would win and a flat 2% card would not.
    let gold = try held("amex.gold")
    #expect(earned(gold, 100, "Dining") == Decimal(240) / 100 && gold.points(for: Decimal(24) / 1000) == 4)
    #expect(try earned(held("citi.strata-premier", value: Decimal(string: "0.5")), 100, "Groceries") == Decimal(150) / 100)
}

@Test func cashWinsATieWithPoints() throws {
    let ranked = try PurchaseOptimizer.rankedCards(amount: 100, category: "Clothing", cards: [held("chase.sapphire-reserve"), held("chase.prime-visa")],
                                                   date: rewardDay(2, 10), calendar: rewardCalendar)
    #expect(ranked.map(\.id) == ["chase.prime-visa", "chase.sapphire-reserve"] && ranked[0].reward == ranked[1].reward)
}

@Test func eachBonusKeepsItsOwnLimit() throws {
    let blue = try held("amex.blue-cash-everyday")
    let groceries = blue.capUsage([charge("1", rewardDay(1, 5), 6000, "Groceries", "Safeway")], accountID: "a", calendar: rewardCalendar)
    #expect(earned(blue, 100, "Groceries", "Safeway", usage: groceries) == 1 && earned(blue, 100, "Gas", "Shell", usage: groceries) == 3)
    #expect(earned(blue, 100, "Groceries", "Walmart") == 1)
}

@Test func storeCardsKnowTheirStores() throws {
    let prime = try held("chase.prime-visa")
    for name in ["AMAZON.COM*2K4L7", "AMZN Mktp US*2K4L7", "Amazon", "WHOLEFDS MKT 10234", "Whole Foods Market"] { #expect(earned(prime, 100, "Shopping", name) == 5, "\(name)") }
    #expect(earned(prime, 100, "Software", "Amazon Web Services") == 1 && earned(prime, 100, "Dining") == 2)
    let costco = try held("citi.costco")
    #expect(earned(costco, 100, "Gas", "COSTCO GAS #0123") == 5 && earned(costco, 100, "Gas", "Shell") == 4 && earned(costco, 100, "Superstores", "COSTCO WHSE #0123") == 2)
    // Both gas rates share $7,000 a year, and gas at Costco then earns 1%, not the store's 2%.
    let full = costco.capUsage([charge("1", rewardDay(1, 5), 7000, "Gas", "Shell")], accountID: "a", calendar: rewardCalendar)
    #expect(earned(costco, 100, "Gas", "COSTCO GAS #0123", usage: full) == 1)
    #expect(try earned(held("target.circle"), 100, "Superstores", "TARGET T-1234") == 5 && earned(held("target.circle"), 100, "Dining") == 0)
}

@Test func creditsYouUseCountAgainstTheFee() throws {
    let account = FinancialAccount(id: "a", name: "Card", institution: "Harbor Bank", kind: .credit, currency: "USD", balance: 0, asOf: rewardDay(3, 1))
    let rows = [charge("0", rewardDay(2026, 1, 5), 10, "Dining"), charge("1", rewardDay(1, 5), 1000, "Dining")]
    func advice(_ credits: Decimal) throws -> CardPlan.Advice? {
        let gold = try held("amex.gold", credits: credits)
        return CardPlan(analytics: LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account], transactions: rows), currency: "USD", calendar: rewardCalendar),
                        cards: [gold], linked: ["a": gold], through: rewardDay(3, 1), digits: 2).reviews.first?.advice
    }
    // $24 in points against a $325 fee, then with $301 of credits, which just covers it.
    #expect(try advice(0) == .downgrade && advice(300) == .downgrade && advice(301) == .keep)
}
