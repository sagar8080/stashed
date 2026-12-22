import Foundation
import Testing
import FinanceCore
@testable import FinanceIntelligence

@Suite struct ProposalTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    static let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22))!

    func book(currency: String = "USD") -> ProposalBook {
        ProposalBook(categories: ["Dining", "Groceries", "Gas", "Gas & Electricity", "Travel", "Coffee Shops", "Salary", "Transfer"], groups: ["Food"], merchants: [
            .init(key: "blue bottle coffee", name: "Blue Bottle Coffee", count: 12, spends: true),
            .init(key: "shell", name: "Shell", count: 9, spends: true),
            .init(key: "fixture market east", name: "Fixture Market East", count: 4, spends: true),
            .init(key: "fixture market west", name: "Fixture Market West", count: 7, spends: true),
            .init(key: "trip to rome", name: "Trip to Rome", count: 1, spends: true)
        ], limits: ["dining": 300], goals: [.init(name: "Emergency fund", saved: 1000)], currency: currency, today: Self.today, calendar: Self.calendar)
    }
    var reader: ProposalReader { ProposalReader(book()) }

    func moves(_ key: String, _ name: String, _ category: String, always: Bool = false) -> ProposalReading {
        .change(.category(merchantKey: key, merchant: name, category: category, always: always))
    }
    func question(_ line: String) -> (String, [ProposalChoice])? {
        if case .ask(let text, let choices) = reader.read(line) { return (text, choices) }
        return nil
    }

    @Test(arguments: [
        "Put Blue Bottle in Dining", "please move all my blue bottle transactions to dining.", "Can you categorize Blue Bottle Coffee as Dining?",
        "file Blue Bottle under the Dining category", "Change the category of Blue Bottle to Dining", "Put “Blue Bottle” in dining, please"
    ]) func aMerchantMoves(_ line: String) { #expect(reader.read(line) == moves("blue bottle coffee", "Blue Bottle Coffee", "Dining")) }

    @Test(arguments: ["Always file Shell under Gas", "From now on, put Shell in Gas", "File Shell under Gas from now on"])
    func aRuleIsAskedForInWords(_ line: String) { #expect(reader.read(line) == moves("shell", "Shell", "Gas", always: true)) }

    @Test func namesWithWordsLikeInAndAndStayWhole() {
        #expect(reader.read("put Trip to Rome in Travel") == moves("trip to rome", "Trip to Rome", "Travel"))
        #expect(reader.read("put shell in gas and electricity") == moves("shell", "Shell", "Gas & Electricity"))
        #expect(reader.read("set my gas and electricity budget to $90") == .change(.budget(category: "Gas & Electricity", limit: 90)))
    }

    @Test func unclearMerchantsAndCategoriesAsk() throws {
        let several = try #require(question("put Fixture Market in Groceries"))
        #expect(several.1.map(\.title) == ["Fixture Market West, 7", "Fixture Market East, 4"])
        let typo = try #require(question("put Blue Botle in Dining"))
        #expect(typo.1.map(\.title) == ["Blue Bottle Coffee, 12"])
        #expect(try #require(question("put Shell Station in Gas")).1.map(\.title) == ["Shell, 9"])
        let unknown = try #require(question("put Shell in Petrol"))
        #expect(unknown.0.contains("Petrol") && unknown.1.isEmpty)
        #expect(try #require(question("put Nobody Knows in Dining")).1.isEmpty)
        #expect(question("put Shell in Salary") != nil)
        #expect(question("put it in Dining") != nil)
        #expect(question("put Shell and Blue Bottle in Dining")?.1.count == 2)
        #expect(question("put Blue Bottle from Dining in Travel")?.1.count == 1)
    }

    @Test(arguments: ["put Shell over $50 in Gas", "put everything except Shell in Gas", "put Shell in Gas only in June", "save $500 for travel if I can by June"])
    func aConditionIsNeverDropped(_ line: String) {
        if case .change(let change) = reader.read(line) { Issue.record("\(line) became \(change)") }
    }

    @Test func limits() throws {
        func limit(_ line: String) -> ProposalReading { reader.read(line) }
        func dining(_ value: Decimal) -> ProposalReading { .change(.budget(category: "Dining", limit: value)) }
        #expect(limit("Set my dining budget to $400") == dining(400))
        #expect(limit("budget $1,250.50 a month for dining") == dining(Decimal(string: "1250.5")!))
        #expect(limit("raise my dining budget from $300 to $400") == dining(400))
        #expect(limit("raise dining budget by $50") == dining(350))
        #expect(limit("lower the dining limit by 50 dollars") == dining(250))
        #expect(limit("keep dining under $200") == dining(200))
        #expect(limit("set food budget to 1.5k") == .change(.budget(category: "Food", limit: 1500)))
        #expect(question("raise dining budget $50")?.1.count == 2)
        for line in ["set my dining budget", "set my dining budget to $90 a week", "set dining budget to 20%", "set my dining budget to €400",
                     "lower my dining budget by $300", "raise my groceries budget by $20", "set dining and gas budget to $90",
                     "set my dining budget to $400 but not in June", "set my dining budget to $4.005"] {
            #expect(question(line) != nil, "\(line)")
        }
    }

    @Test func goals() throws {
        #expect(reader.read("Save $5,000 for travel by June") == .change(.goal(name: "Travel", target: 5000, month: "2027-06")))
        #expect(reader.read("save 5k for a new bike by end of March 2028") == .change(.goal(name: "Bike", target: 5000, month: "2028-03")))
        #expect(reader.read("set aside $900 for gifts in 6 months") == .change(.goal(name: "Gifts", target: 900, month: "2027-06")))
        #expect(reader.read("save $3000 towards my emergency fund before July 2027") == .change(.goal(name: "Emergency fund", target: 3000, month: "2027-06")))
        #expect(reader.read("create a goal of $800 for skis by May") == .change(.goal(name: "Skis", target: 800, month: "2027-05")))
        let undated = try #require(question("save $1,200 for skis"))
        #expect(undated.1.map(\.title) == ["June 2027, $200 a month", "December 2027, $100 a month", "December 2028, $50 a month"])
        for line in ["save $200 a month for travel", "save for travel by June", "save $500 for emergency fund by June", "save $5,000 by June",
                     "save $5,000 for travel by June 2020", "save €500 for travel by June"] {
            #expect(question(line) != nil, "\(line)")
        }
    }

    @Test(arguments: [
        "How much did I spend on dining?", "What is my dining budget?", "Did I save $500 for travel by June?", "Show Blue Bottle in Dining", "Why did my budget change?",
        "How can I save more?", "Compare dining in June to July", "count purchases in Dining", "change in Dining", "", "Blue Bottle", "Could you show my largest purchases?"
    ]) func questionsStayQuestions(_ line: String) { #expect(reader.read(line) == .none) }

    // MARK: The model's reading

    struct Model: ProposalWordingReader {
        let wording: ProposalWording?
        func read(_ text: String, categories: [String]) async throws -> ProposalWording {
            guard let wording else { throw CocoaError(.featureUnsupported) }
            return wording
        }
    }

    @Test func aModelOnlyPicksOutThePersonsWords() async throws {
        let line = "Shell really belongs with my gas money"
        let good = ProposalWording(kind: .category, merchant: "Shell", category: "Gas")
        #expect(try await reader.read(line, with: Model(wording: good)) == moves("shell", "Shell", "Gas"))
        var other = good
        other.merchant = "Blue Bottle"
        #expect(try await reader.read(line, with: Model(wording: other)) == .none)
        #expect(try await reader.read(line, with: Model(wording: nil)) == .none)
        let limit = "I should spend about 250 on dining, make that the cap"
        #expect(try await reader.read(limit, with: Model(wording: .init(kind: .budget, category: "Dining", amount: "250"))) == .change(.budget(category: "Dining", limit: 250)))
        #expect(try await reader.read(limit, with: Model(wording: .init(kind: .budget, category: "Dining", amount: "900"))) == .none)
        // A weekly figure is never saved as a monthly limit.
        if case .change = try await reader.read("dining needs a cap of 90 a week", with: Model(wording: .init(kind: .budget, category: "Dining", amount: "90"))) { Issue.record("Wrong period") }
        // The model leaves the exception out; the code still sees it.
        let except = "Shell belongs with gas except in June"
        if case .change = try await reader.read(except, with: Model(wording: good)) { Issue.record("An exception was dropped") }
        // A question never reaches the model.
        #expect(try await reader.read("How much did Shell cost, and which category?", with: Model(wording: good)) == .none)
    }

    @Test func changesSurviveStorage() throws {
        let changes: [ProposalChange] = [.category(merchantKey: "shell", merchant: "Shell", category: "Gas", always: true), .budget(category: "Dining", limit: 400),
                                         .goal(name: "Travel", target: 5000, month: "2027-06")]
        #expect(try JSONDecoder().decode([ProposalChange].self, from: JSONEncoder().encode(changes)) == changes)
        #expect(ProposalReader.contributions(until: "2027-06", today: Self.today, calendar: Self.calendar) == 6)
        #expect(ProposalReader.contributions(until: "2026-12", today: Self.today, calendar: Self.calendar) == nil)
    }
}

/// What a change would do, worked out against a fictional ledger.
@Suite struct ProposalPlanTests {
    let calendar = ProposalTests.calendar
    func row(_ id: String, _ merchant: String, _ amount: Decimal, _ category: String, day: Int = 5) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: "card", date: calendar.date(from: DateComponents(year: 2026, month: 11, day: day))!, merchant: merchant, amount: amount, category: category)
    }
    var raw: LedgerSnapshot {
        LedgerSnapshot(accounts: [.init(id: "card", name: "Everyday", institution: "Fixture Bank", kind: .checking, currency: "USD", balance: 0, asOf: ProposalTests.today)], transactions: [
            row("1", "FIXTURE COFFEE 101", -5, "Shopping"), row("2", "FIXTURE COFFEE 102", -6, "Shopping", day: 6), row("3", "FIXTURE COFFEE 101", 2, "Shopping", day: 7),
            row("4", "FIXTURE COFFEE 101", -7, "Dining", day: 8), row("5", "FIXTURE COFFEE 101", -9, "Shopping", day: 9),
            row("6", "NORTH", -20, "Shopping"), row("7", "NORTH STAR BOOKS", -30, "Shopping"), row("8", "SECRET CLINIC", -40, "Health")
        ])
    }
    func plan(_ key: String, _ category: String, always: Bool, overlay: LedgerOverlay = LedgerOverlay()) -> CategoryPlan? {
        CategoryPlan.make(merchantKey: key, category: category, always: always, presented: raw.presented(with: overlay, calendar: calendar).snapshot, raw: raw,
                          overlay: overlay, calendar: calendar)
    }
    func key(_ id: String) -> TransactionKey { TransactionKey(raw.transactions.first { $0.id == id }!) }
    var coffee: String { MerchantName.key("FIXTURE COFFEE 101") }

    @Test func aMoveCountsOnlyWhatChanges() throws {
        let plan = try #require(plan(coffee, "Dining", always: false))
        #expect(plan.moved == Set(["1", "2", "3", "5"].map(key)))
        #expect(plan.from == [.init(category: "Shopping", count: 4)])
        #expect(plan.rules == nil && plan.canLast && plan.edits.count == 4)
        var next = LedgerOverlay()
        next.edits = plan.edits
        #expect(raw.presented(with: next, calendar: calendar).snapshot.transactions.filter { $0.category == "Dining" }.count == 5)
        #expect(self.plan(coffee, "Dining", always: false, overlay: next)?.moved.isEmpty == true)
        #expect(self.plan("nobody", "Dining", always: false) == nil)
        #expect(self.plan(coffee, "Transfer", always: false) == nil)
    }

    @Test func aRuleLeavesWhatThePersonSetAndNeverCatchesAnotherMerchant() throws {
        var overlay = LedgerOverlay()
        overlay.edits[key("5")] = TransactionEdit(category: "Gifts", note: "kept")
        overlay.rules = [CategoryRule(pattern: "fixture", category: "Shopping")]
        let lasting = try #require(plan(coffee, "Dining", always: true, overlay: overlay))
        #expect(lasting.moved == Set(["1", "2", "3", "4"].map(key)))
        #expect(lasting.byHand == 1 && lasting.edits.isEmpty)
        #expect(lasting.rules?.first == lasting.rule && lasting.rules?.count == 2)
        let once = try #require(plan(coffee, "Dining", always: false, overlay: overlay))
        #expect(once.byHand == 1 && once.moved.contains(key("5")) && once.edits[key("5")]?.note == "kept")
        overlay.rules = try #require(lasting.rules)
        #expect(plan(coffee, "Dining", always: true, overlay: overlay)?.rule == nil)
        // "North" is also the start of another merchant's name.
        let north = MerchantName.key("NORTH")
        #expect(plan(north, "Books", always: true)?.canLast == false)
        #expect(plan(north, "Books", always: false)?.moved == [key("6")])
    }

    @Test func aPrivateMerchantCantBeNamedOrMoved() {
        var overlay = LedgerOverlay()
        let secret = MerchantName.key("SECRET CLINIC")
        overlay.privateMerchants = [secret]
        let book = ProposalBook(presented: raw.presented(with: overlay, calendar: calendar).snapshot, raw: raw, overlay: overlay,
                                budgets: [.init(category: "Dining", limit: 90, currency: "usd"), .init(category: "Books", limit: 10, currency: "EUR")],
                                goals: [.init(name: "Bike", target: 100, saved: 5, monthly: 1, currency: "USD")], currency: "USD", today: ProposalTests.today, calendar: calendar)
        #expect(!book.merchants.contains { $0.key == secret || $0.name.contains("Personal") })
        #expect(book.limits == ["dining": 90] && book.goals == [.init(name: "Bike", saved: 5)])
        #expect(plan(secret, "Dining", always: false, overlay: overlay) == nil)
        guard case .ask(_, let choices) = ProposalReader(book).read("put Secret Clinic in Dining") else { Issue.record("Expected a question"); return }
        #expect(choices.isEmpty)
        #expect(ProposalReader(book).check(.category(merchantKey: secret, merchant: "Secret Clinic", category: "Dining", always: false)) == .none)
    }

    // MARK: Assistants

    func assistant(_ question: String) async -> AssistantBook {
        let proposals = ProposalBook(presented: raw, raw: raw, overlay: LedgerOverlay(), budgets: [], goals: [], currency: "USD", today: ProposalTests.today, calendar: calendar)
        let book = AssistantBook(snapshot: raw, currency: "USD", accounts: [.init(id: "card", name: "Everyday", kind: "checking")], categories: ["Dining", "Shopping", "Trip with Robin"],
                                 recurring: [], today: ProposalTests.today, calendar: calendar, proposals: proposals)
        await book.setQuestion(question)
        return book
    }

    @Test func anAssistantCanOnlyProposeWhatThePersonAskedFor() async throws {
        var book = await assistant("Set my dining budget to what I spent in November")
        _ = await book.totals(.init(from: "2026-11", to: "2026-11", categories: ["Dining"]), by: .none)
        #expect(await book.propose(category: "Dining", amount: "500").proposal == nil)
        #expect(await book.propose(category: "Dining", amount: "F2").proposal == nil)
        let reply = await book.propose(category: "Dining", amount: "[F1]")
        #expect(reply.proposal == .change(.budget(category: "Dining", limit: 7)))
        #expect(!reply.step.sent.contains("7") && !reply.step.sent.contains("Dining") && reply.table == nil)
        #expect(await book.propose(category: "Shopping", amount: "F1").proposal == nil)

        book = await assistant("From now on Fixture Coffee belongs in dining")
        #expect(await book.propose(merchant: "M1", category: "Dining").proposal == nil)
        _ = await book.findMerchants(["fixture coffee"])
        #expect(await book.propose(merchant: "M1", category: "Nowhere").proposal == nil)
        let move = await book.propose(merchant: "M1", category: "Dining")
        #expect(move.proposal == .change(.category(merchantKey: coffee, merchant: "Fixture Coffee", category: "Dining", always: true)))
        #expect(!move.step.sent.lowercased().contains("fixture"))

        book = await assistant("I'd like to save $900 for skis by June")
        #expect(await book.propose(amount: "$900", name: "yacht").proposal == nil)
        #expect(await book.propose(amount: "900", name: "skis").proposal == .change(.goal(name: "Skis", target: 900, month: "2027-06")))
        // Questions, and exceptions, never become a change.
        book = await assistant("What did I spend on dining? The limit is $400")
        #expect(await book.propose(category: "Dining", amount: "$400").proposal == nil)
        book = await assistant("Set my dining budget to $400 except in June")
        guard case .ask? = await book.propose(category: "Dining", amount: "$400").proposal else { Issue.record("Expected a question"); return }
    }
}
