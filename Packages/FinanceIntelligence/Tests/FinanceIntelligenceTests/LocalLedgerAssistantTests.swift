import Foundation
import Testing
import FinanceCore
@testable import FinanceIntelligence

@Suite struct LocalLedgerAssistantTests {
    private actor Log {
        var replies: [AssistantReply] = []
        func add(_ reply: AssistantReply) { replies.append(reply) }
    }

    private actor Reader: QuestionReader {
        nonisolated let engine: Engine
        let result: QuestionReading
        var requests: [QuestionRequest] = []
        init(_ engine: Engine, words: [String]) {
            self.engine = engine
            result = QuestionReading(intent: "spending", merchantWords: words, start: "1999-03-01")
        }
        func read(_ request: QuestionRequest) -> QuestionReading {
            requests.append(request)
            return result
        }
    }

    private struct Session {
        let log: Log
        let book: AssistantBook
        let chat: any AssistantConversation

        init(_ reader: (any QuestionReader)? = nil) {
            let fixture = AssistantTests()
            var snapshot = fixture.ledger
            snapshot.transactions.append(.init(id: "rent", accountID: "chk", date: fixture.date(2026, 10, 1),
                                               merchant: "Synthetic Apartment", amount: -900, category: "Rent"))
            let book = AssistantBook(snapshot: snapshot, currency: "USD",
                                     accounts: [.init(id: "chk", name: "Household", kind: "checking"),
                                                .init(id: "card", name: "Everyday", kind: "credit card")],
                                     categories: ["Rent", "Dining", "Groceries"], recurring: [],
                                     today: fixture.date(2026, 11, 15), calendar: fixture.calendar)
            let log = Log()
            self.log = log
            self.book = book
            chat = LocalLedgerAssistant(reader: reader).conversation(instructions: "", toolbox: .init(book: book) {
                await log.add($0)
            })
        }

        func ask(_ question: String, follow: Bool = false) async throws -> String {
            let prompt = follow ? await book.followUp(question: question) : await book.opening(question: question)
            var response = ""
            for try await text in chat.send(prompt) { response = text }
            let rendered = await book.currentSlots().render(response, currency: "USD", isComplete: true)
            #expect(!rendered.removedFigure)
            #expect(!response.isEmpty)
            return response
        }
    }

    @Test func comparisonAndExclusionUseNewFactsForTheSamePeriods() async throws {
        let session = Session()
        let first = try await session.ask("Why did my spending change last month?")
        #expect(first.contains("September 2026") && first.contains("October 2026"))
        #expect(first.contains("[F1]") && first.contains("[F2]") && first.contains("Rent"))
        let count = await session.book.factCount()
        let next = try await session.ask("What if we exclude rent?", follow: true)
        #expect(next.contains("September 2026") && next.contains("October 2026"))
        #expect(next.contains("excluding Rent") && next.contains("[F\(count + 1)]"))
        let facts = await session.book.currentSlots().facts
        #expect(facts[0].value == .money(347.9))
        #expect(facts[1].value == .money(1588.22))
        #expect(facts[count].value == .money(347.9))
        #expect(facts[count + 1].value == .money(688.22))
        let replies = await session.log.replies
        #expect(replies.count == 2)
        #expect(replies.last?.table?.columns.first == "Category")
    }

    @Test func totalsLargestAndBreakdownsAreLedgerLookups() async throws {
        let session = Session()
        let answer = try await session.ask("How much money came in last month?")
        #expect(answer.contains("Income") && answer.contains("[F1]"))
        #expect(await session.book.currentSlots().facts.first?.value == .money(2000))
        let largest = try await session.ask("What were my largest purchases in October 2026?")
        #expect(largest.contains("[M") && largest.contains("[F"))
        let monthly = try await session.ask("How much did I spend each month from September to October 2026?")
        #expect(monthly.contains("September 2026 through October 2026"))
        let replies = await session.log.replies
        #expect(replies.last?.table?.isMonthly == true)
        #expect(replies.last?.table?.rows.count == 2)
    }

    @Test func untrustedOrUnsupportedScopesCannotBecomeTotals() async throws {
        let reader = Reader(.claude, words: ["safeway"])
        let session = Session(reader)
        #expect(LocalLedgerAssistant(reader: reader).engine == .local(name: "Stashed"))
        for question in ["How much did I spend on zebras last month?", "How much did I spend yesterday?",
                         "Should I invest my income?", "What is my balance?", "Exclude an unknown category"] {
            let text = try await session.ask(question)
            #expect(!text.contains("[F"))
        }
        #expect(await reader.requests.isEmpty)
        #expect(await session.log.replies.isEmpty)
    }

    @Test func namedMonthsAndGapsKeepTheirActualCoverage() async throws {
        let session = Session()
        let answer = try await session.ask("How did my grocery spending change from September to October 2026?")
        #expect(answer.contains("Groceries") && answer.contains("Coverage is incomplete"))
        let facts = await session.book.currentSlots().facts
        #expect(facts.prefix(2).map(\.value) == [.money(101.4), .money(675.22)])
        let missing = try await session.ask("Compare spending from August to September 2026")
        #expect(!missing.contains("[F"))
        #expect(await session.book.factCount() == facts.count)
    }

    @Test func recurringUsesOnlyTheBookSchedule() async throws {
        let fixture = ForesightTests()
        let book = AssistantBook(snapshot: fixture.household, currency: "USD",
                                 accounts: [.init(id: "chk", name: "Bills", kind: "checking")],
                                 categories: [], recurring: fixture.bills(fixture.household),
                                 today: fixture.today, calendar: fixture.calendar)
        let log = Log()
        let chat = LocalLedgerAssistant().conversation(instructions: "", toolbox: .init(book: book) {
            await log.add($0)
        })
        let prompt = await book.opening(question: "Which charges repeat every month?")
        var answer = ""
        for try await text in chat.send(prompt) { answer = text }
        #expect(answer.contains("[M") && answer.contains("[F1]"))
        #expect(await book.validates(answer, since: 0))
        #expect(await log.replies.first?.table?.title == "Recurring charges")
    }

    @Test func aDeviceReaderGetsNoLedgerDataAndCannotChooseAnUnmentionedMerchantOrPeriod() async throws {
        let reader = Reader(.appleOnDevice, words: ["blue bottle"])
        let session = Session(reader)
        let question = "How much did I spend on Blue Bottle last month?"
        let answer = try await session.ask(question)
        let requests = await reader.requests
        #expect(requests == [.init(question: question, today: "2026-11-15", categories: [], accounts: [])])
        #expect(answer.contains("October 2026") && answer.contains("[M"))
        #expect(await session.book.currentSlots().facts.contains { $0.value == .money(7.75) })
        let count = await session.book.factCount()
        let refusal = try await session.ask("How much did I spend on Safeway last month?")
        #expect(!refusal.contains("[F"))
        #expect(await session.book.factCount() == count)
    }
}
