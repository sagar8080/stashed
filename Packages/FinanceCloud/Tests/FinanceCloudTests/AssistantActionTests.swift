import Foundation
import FinanceCore
import FinanceIntelligence
import Testing
@testable import FinanceCloud

@Suite struct AssistantActionTests {
    private func action(_ kind: String, _ extra: [String: Any] = [:]) throws -> AssistantAction {
        var object: [String: Any] = [
            "action": kind, "measure": "", "breakdown": "", "from": "", "to": "", "secondFrom": "", "secondTo": "",
            "categories": [], "excludedCategories": [], "merchants": [], "accounts": [], "words": [], "limit": 0, "amount": "", "answer": ""
        ]
        if ["totals", "compare", "largest"].contains(kind) {
            object["measure"] = "spending"
            object["from"] = "2026-11"
            object["to"] = "2026-11"
        }
        object.merge(extra) { _, updated in updated }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try AssistantAction.decode(String(decoding: data, as: UTF8.self))
    }

    private actor Reports {
        var titles: [String] = []
        var tables = [AssistantTable]()
        func add(_ reply: AssistantReply) {
            titles.append(reply.step.title)
            if let table = reply.table { tables.append(table) }
        }
    }

    private struct Fixture {
        let book: AssistantBook
        let reports = Reports()

        init() {
            let calendar = Calendar(identifier: .gregorian)
            func day(_ month: Int) -> Date {
                calendar.date(from: DateComponents(year: 2026, month: month, day: 15))!
            }
            let snapshot = LedgerSnapshot(
                accounts: [.init(id: "a", name: "Checking", institution: "Bank", kind: .checking,
                                 currency: "USD", balance: 100, asOf: day(12))],
                transactions: [
                    .init(id: "one", accountID: "a", date: day(10), merchant: "Example Coffee", amount: -5, category: "Groceries"),
                    .init(id: "two", accountID: "a", date: day(11), merchant: "Example Coffee", amount: -8, category: "Groceries")
                ] + (9...12).map { month in
                    LedgerTransaction(id: "bill-\(month)", accountID: "a", date: day(month),
                                      merchant: "Fixture Streaming", amount: -12, category: "Subscriptions")
                })
            let schedule = LedgerAnalytics(snapshot: snapshot, currency: "USD", calendar: calendar).recurring(asOf: day(12))
            book = AssistantBook(snapshot: snapshot, currency: "USD", accounts: [.init(id: "a", name: "Checking", kind: "checking")],
                categories: ["Groceries", "Rent", "Subscriptions", "Coffee", "Private Label"], recurring: schedule,
                today: day(12), calendar: calendar)
        }

        func run(_ action: AssistantAction, _ question: String, words: [String] = []) async throws -> String {
            await book.setQuestion(question)
            let opening = await book.opening(question: question)
            let toolbox = AssistantToolbox(book: book) { [reports] reply in await reports.add(reply) }
            return try await action.perform(toolbox: toolbox, question: question, opening: opening, visible: ["A1", "M1", "C1"],
                                            resolvedMerchants: words.isEmpty ? nil : ["M1"], prior: nil, merchantWords: words)
        }
    }

    @Test func protocolTemplateMatchesTheStrictDecoder() throws {
        let template = try #require(AssistantAction.instructions.split(separator: "\n").first { $0.hasPrefix("{") })
        let parsed = try AssistantAction.decode(String(template))
        #expect(parsed.action == .unavailable)
        let alternative = try action("unavailable", ["breakdown": "none"])
        #expect(parsed == alternative)
    }

    @Test func everyWorkbookStarterCanUseItsMatchingTool() async throws {
        let fixture = Fixture()
        let comparison = try action("compare", ["breakdown": "category", "from": "2026-10", "to": "2026-10",
                                                "secondFrom": "2026-11", "secondTo": "2026-11"])
        let change = try await fixture.run(comparison, "Why did my spending change last month?")
        #expect(change.contains("Groceries:"))
        let largest = try action("largest", ["breakdown": "none", "limit": 3])
        let purchases = try await fixture.run(largest, "What were my largest purchases last month?")
        #expect(purchases.contains("M1"))
        let totals = try action("totals", ["breakdown": "month", "from": "2026-01", "to": "2026-12"])
        let monthly = try await fixture.run(totals, "How much did I spend each month this year?")
        #expect(monthly.contains("2026-11:"))
        let recurring = try action("recurring", ["breakdown": "none"])
        let schedule = try await fixture.run(recurring, "Which charges repeat every month?")
        #expect(schedule.contains("Recurring charges") && schedule.contains("[F"))
        #expect(!schedule.contains("Fixture Streaming"))
        let titles = await fixture.reports.titles
        #expect(titles.count == 4 && titles.last == "Recurring charges")
    }

    @Test func equivalentInputsKeepTheSameScopeAndFactValidation() async throws {
        let fixture = Fixture()
        let query = try action("totals", ["from": " 2026-11 ", "accounts": [" [a1] "],
                                          "categories": [" Groceries "], "excludedCategories": ["[c1]"]])
        let plain = try action("totals", ["breakdown": "none", "accounts": ["A1"], "categories": ["Groceries"],
                                          "excludedCategories": ["C1"]])
        #expect(query == plain)
        let result = try await fixture.run(query, "What did I spend in Groceries on A1 excluding C1 last month?")
        #expect(result.contains("Excluding: C1") && result.contains("[F1]"))
        let final = try action("answer", ["breakdown": "none", "answer": "\nRecorded spending was [F1].\nAcross [F2] transactions.\t"])
        #expect(final.answer == "Recorded spending was [F1]. Across [F2] transactions.")
        #expect(await fixture.book.validates(final.answer, since: 0))
        let invented = try action("answer", ["answer": "Recorded spending was [F1].\nPlus $123.45."])
        #expect(await !fixture.book.validates(invented.answer, since: 0))
    }

    @Test func aResolvedMerchantCanUseBracketsButCannotBeInvented() async throws {
        let fixture = Fixture()
        let question = "What did I spend at Example Coffee last month?"
        let search = try action("findMerchants", ["words": [" Example Coffee "], "breakdown": "none"])
        _ = try await fixture.run(search, question)
        let totals = try action("totals", ["merchants": ["[M1]"]])
        let result = try await fixture.run(totals, question, words: search.words)
        #expect(result.contains("Only: M1"))
        let unknown = try action("totals", ["merchants": ["[M99]"]])
        await #expect(throws: CloudMerchantError.response) {
            _ = try await fixture.run(unknown, question, words: search.words)
        }
    }

    @Test func harmlessDefaultsCannotHideContradictoryArgumentsOrDropFilters() async throws {
        let malformed: [(String, [String: Any])] = [
            ("answer", ["answer": "Here is [F1].", "measure": "spending"]),
            ("answer", ["answer": "Bad\u{0} text [F1]."]),
            ("unavailable", ["answer": "Extra text"]),
            ("recurring", ["accounts": ["[A1]"]]),
            ("largest", ["breakdown": "month", "limit": 4]),
            ("totals", ["accounts": ["A1", "[A1]"]]),
            ("totals", ["from": " "]),
            ("totals", ["categories": [" "]]),
            ("totals", ["unexpected": true])
        ]
        for (kind, arguments) in malformed {
            #expect(throws: CloudMerchantError.response) { try action(kind, arguments) }
        }
        let fixture = Fixture()
        let recurring = try action("recurring")
        for question in ["Which charges repeat every month except Rent?", "Which bills repeat in November?",
                         "Which payments repeat at Example?", "What is my spending?"] {
            await #expect(throws: CloudMerchantError.response) { _ = try await fixture.run(recurring, question) }
        }
        let groupedWrongly = try action("totals", ["from": "2026-01", "to": "2026-12"])
        await #expect(throws: CloudMerchantError.response) {
            _ = try await fixture.run(groupedWrongly, "How much did I spend each month this year?")
        }
        #expect(await fixture.reports.titles.isEmpty)
    }
}

extension AssistantActionTests {
    @Test func comparisonJourneyUsesIdenticalLocalAndCloudEvidence() async throws {
        let calendar = Calendar(identifier: .gregorian)
        func day(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: .init(year: 2026, month: month, day: day))!
        }
        var ledger = LedgerSnapshot(accounts: [.init(id: "x", name: "Primary", institution: "Synthetic", kind: .checking,
                                                     currency: "USD", balance: 100, asOf: day(11, 1))])
        ledger.statementIntervals = [.init(accountID: "x", firstDay: day(5, 1), lastDay: day(10, 31))]
        let expenses: [(String, Decimal, Decimal)] = [("Housing", 1500, 1500), ("Shopping", 200, 136),
            ("Groceries", 390, 432.20), ("Dining", 260, 356.40), ("Travel", 100, 172), ("Travel", 0, 98), ("Travel", 0, 40)]
        for (i, expense) in expenses.enumerated() {
            for month in 9...10 {
                let cost = month == 9 ? expense.1 : expense.2
                if cost == 0 { continue }
                ledger.transactions.append(.init(id: "row-\(month)-\(i)", accountID: "x", date: day(month, i+1),
                    merchant: "Fictional Vendor", amount: -cost, category: expense.0))
            }
        }
        func book() -> AssistantBook {
            AssistantBook(snapshot: ledger, currency: "USD", accounts: [.init(id: "x", name: "Primary", kind: "checking")],
                categories: expenses.map(\.0), recurring: [], today: day(11, 12), calendar: calendar)
        }
        let local = book(), cloud = book(), localLog = Reports(), cloudLog = Reports()
        let chat = LocalLedgerAssistant().conversation(instructions: "", toolbox: .init(book: local) { await localLog.add($0) })
        let remote = AssistantToolbox(book: cloud) { await cloudLog.add($0) }
        for exclude in [false, true] {
            let question = "Compare spending from September 2026 to October 2026" + (exclude ? " excluding Travel?" : "?")
            let prompt = exclude ? await local.followUp(question: "What if I exclude travel?") :
                                   await local.opening(question: "Why did I spend more in October?")
            for try await _ in chat.send(prompt) {}
            let lookup = try action("compare", ["from": "2026-09", "to": "2026-09", "secondFrom": "2026-10",
                "secondTo": "2026-10", "breakdown": "category", "excludedCategories": exclude ? ["Travel"] : []])
            let sent = try await lookup.perform(toolbox: remote, question: question, opening: await cloud.opening(question: question),
                                                visible: [], resolvedMerchants: nil, prior: nil)
            #expect(!sent.contains("Fictional") && !sent.contains("row-") && !sent.contains("2734.60"))
            let a = try #require(await localLog.tables.last)
            let b = try #require(await cloudLog.tables.last)
            #expect(a == b)
            let chart = try #require(a.presentation(currency: "USD"))
            #expect(chart.context.complete)
            #expect(chart.before == (exclude ? 2350 : 2450))
            #expect(chart.value == (exclude ? 2424.60 : 2734.60))
            #expect(chart.delta == (exclude ? 74.60 : 284.60))
            #expect(chart.points.reduce(Decimal.zero) { $0 + ($1.delta ?? 0) } == chart.delta)
            if !exclude {
                #expect(chart.points.first?.label == "Travel")
                #expect(chart.context.evidence.first?.count == 3)
                #expect(chart.context.evidence.first?.reduce(Decimal.zero) { $0 + $1.value } == 310)
            }
            #expect(try JSONDecoder().decode(AssistantTable.self, from: JSONEncoder().encode(a)) == a)
        }
        for try await _ in chat.send(await local.followUp(question: "Spending each month from May 2026 to October 2026 excluding Travel?")) {}
        let trend = try #require(await localLog.tables.last?.presentation(currency: "USD"))
        #expect(trend.points.count == 6 && trend.points.last?.average == 1591.53)
    }
}
