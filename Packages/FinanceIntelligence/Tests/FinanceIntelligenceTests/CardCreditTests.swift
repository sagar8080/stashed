import FinanceCore
import Foundation
import Testing
@testable import FinanceIntelligence

/// Card credits and welcome bonuses, on small ledgers whose answers are worked out by hand.
@Suite struct CardCreditTests {
    let calendar = Calendar(identifier: .gregorian)

    func day(_ year: Int, _ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day))! }

    func row(_ id: String, _ date: Date, _ merchant: String, _ amount: Decimal, _ category: String = "Card credit", account: String = "a",
             pending: Bool = false) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account, date: date, merchant: merchant, amount: amount, category: category, isPending: pending)
    }

    func credits(_ list: [CardCredit], _ rows: [LedgerTransaction] = [], record: CardCreditRecord = .init(), typed: Decimal = 0,
                 anniversary: Date? = nil, on today: Date) -> CardCredits {
        CardCredits(card: "card", credits: list, record: record, typed: typed, account: "a", anniversary: anniversary, rows: rows,
                    through: today, digits: 2, calendar: calendar)
    }

    let dining = CardCredit(id: "dining", name: "Dining", amount: 10, resets: .month, names: ["Dining", "Grubhub"])
    let resy = CardCredit(id: "resy", name: "Resy", amount: 50, resets: .half, names: ["Resy"])

    @Test func periodsEndWhenTheCreditStartsAgain() {
        func last(_ reset: CardCredit.Reset, _ today: Date, anniversary: Date? = nil) -> Date? {
            credits([CardCredit(id: "c", name: "C", amount: 10, resets: reset)], anniversary: anniversary, on: today).statuses.first?.lastDay
        }
        #expect(last(.month, day(2028, 2, 10)) == day(2028, 2, 29))
        #expect(last(.quarter, day(2027, 5, 10)) == day(2027, 6, 30))
        #expect(last(.half, day(2027, 6, 30)) == day(2027, 6, 30) && last(.half, day(2027, 7, 1)) == day(2027, 12, 31))
        #expect(last(.year, day(2027, 7, 1)) == day(2027, 12, 31))
        // A fee charged on March 20 starts a new card year that day.
        #expect(last(.cardYear, day(2027, 3, 19), anniversary: day(2025, 3, 20)) == day(2027, 3, 19))
        #expect(last(.cardYear, day(2027, 3, 20), anniversary: day(2028, 3, 20)) == day(2028, 3, 19))
        // Nothing says when these start again, so no date is given.
        #expect(last(.cardYear, day(2027, 3, 20)) == nil && last(.yearly, day(2027, 3, 20)) == nil)
    }

    @Test func aCreditStopsOnTheIssuersLastDayAndDecemberAddsItsExtra() {
        let uber = CardCredit(id: "uber", name: "Uber Cash", amount: 15, december: 20, resets: .month)
        #expect(credits([uber], on: day(2027, 11, 30)).statuses.first?.amount == 15)
        #expect(credits([uber], on: day(2027, 12, 1)).statuses.first?.amount == 35)
        let lyft = CardCredit(id: "lyft", name: "Lyft", amount: 150, resets: .half, through: day(2027, 9, 30))
        #expect(credits([lyft], on: day(2027, 9, 30)).statuses.first?.lastDay == day(2027, 9, 30))
        #expect(credits([lyft], on: day(2027, 10, 1)).statuses.isEmpty)
    }

    @Test func aMarkAndItsStatementCreditAreTheSameMoney() {
        var record = CardCreditRecord()
        record.mark(resy, used: 30, today: day(2027, 2, 20), anniversary: nil, calendar: calendar)
        let posted = row("1", day(2027, 2, 25), "AMEX RESY CREDIT", 30)
        let status = credits([resy], [posted], record: record, on: day(2027, 3, 1)).statuses[0]
        #expect(status.used == 30 && status.left == 20 && status.rows.map(\.id) == ["1"])
        // A second mark in the same period replaces the first; the next period starts afresh.
        record.mark(resy, used: 80, today: day(2027, 3, 1), anniversary: nil, calendar: calendar)
        #expect(record.marks.map(\.amount) == [50])
        #expect(credits([resy], [posted], record: record, on: day(2027, 7, 1)).statuses[0].left == 50)
        record.mark(resy, used: 0, today: day(2027, 3, 2), anniversary: nil, calendar: calendar)
        #expect(record.marks.isEmpty)
    }

    @Test func onlyACreditThatNamesItselfIsCounted() {
        let today = day(2027, 3, 25)
        let rows = [row("ok", day(2027, 3, 20), "AMEX DINING CREDIT", 10),
                    // A return, a payment, rewards, a pending row and another account are never credits.
                    row("return", day(2027, 3, 20), "GRUBHUB REFUND CREDIT", 9), row("pay", day(2027, 3, 20), "PAYMENT THANK YOU CREDIT", 10),
                    row("back", day(2027, 3, 20), "CASH BACK STATEMENT CREDIT", 10), row("pend", day(2027, 3, 20), "RESY CREDIT", 20, pending: true),
                    row("other", day(2027, 3, 20), "RESY CREDIT", 20, account: "b")]
        let found = credits([dining, resy], rows, on: today)
        #expect(found.statuses.first { $0.id == "dining" }?.rows.map(\.id) == ["ok"])
        #expect(found.statuses.first { $0.id == "resy" }?.used == 0 && found.offers.isEmpty)
        // No name, no wording, or a merchant the card also buys from: offered, not counted.
        let unsure = credits([dining, resy], [row("plain", day(2027, 3, 21), "STATEMENT CREDIT", 10), row("name", day(2027, 3, 22), "GRUBHUB", 8),
                                              row("big", day(2027, 3, 23), "STATEMENT CREDIT", 40), row("huge", day(2027, 3, 24), "STATEMENT CREDIT", 400)], on: today)
        #expect(unsure.statuses.allSatisfy { $0.used == 0 })
        #expect(unsure.offers.map(\.row.id) == ["big", "name", "plain"])
        #expect(unsure.offers.map { $0.candidates.map(\.id) } == [["resy"], ["dining"], ["dining", "resy"]])
    }

    @Test func aPersonsAnswerSettlesAnOffer() {
        let plain = row("plain", day(2027, 3, 21), "STATEMENT CREDIT", 10)
        var record = CardCreditRecord()
        record.placed[plain.ledgerKey.rowKey] = "resy"
        var found = credits([dining, resy], [plain], record: record, on: day(2027, 3, 25))
        #expect(found.offers.isEmpty && found.statuses.first { $0.id == "resy" }?.used == 10)
        record.placed[plain.ledgerKey.rowKey] = ""
        found = credits([dining, resy], [plain], record: record, on: day(2027, 3, 25))
        #expect(found.offers.isEmpty && found.use.amount == 0)
    }

    @Test func aCreditPostedLateBelongsToTheMonthOfItsPurchase() {
        let bought = row("buy", day(2027, 2, 27), "GRUBHUB ORDER", -25, "Dining"), paid = row("paid", day(2027, 3, 2), "AMEX DINING CREDIT GRUBHUB", 10)
        let known = credits([dining], [bought, paid], on: day(2027, 3, 5))
        #expect(known.statuses[0].left == 10 && known.use.amount == 10)
        // With no purchase to go by, early March could be either month.
        let unknown = credits([dining], [paid], on: day(2027, 3, 5))
        #expect(unknown.statuses[0].left == 10 && unknown.use.amount == 0 && unknown.offers.map(\.row.id) == ["paid"])
    }

    @Test func theFeeIsSetAgainstTheTypedOrTheRecordedAmountNeverBoth() {
        var record = CardCreditRecord()
        for month in 1...3 { record.mark(dining, used: 10, today: day(2027, month, 15), anniversary: nil, calendar: calendar) }
        func use(_ typed: Decimal, _ record: CardCreditRecord, _ today: Date) -> CardCredits.Use { credits([dining], record: record, typed: typed, on: today).use }
        #expect(use(0, record, day(2027, 3, 20)) == .init(amount: 30, basis: .recorded))
        #expect(use(100, record, day(2027, 3, 20)) == .init(amount: 100, basis: .typed))
        // After a full year of records what happened wins, even when it is less.
        #expect(use(100, record, day(2028, 1, 20)) == .init(amount: 20, basis: .recorded))
        #expect(use(100, .init(), day(2028, 1, 20)) == .init(amount: 100, basis: .typed))
    }

    @Test func aWelcomeBonusCountsPurchasesLessRefundsAndNothingElse() {
        let terms = WelcomeBonus(spend: 4000, worth: 750, opened: day(2027, 1, 10), ends: day(2027, 4, 9))
        var record = CardCreditRecord()
        record.bonus = terms
        let rows = [row("before", day(2027, 1, 9), "Shop", -500, "Shopping"), row("1", day(2027, 1, 10), "Shop", -1000, "Shopping"),
                    row("2", day(2027, 2, 1), "Shop", -600, "Dining"), row("back", day(2027, 2, 2), "Shop", 100, "Shopping"),
                    row("fee", day(2027, 2, 3), "ANNUAL FEE", -95, "Fees"), row("interest", day(2027, 2, 3), "INTEREST", -20, "Interest Charges"),
                    row("pay", day(2027, 2, 4), "PAYMENT", 900, "Credit Card Payment"), row("dine", day(2027, 2, 20), "AMEX DINING CREDIT", 10)]
        let bonus = credits([dining], rows, record: record, on: day(2027, 3, 1)).bonus!
        // 1000 + 600 − 100. March 1 to April 9 is 40 days: 2500 / 40.
        #expect(bonus.spent == 1500 && bonus.left == 2500)
        #expect(bonus.daysLeft == 40 && bonus.perDay == Decimal(6250) / 100)
        // 1500 in 51 days is 29 a day, well under 62.50.
        #expect(bonus.state == .open && bonus.isAtRisk)
        #expect(bonus.rows.map(\.id) == ["back", "2", "1"])
        #expect(credits([], rows, record: record, on: day(2027, 4, 9)).bonus?.daysLeft == 1)
        #expect(credits([], rows, record: record, on: day(2027, 4, 10)).bonus?.state == .missed)
        let done = credits([], rows + [row("3", day(2027, 4, 9), "Shop", -2500, "Travel")], record: record, on: day(2027, 5, 1)).bonus
        #expect(done?.state == .reached && done?.isAtRisk == false && done?.left == 0)
    }

    @Test func remindersCoverCreditsAboutToEndAndABonusAtRisk() {
        let card = RewardCard(id: "card", name: "Card", baseRate: 0.01, rules: [], annualFee: 95)
        func reminders(_ today: Date, _ record: CardCreditRecord = .init()) -> [String] {
            let held = credits([dining, resy], record: record, on: today)
            return CardPlan(analytics: LedgerAnalytics(snapshot: LedgerSnapshot(accounts: []), currency: "USD", calendar: calendar), cards: [card],
                            linked: [:], credits: [held], through: today, digits: 2).reminders.map {
                guard case .credits(_, let items, _) = $0 else { return String($0.id.prefix(5)) }
                return items.map(\.id).joined(separator: "+")
            }
        }
        #expect(reminders(day(2027, 3, 23)).isEmpty && reminders(day(2027, 3, 24)) == ["dining"])
        // Both end on June 30, so they are one reminder.
        #expect(reminders(day(2027, 6, 25)) == ["resy+dining"] && reminders(day(2027, 6, 5)) == ["resy"])
        var used = CardCreditRecord()
        used.mark(dining, used: 10, today: day(2027, 3, 24), anniversary: nil, calendar: calendar)
        #expect(reminders(day(2027, 3, 24), used).isEmpty)
        used.bonus = WelcomeBonus(spend: 500, worth: 200, opened: day(2027, 1, 1), ends: day(2027, 4, 1))
        #expect(reminders(day(2027, 3, 24), used) == ["bonus"])
    }

    @Test func recordedCreditsDecideTheFeeInThePlan() {
        let account = FinancialAccount(id: "a", name: "Card", institution: "Harbor Bank", kind: .credit, currency: "USD", balance: 0, asOf: day(2027, 3, 1))
        let card = RewardCard(id: "card", name: "Card", baseRate: 0.01, rules: [], annualFee: 95)
        let rows = [row("0", day(2026, 1, 5), "Shop", -10, "Shopping"), row("1", day(2027, 1, 5), "Shop", -5000, "Shopping")]
        func advice(_ used: Decimal) -> CardPlan.Advice? {
            var record = CardCreditRecord()
            record.mark(resy, used: used, today: day(2027, 2, 1), anniversary: nil, calendar: calendar)
            return CardPlan(analytics: LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account], transactions: rows), currency: "USD", calendar: calendar),
                            cards: [card], linked: ["a": card], credits: [credits([resy], rows, record: record, on: day(2027, 3, 1))],
                            through: day(2027, 3, 1), digits: 2).reviews.first?.advice
        }
        // $50 in rewards: $45 of credits just covers the $95 fee.
        #expect(advice(44) == .downgrade && advice(45) == .keep)
    }

    @Test func removingACreditForgetsWhatWasMarkedAndSavesOnlyChanges() throws {
        let catalog = CardCatalog.credits(for: "amex.gold", calendar: calendar)
        #expect(catalog.map(\.id) == ["amex.gold/dining", "amex.gold/uber", "amex.gold/dunkin", "amex.gold/resy"])
        var record = CardCreditRecord()
        record.own = [resy]
        record.mark(catalog[0], used: 10, today: day(2027, 1, 5), anniversary: nil, calendar: calendar)
        record.remove(catalog[0])
        #expect(record.marks.isEmpty && record.credits(catalog: catalog).map(\.id) == ["amex.gold/uber", "amex.gold/dunkin", "amex.gold/resy", "resy"])
        #expect(try JSONDecoder().decode(CardCreditRecord.self, from: JSONEncoder().encode(record)) == record)
        #expect(try JSONDecoder().decode(CardCreditRecord.self, from: Data("{}".utf8)) == .init())
        record.remove(resy)
        #expect(record.own.isEmpty && record.removed == ["amex.gold/dining"])
    }

    @Test func issuerCreditsBelongToFeeCardsAndAreComplete() {
        let listed = CardCatalog.all.filter { !CardCatalog.credits(for: $0.id, calendar: calendar).isEmpty }
        #expect(listed.count == 17)
        #expect(listed.allSatisfy { $0.annualFee != 0 })
        for credit in listed.flatMap({ CardCatalog.credits(for: $0.id, calendar: calendar) }) {
            #expect(credit.amount > 0 && !credit.name.isEmpty && credit.covers.hasSuffix("."))
            #expect(credit.through.map { $0 > CardCatalog.creditsCheckedOn(calendar) } ?? true)
        }
        #expect(CardCatalog.credits(for: nil).isEmpty && CardCatalog.credits(for: "chase.southwest-plus").isEmpty)
    }
}
