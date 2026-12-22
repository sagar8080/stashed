import Foundation
import Testing
import FinanceCore
@testable import FinanceIntelligence

/// What becomes an alert and what stays quiet, on small ledgers built by hand.
@Suite struct LedgerAlertTests {
    let calendar = Calendar(identifier: .gregorian)
    var today: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))! }
    func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }

    func row(_ id: String, _ offset: Int, _ merchant: String, _ amount: Decimal, _ category: String = "Shopping",
             account: String = "chk", pending: Bool = false, split: String? = nil) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account, date: day(offset), merchant: merchant, amount: amount, category: category,
                          isPending: pending, splitParentID: split)
    }

    func alerts(_ rows: [LedgerTransaction], balance: Decimal = 1000, asOf: Int = 0, budgets: [BudgetPlan] = [], through: Int = 0,
                currency: String = "USD", accounts: [String] = ["chk"], quiet: Set<TransactionKey> = [], quietCategories: Set<String> = [],
                notBills: Set<String> = []) -> LedgerAlerts {
        let snapshot = LedgerSnapshot(accounts: accounts.map {
            .init(id: $0, name: "Everyday Checking", institution: "Bank", kind: .checking, currency: currency, balance: balance, asOf: day(asOf))
        }, transactions: rows)
        let analytics = LedgerAnalytics(snapshot: snapshot, currency: "USD", calendar: calendar)
        return LedgerAlerts(analytics: analytics, recurring: analytics.recurring(asOf: day(through)).filter { !notBills.contains($0.id) },
                            budgets: budgets, through: day(through), quietCharges: quiet, quietCategories: quietCategories)
    }

    let all: [LedgerAlertKind: AlertRule] = [
        .largeCharge: .init(isOn: true, limit: 200), .lowBalance: .init(isOn: true, limit: 100), .budget: .init(isOn: true, limit: 80),
        .newRecurring: .init(isOn: true, limit: 5), .priceRise: .init(isOn: true, limit: 5)
    ]

    @Test func theFirstLookMarksEverythingAsSeen() {
        let rows = [row("a", -1, "FURNITURE", -900)]
        let first = alerts(rows, balance: 20, budgets: [.init(category: "Shopping", limit: 100)]).look(rules: all, memory: .init())
        #expect(first.alerts.isEmpty && first.memory.looked != nil)
        #expect(alerts(rows, balance: 20, budgets: [.init(category: "Shopping", limit: 100)]).look(rules: all, memory: first.memory).alerts.isEmpty)
    }

    @Test func aLargeChargeFiresOnceAtExactlyTheLimit() throws {
        let seen = alerts([]).look(rules: all, memory: .init()).memory
        let rows = [row("at", 0, "FURNITURE", -200), row("under", 0, "SHOES", -199.99), row("in", 0, "REFUND", 400),
                    row("pending", 0, "HOTEL", -800, pending: true), row("move", 0, "TO SAVINGS", -900, "Transfer")]
        let second = alerts(rows).look(rules: all, memory: seen)
        let alert = try #require(second.alerts.first)
        #expect(second.alerts.count == 1 && alert.kind == .largeCharge && alert.amount == 200)
        #expect(alert.charge == TransactionKey(accountID: "chk", transactionID: "at"))
        #expect(alerts(rows).look(rules: all, memory: second.memory).alerts.isEmpty)
        // The pending one is news when it posts.
        let posted = alerts(rows + [row("posted", 0, "HOTEL", -800)]).look(rules: all, memory: second.memory)
        #expect(posted.alerts.map(\.amount) == [800])
    }

    @Test func aSplitPurchaseCountsOnceInFull() {
        let seen = alerts([]).look(rules: all, memory: .init()).memory
        let found = alerts([row("p1", 0, "WAREHOUSE", -150, split: "p"), row("p2", 0, "WAREHOUSE", -120, "Groceries", split: "p")]).look(rules: all, memory: seen)
        #expect(found.alerts.map(\.amount) == [270])
        // Splitting something already seen isn't news.
        let whole = alerts([row("p", 0, "WAREHOUSE", -270)]).look(rules: all, memory: seen).memory
        #expect(alerts([row("p1", 0, "WAREHOUSE", -150, split: "p"), row("p2", 0, "WAREHOUSE", -120, split: "p")]).look(rules: all, memory: whole).alerts.isEmpty)
    }

    @Test func anOldImportStaysQuiet() {
        let now = [row("a", -1, "CORNER SHOP", -20)]
        let seen = alerts(now, budgets: []).look(rules: all, memory: .init()).memory
        // Six months of a statement: big charges, and a subscription that has been running all along.
        let old = (1...6).flatMap { month in
            [row("big\(month)", -30 * month - 3, "FURNITURE \(month)", -900),
             LedgerTransaction(id: "tv\(month)", accountID: "chk", date: calendar.date(byAdding: .month, value: -month, to: day(-10))!,
                               merchant: "STREAMING", amount: -15, category: "Subscriptions")]
        }
        #expect(alerts(now + old).look(rules: all, memory: seen).alerts.isEmpty)
    }

    @Test func aNewAccountStaysQuietUntilTheNextLook() {
        let seen = alerts([]).look(rules: all, memory: .init()).memory
        let joined = alerts([row("n", -1, "FURNITURE", -900, account: "new")], balance: 10, accounts: ["chk", "new"])
        let first = joined.look(rules: [.largeCharge: all[.largeCharge]!], memory: seen)
        #expect(first.alerts.isEmpty)
        let later = alerts([row("n", -1, "FURNITURE", -900, account: "new"), row("m", 0, "BIKES", -700, account: "new")], accounts: ["chk", "new"])
        #expect(later.look(rules: all, memory: first.memory).alerts.map(\.amount) == [700])
    }

    @Test func aLowBalanceFiresAgainOnlyAfterItRecovers() {
        var memory = alerts([], balance: 500).look(rules: all, memory: .init()).memory
        func look(_ balance: Decimal, asOf: Int = 0) -> Int {
            let result = alerts([], balance: balance, asOf: asOf).look(rules: all, memory: memory)
            memory = result.memory
            return result.alerts.count
        }
        #expect(look(100) == 0)
        #expect(look(99.99) == 1)
        #expect(look(40) == 0)
        #expect(look(300) == 0)
        #expect(look(60) == 1)
        #expect(look(400) == 0)
        // An old statement's closing balance says nothing about today.
        #expect(look(5, asOf: -40) == 0)
    }

    @Test func aBudgetFiresOnceAMonth() {
        let plan = [BudgetPlan(category: "Dining", limit: 100)]
        let seen = alerts([], budgets: plan).look(rules: all, memory: .init()).memory
        let near = alerts([row("a", 0, "CAFE", -79.99, "Dining")], budgets: plan).look(rules: all, memory: seen)
        #expect(near.alerts.isEmpty)
        let rows = [row("a", 0, "CAFE", -79.99, "Dining"), row("b", 0, "BAR", -0.01, "Dining")]
        let past = alerts(rows, budgets: plan).look(rules: all, memory: near.memory)
        #expect(past.alerts.map(\.kind) == [.budget] && past.alerts.first?.amount == 80 && past.alerts.first?.reference == 100)
        #expect(alerts(rows + [row("c", 0, "BAR", -60, "Dining")], budgets: plan).look(rules: all, memory: past.memory).alerts.isEmpty)
        // A new month starts again.
        let january = alerts(rows + [row("j", 12, "CAFE", -90, "Dining")], asOf: 12, budgets: plan, through: 12).look(rules: all, memory: past.memory)
        #expect(january.alerts.map(\.kind) == [.budget])
    }

    private func monthly(_ amounts: [Decimal], last: Int = 0) -> [LedgerTransaction] {
        amounts.enumerated().map { index, amount in
            LedgerTransaction(id: "s\(index)", accountID: "chk", date: calendar.date(byAdding: .month, value: index - amounts.count + 1, to: day(last))!,
                              merchant: "STREAMING", amount: -amount, category: "Subscriptions")
        }
    }

    @Test func aChargeThatStartsToRepeatAndThenGoesUp() {
        let two = monthly([15, 15, 15]).dropLast()
        let seen = alerts(Array(two)).look(rules: all, memory: .init()).memory
        let third = alerts(monthly([15, 15, 15])).look(rules: all, memory: seen)
        #expect(third.alerts.map(\.kind) == [.newRecurring] && third.alerts.first?.amount == 15)

        let steady = alerts(monthly([15, 15, 15], last: -30), asOf: -30, through: -30).look(rules: all, memory: .init()).memory
        let rise = alerts(monthly([15, 15, 15, 18])).look(rules: all, memory: steady)
        #expect(rise.alerts.map(\.kind) == [.priceRise])
        #expect(rise.alerts.first?.amount == 18 && rise.alerts.first?.reference == 15)
        #expect(alerts(monthly([15, 15, 15, 18])).look(rules: all, memory: rise.memory).alerts.isEmpty)
        var strict = all
        strict[.priceRise]?.limit = 20.01
        #expect(alerts(monthly([15, 15, 15, 18])).look(rules: strict, memory: steady).alerts.isEmpty)
    }

    @Test func whatThePersonSetAsideStaysQuiet() {
        let seen = alerts([]).look(rules: all, memory: .init()).memory
        let rows = [row("a", 0, "FURNITURE", -900)]
        let key = TransactionKey(accountID: "chk", transactionID: "a")
        let quiet = alerts(rows, quiet: [key]).look(rules: all, memory: seen)
        // It stays quiet after the snooze ends, too.
        #expect(quiet.alerts.isEmpty && alerts(rows).look(rules: all, memory: quiet.memory).alerts.isEmpty)
        #expect(alerts(rows, quietCategories: [SpendingCategory.key("Shopping")]).look(rules: all, memory: seen).alerts.isEmpty)
        let bill = alerts(monthly([15, 15, 15])).analytics.recurring(asOf: today).map(\.id)
        let two = alerts(Array(monthly([15, 15, 15]).dropLast())).look(rules: all, memory: .init()).memory
        #expect(alerts(monthly([15, 15, 15]), notBills: Set(bill)).look(rules: all, memory: two).alerts.isEmpty)
    }

    @Test func aLowerLimitDoesNotBringBackThePast() {
        let engine = alerts([], balance: 150)
        let seen = engine.look(rules: all, memory: .init()).memory
        var raised = all
        raised[.lowBalance]?.limit = 200
        #expect(engine.look(rules: raised, memory: engine.settled(rules: raised, memory: seen)).alerts.isEmpty)
        #expect(engine.look(rules: raised, memory: seen).alerts.count == 1)
    }

    @Test func memoryKeepsNoFigures() throws {
        let memory = alerts([row("a", 0, "FURNITURE", -900.25)], balance: 20.5).look(rules: all, memory: .init()).memory
        let text = try #require(String(data: JSONEncoder().encode(memory), encoding: .utf8))
        #expect(!text.contains("FURNITURE") && !text.contains("900") && !text.contains("20.5"))
        #expect(try JSONDecoder().decode(AlertMemory.self, from: JSONEncoder().encode(memory)) == memory)
    }

    @Test func historyCountsWhatEachLimitWouldHaveSent() {
        let rows = [row("a", -1, "FURNITURE", -900), row("b", -40, "BIKES", -250), row("c", -89, "TYRES", -200), row("d", -90, "OLD", -5000),
                    row("e", -2, "HIDDEN", -3000)]
        let points = [500, 90, 80, 300, 99, 100].enumerated().map { BalancePoint(date: day($0.offset - 5), amount: Decimal($0.element)) }
        let history = alerts(rows, quiet: [TransactionKey(accountID: "chk", transactionID: "e")]).history(balances: [points])
        #expect(history.count(.largeCharge, limit: 200) == 3)
        #expect(history.count(.largeCharge, limit: 200.01) == 2)
        #expect(history.count(.largeCharge, limit: 1000) == 0)
        #expect(history.count(.lowBalance, limit: 100) == 2)
        #expect(history.count(.lowBalance, limit: 85) == 1)
        #expect(history.suggested(.largeCharge, steps: [50, 100, 250, 500], target: 2) == 250)
    }

    /// Earlier months can carry in less than nothing. The first spending is then past the budget, and the words say why.
    @Test func aBudgetWithNothingLeftFromEarlierMonthsAlertsOnTheFirstPurchase() throws {
        let plan = [BudgetPlan(category: "Dining", limit: -12)]
        let seen = alerts([], budgets: plan).look(rules: all, memory: .init()).memory
        #expect(seen.budgets.isEmpty)
        let found = alerts([row("a", 0, "CAFE", -5, "Dining")], budgets: plan).look(rules: all, memory: seen).alerts
        #expect(found.map(\.kind) == [.budget])
        let line = try #require(AlertWording.lines(for: found, details: true).first)
        #expect(line.body == "Dining: $5.00 spent with nothing left from earlier months.")
    }

    @Test func budgetHistoryCountsOneCrossingAMonth() {
        // October passes on the 5th, November never does, December passes on the 20th.
        func on(_ month: Int, _ number: Int, _ id: String, _ amount: Decimal) -> LedgerTransaction {
            LedgerTransaction(id: id, accountID: "chk", date: calendar.date(from: DateComponents(year: 2026, month: month, day: number, hour: 12))!,
                              merchant: "CAFE", amount: amount, category: "Dining")
        }
        let rows = [on(9, 2, "s", -500), on(10, 5, "o", -85), on(10, 6, "r", 60), on(11, 5, "n", -50), on(12, 20, "d", -80)]
        let history = alerts(rows, budgets: [.init(category: "Dining", limit: 100)]).history(balances: [])
        // September's crossing came before the 90 days.
        #expect(history.count(.budget, limit: 80) == 2)
        #expect(history.count(.budget, limit: 50) == 3)
        #expect(history.count(.budget, limit: 90) == 0)
    }

    @Test func scheduleHistoryReplaysTheSameDetection() {
        let history = alerts(monthly([15, 15, 15, 18, 18])).history(balances: [])
        #expect(history.count(.newRecurring, limit: 1) == 1)
        #expect(history.count(.priceRise, limit: 20) == 1)
        #expect(history.count(.priceRise, limit: 21) == 0)
        let long = alerts(monthly([15, 15, 15, 15, 15, 15, 15])).history(balances: [])
        #expect(long.count(.newRecurring, limit: 1) == 0)
    }

    @Test func otherCurrenciesAreLeftAlone() {
        let seen = alerts([]).look(rules: all, memory: .init()).memory
        #expect(alerts([row("a", 0, "FURNITURE", -900)], balance: 1, currency: "EUR").look(rules: all, memory: seen).alerts.isEmpty)
    }
}

extension LedgerAlertTests {
    private var charge: LedgerAlert {
        LedgerAlert(kind: .largeCharge, subject: "Planted Merchant", amount: Decimal(string: "431.07")!, reference: nil, currency: "USD",
                    accountID: "planted-account", charge: nil)
    }

    @Test func everydayWordingNamesNothing() {
        for kind in LedgerAlertKind.allCases {
            let alert = LedgerAlert(kind: kind, subject: "Planted Merchant", amount: Decimal(string: "431.07")!, reference: 77, currency: "USD",
                                    accountID: "planted-account", charge: nil)
            let line = AlertWording.line(alert, details: false)
            let text = line.title + line.body
            #expect(!text.contains("Planted") && !text.contains("planted") && !text.contains(where: \.isNumber))
        }
        #expect(AlertWording.line(charge, details: true).body == "$431.07 at Planted Merchant.")
    }

    @Test func manyAtOnceBecomeOne() {
        #expect(AlertWording.lines(for: [charge, charge, charge], details: true).count == 3)
        let many = AlertWording.lines(for: Array(repeating: charge, count: 4), details: true)
        #expect(many == [.init(title: "4 new alerts", body: "Open Stashed to see them.", alert: nil)])
    }
}
