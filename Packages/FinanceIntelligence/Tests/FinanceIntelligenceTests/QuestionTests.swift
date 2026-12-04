import Foundation
import Testing
import FinanceCore
import FoundationModels
@testable import FinanceIntelligence

/// Ask Stashed: a model's reading is checked in code, then code runs it and writes the answer.
@Suite struct QuestionTests {
    let calendar = Calendar(identifier: .gregorian)
    func date(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))! }

    var ledger: LedgerSnapshot {
        LedgerSnapshot(accounts: [
            .init(id: "chk", name: "Everyday Checking", institution: "Bank", kind: .checking, currency: "USD", balance: 900, asOf: date(2026, 12, 3)),
            .init(id: "eur", name: "Euro Account", institution: "Bank", kind: .checking, currency: "EUR", balance: 50, asOf: date(2026, 12, 3)),
        ], transactions: [
            .init(id: "1", accountID: "chk", date: date(2026, 9, 2), merchant: "BLUE BOTTLE COFFEE", amount: -6.5, category: "Dining"),
            .init(id: "2", accountID: "chk", date: date(2026, 10, 5), merchant: "STARBUCKS 1234", amount: -5.25, category: "Dining"),
            .init(id: "3", accountID: "chk", date: date(2026, 8, 30), merchant: "BLUE BOTTLE COFFEE", amount: -7, category: "Dining"),
            .init(id: "4", accountID: "chk", date: date(2026, 10, 9), merchant: "SAFEWAY", amount: -80, category: "Groceries"),
            .init(id: "5", accountID: "chk", date: date(2026, 10, 15), merchant: "ACME PAYROLL", amount: 2000, category: "Income"),
            .init(id: "6", accountID: "chk", date: date(2026, 10, 16), merchant: "TO SAVINGS", amount: -500, category: "Transfer"),
            .init(id: "7", accountID: "eur", date: date(2026, 10, 1), merchant: "CAFE", amount: -4, category: "Dining"),
        ])
    }

    @Test func checksEveryFieldOfAReading() {
        let reading = QuestionReading(intent: "Spending", categories: ["dining", "Crypto"], merchantWords: ["coffee", "", "Dining"],
                                      accounts: ["Everyday Checking", "Offshore"], start: "2026-09-01", end: "2026-02-30",
                                      minimum: "$5", maximum: "-3", grouping: "month")
        let question = LedgerQuestion(reading: reading, categories: ["Dining", "Groceries"], accounts: ["Everyday Checking": "chk"], calendar: calendar)
        #expect(question.intent == .spending)
        #expect(question.categories == ["Dining"])
        #expect(question.merchantWords == ["coffee"])
        #expect(question.accountIDs == ["chk"])
        #expect(question.start == calendar.date(from: DateComponents(year: 2026, month: 9, day: 1)))
        #expect(question.end == nil)
        #expect(question.minimum == 5)
        #expect(question.maximum == nil)
        #expect(question.grouping == .month)
        #expect(LedgerQuestion(reading: QuestionReading(intent: "delete everything"), categories: [], accounts: [:]).intent == .list)
    }

    @Test func answersInCodeFromATemplate() {
        let question = LedgerQuestion(intent: .spending, merchantWords: ["coffee", "starbucks"],
                                      start: calendar.date(from: DateComponents(year: 2026, month: 9, day: 1)),
                                      end: calendar.date(from: DateComponents(year: 2026, month: 12, day: 4)), grouping: .merchant)
        let answer = LedgerAnswering.answer(question, in: ledger, currency: "USD", calendar: calendar)
        #expect(answer.rows.map(\.id) == ["2", "1"])
        #expect(answer.total == 11.75)
        #expect(answer.sentence == "You spent $11.75 matching “coffee” or “starbucks” from Sep 1, 2026 to Dec 3, 2026, across 2 transactions.")
        #expect(answer.groups.map(\.name) == ["Blue Bottle Coffee", "Starbucks"])
    }

    @Test func leavesTransfersOutAndFindsTheLargest() {
        // "Largest purchases" never ranks the $2,000 payroll above a purchase.
        let largest = LedgerAnswering.answer(LedgerQuestion(intent: .largest), in: ledger, currency: "USD", calendar: calendar)
        #expect(largest.rows.map(\.id) == ["4", "3", "1", "2"])
        #expect(largest.total == Decimal(string: "98.75"))
        #expect(largest.sentence == "The largest purchase is $80.00 at Safeway on Oct 9, 2026.")
        let paid = LedgerAnswering.answer(LedgerQuestion(intent: .largest, categories: ["Income"]), in: ledger, currency: "USD", calendar: calendar)
        #expect(paid.rows.map(\.id) == ["5"])
        #expect(paid.sentence == "The largest payment received in Income is $2,000.00 from Acme Payroll on Oct 15, 2026.")
        let income = LedgerAnswering.answer(LedgerQuestion(intent: .income), in: ledger, currency: "USD", calendar: calendar)
        #expect(income.sentence == "You received $2,000.00, across 1 transaction.")
    }

    @Test func plainSearchUsesTheWholeText() {
        let answer = LedgerAnswering.answer(LedgerQuestion(searching: "blue bottle"), in: ledger, currency: "USD", calendar: calendar)
        #expect(answer.rows.map(\.id) == ["1", "3"])
    }

    @Test func readsTheLineFormat() {
        let reading = FoundationModelsQuestionReader<SystemLanguageModel>.parseLines("""
        <think>coffee</think>
        intent: spending
        categories: Dining; none
        merchant words: coffee; starbucks
        accounts:
        start: 2026-09-01
        end:
        grouping: month
        surprise: rm -rf
        """)
        #expect(reading == QuestionReading(intent: "spending", categories: ["Dining"], merchantWords: ["coffee", "starbucks"], start: "2026-09-01", grouping: "month"))
    }

    @Test func scrubsWhatCouldIdentifyThePerson() {
        #expect(QuestionScrubber.scrub("How much did I send to sam@example.com from card 4111 1111 1111 1111 since 2025?")
            == "How much did I send to from card since 2025?")
        #expect(QuestionScrubber.scrub("Charges over $1,200 at www.shop.example/x or call 555-123-4567") == "Charges over $1,200 at or call")
        #expect(QuestionScrubber.scrub("What did I pay John Smith in October?") == "What did I pay someone in October?")
        #expect(QuestionScrubber.scrub("Coffee at Trader Joe's") == "Coffee at Trader Joe's")
    }
}
