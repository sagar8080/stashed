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
    let used = card.bonusSpend(rows,accountID:"a",asOf:day(1,7),calendar:calendar)
    #expect(used == 75)
    let flat = RewardCard(id:"b",name:"B",baseRate:0.03)
    let ranked = PurchaseOptimizer.rankedCards(amount:75,category:"Dining",cards:[card,flat],date:day(1,8),used:["a":used],calendar:calendar)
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
