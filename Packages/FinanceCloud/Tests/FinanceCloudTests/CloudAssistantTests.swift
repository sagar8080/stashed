import Foundation
import FinanceCore
import FinanceIntelligence
import Synchronization
import Testing
@testable import FinanceCloud

private typealias Fields = [String: Any]

private func step(_ action: String, _ arguments: Fields = [:]) -> String {
    var fields: Fields = [
        "action": action, "measure": "", "breakdown": "", "from": "", "to": "", "secondFrom": "", "secondTo": "",
        "categories": [], "excludedCategories": [], "merchants": [], "accounts": [], "words": [], "limit": 0, "amount": "", "answer": ""
    ]
    if ["totals", "compare", "largest"].contains(action) {
        fields["measure"] = "spending"
        fields["breakdown"] = action == "largest" ? "" : "none"
        fields["from"] = "2026-11"
        fields["to"] = "2026-11"
    }
    fields.merge(arguments) { _, value in value }
    return String(decoding: try! JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
}

private final class Script: Sendable {
    let book: AssistantBook
    let tokenReads = Mutex(0)
    let requests = Mutex<[Data]>([])
    let logged = Mutex<[String]>([])
    let proposed = Mutex<[ProposalReading]>([])
    let queue: Mutex<[String]>

    init(_ steps: [String]) {
        queue = Mutex(steps)
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12))!
        let snapshot = LedgerSnapshot(
            accounts: [.init(id: "hiddenID", name: "Private checking", institution: "Local bank", kind: .checking,
                             currency: "USD", balance: Decimal(173242) / 100, asOf: today)],
            transactions: [
                .init(id: "private1", accountID: "hiddenID", date: date, merchant: "EXAMPLE STORE", amount: Decimal(-1843) / 100, category: "Dining"),
                .init(id: "private2", accountID: "hiddenID", date: today, merchant: "EXAMPLE STORE", amount: Decimal(-3467) / 100, category: "Dining")
            ])
        let changes = ProposalBook(presented: snapshot, raw: snapshot, overlay: LedgerOverlay(), budgets: [], goals: [], currency: "USD", today: today, calendar: calendar)
        book = AssistantBook(snapshot: snapshot, currency: "USD", accounts: [.init(id: "hiddenID", name: "Private checking", kind: "checking")],
            categories: ["Dining", "Groceries", "Rent"], recurring: [], today: today, calendar: calendar, proposals: changes)
    }

    func conversation(refuseLog: Bool = false) -> any AssistantConversation {
        let key = token(UUID().uuidString)
        AssistantStub.scripts.withLock { $0[key] = self }
        let assistant = CloudAssistant(model: "gpt-fixture", accessToken: { [self] in
            tokenReads.withLock { $0 += 1 }
            return key
        }, protocolClass: AssistantStub.self)
        let toolbox = AssistantToolbox(book: book) { [self] reply in
            if refuseLog { throw URLError(.cannotWriteToFile) }
            logged.withLock { $0.append(reply.step.sent) }
            if let proposal = reply.proposal { proposed.withLock { $0.append(proposal) } }
        }
        return assistant.conversation(instructions: "PRIVATE_CALLER_INSTRUCTIONS", toolbox: toolbox)
    }

    var count: Int { requests.withLock { $0.count } }
    var logs: [String] { logged.withLock { $0 } }
    var reads: Int { tokenReads.withLock { $0 } }
}

private final class AssistantStub: URLProtocol, @unchecked Sendable {
    static let scripts = Mutex<[String: Script]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let key = authorization.map { String($0.dropFirst(7)) } ?? ""
        guard let script = Self.scripts.withLock({ $0[key] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        script.requests.withLock { $0.append(body) }
        let reply = script.queue.withLock { $0.isEmpty ? "{}" : $0.removeFirst() }
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! response(reply))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func ask(_ conversation: any AssistantConversation, _ prompt: String) async throws -> String {
    var messages = [String]()
    for try await text in conversation.send(prompt) { messages.append(text) }
    #expect(messages.count == 1)
    return try #require(messages.last)
}

@Suite struct CloudAssistantTests {
    @Test func lazyTokensAndTwoGroundedTurnsWithNoRawHistory() async throws {
        #expect(CloudEngines.chatGPTAssistant(model: "gpt-fixture", accessToken: { token() }).engine == .openAI)
        let script = Script([
            step("totals"),
            step("answer", ["answer": "Your recorded spending was [F1]."]),
            step("largest", ["limit": 1]),
            step("answer", ["answer": "The largest purchase was [F3] at [M1]."])
        ])
        let chat = script.conversation()
        let first = await script.book.opening(question: "What did I spend in November?")
        #expect(await script.book.accepts(.init(from: "2026-11", to: "2026-11")))
        let firstAction = try AssistantAction.decode(step("totals"))
        #expect(firstAction.action == .totals)
        #expect(script.reads == 0 && script.count == 0)
        let result = try await ask(chat, first)
        #expect(result == "Your recorded spending was [F1].")
        let followUp = await script.book.followUp(question: "And the largest purchase then?")
        let next = try await ask(chat, followUp)
        #expect(next == "The largest purchase was [F3] at [M1].")
        #expect(script.reads == 4 && script.count == 4 && script.logs.count == 2)
        let payloads = script.requests.withLock { $0 }
        for (index, data) in payloads.enumerated() {
            let body = try #require(try JSONSerialization.jsonObject(with: data) as? Fields)
            #expect(body["tools"] == nil && body["previous_response_id"] == nil && body["conversation"] == nil)
            #expect(body["stream"] as? Bool == true && body["store"] as? Bool == false)
            let input = try #require((body["input"] as? [[String: String]])?.first?["content"])
            #expect(input.contains("What did I spend in November?"))
            if index > 0 { #expect(input.contains("[F1]")) }
            if index > 1 { #expect(input.contains("And the largest purchase then?")) }
            let raw = String(decoding: data, as: UTF8.self)
            for blocked in ["hiddenID", "Private checking", "Local bank", "EXAMPLE STORE", "1732.42", "18.43",
                            "34.67", "2026-11-12", "PRIVATE_CALLER_INSTRUCTIONS", "Your recorded spending was"] {
                #expect(!raw.contains(blocked))
            }
        }
    }

    @Test func localLookupsUseOnlyLoggedScope() async throws {
        let lookup = Script([
            step("findMerchants", ["words": ["Example"]]), step("totals", ["merchants": ["M1"]]),
            step("answer", ["answer": "Spending at [M1] came to [F2]."])
        ])
        let prompt = await lookup.book.opening(question: "What did I spend at Example in November?")
        let answer = try await ask(lookup.conversation(), prompt)
        #expect(answer.contains("[F2]") && lookup.logs.count == 2)
        let comparison = Script([
            step("compare", ["secondFrom": "2026-12", "secondTo": "2026-12", "excludedCategories": ["Groceries"]]),
            step("unavailable")
        ])
        let compare = await comparison.book.opening(question: "Compare November and December excluding Groceries.")
        _ = try await ask(comparison.conversation(), compare)
        #expect(comparison.logs.count == 1)
        let recurring = Script([step("recurring"), step("unavailable")])
        let repeatPrompt = await recurring.book.opening(question: "Which recurring bills are there?")
        _ = try await ask(recurring.conversation(), repeatPrompt)
        #expect(recurring.logs.count == 1)
    }

    @Test func aChangeEndsTheTurnWithACardAndSendsNothingNew() async throws {
        let limit = Script([step("totals", ["categories": ["Dining"]]), step("propose", ["categories": ["Dining"], "amount": "[F1]"])])
        let ask1 = await limit.book.opening(question: "Set my Dining budget to what I spent in November")
        let answer = try await ask(limit.conversation(), ask1)
        #expect(answer == "Review this change. Nothing has changed yet.")
        #expect(limit.proposed.withLock { $0 } == [.change(.budget(category: "Dining", limit: Decimal(1843) / 100))])
        // Two requests: the lookup and the proposal. The card needs no third.
        #expect(limit.count == 2 && limit.logs.count == 2 && !limit.logs[1].contains("Dining") && !limit.logs[1].contains("18"))
        let move = Script([step("findMerchants", ["words": ["Example"]]), step("propose", ["merchants": ["M1"], "categories": ["Groceries"]])])
        let ask2 = await move.book.opening(question: "Example should be Groceries")
        _ = try await ask(move.conversation(), ask2)
        guard case .change(.category(_, let name, "Groceries", false))? = move.proposed.withLock({ $0.first }) else { Issue.record("No card"); return }
        #expect(name == "Example")
        #expect(!move.requests.withLock { $0 }.contains { String(decoding: $0, as: UTF8.self).contains("EXAMPLE STORE") })
    }

    @Test func aChangeNobodyAskedForIsRefused() async throws {
        // The question only asks; the amount isn't the person's; the merchant was never looked up.
        for (question, arguments) in [
            ("What did I spend on Dining? My limit is $400.", ["categories": ["Dining"], "amount": "$400"]),
            ("Set my Dining budget to $400", ["categories": ["Dining"], "amount": "$900"]),
        ] as [(String, Fields)] {
            let script = Script([step("propose", arguments)])
            let prompt = await script.book.opening(question: question)
            #expect(try await ask(script.conversation(), prompt).hasPrefix("I couldn’t turn that into a change."))
            #expect(script.proposed.withLock { $0.isEmpty })
        }
        for arguments in [["merchants": ["M1"], "categories": ["Dining"]], ["categories": ["Unseen"], "amount": "$400"], ["categories": ["Dining"], "amount": "F9"],
                          ["categories": ["Dining"]], ["categories": ["Dining"], "amount": "$400", "from": "2026-11"], ["words": ["travel"], "categories": ["Dining"], "amount": "$400"]] as [Fields] {
            let script = Script([step("propose", arguments)])
            let prompt = await script.book.opening(question: "Set my Dining budget to $400")
            await #expect(throws: ChatGPTAnswerError.self) { try await ask(script.conversation(), prompt) }
            #expect(script.proposed.withLock { $0.isEmpty } && script.logs.isEmpty)
        }
        #expect(throws: CloudMerchantError.response) { try AssistantAction.decode(step("totals", ["amount": "$5"])) }
    }

    @Test func rejectsMalformedActionsBeforeLookingAnythingUp() async throws {
        for invalid in [
            step("web_search"), step("totals", ["extra": true]), step("totals", ["from": "2026-13"]),
            step("totals", ["merchants": ["M1"]]), step("totals", ["accounts": ["A99"]]),
            step("totals", ["categories": ["Unseen"]]), step("totals", ["excludedCategories": ["C99"]]),
            step("largest", ["limit": 11]), step("compare", ["secondFrom": "2026-12"]),
            step("findMerchants", ["words": ["invented"]]), step("answer", ["answer": "You spent [F1]."])
        ] {
            let script = Script([invalid])
            let prompt = await script.book.opening(question: "What did I spend in November?")
            await #expect(throws: ChatGPTAnswerError.self) { try await ask(script.conversation(), prompt) }
            #expect(script.logs.isEmpty && script.count == 1)
        }
    }

    @Test func cannotDropExclusionsRepeatQueriesForgeFiguresOrSkipReporting() async throws {
        let totals = step("totals")
        let skipped = Script([totals])
        let constrained = await skipped.book.opening(question: "What did I spend excluding Dining?")
        await #expect(throws: ChatGPTAnswerError.scope) { try await ask(skipped.conversation(), constrained) }
        #expect(skipped.logs.isEmpty)
        for invalid in [totals, step("answer", ["answer": "You spent [F999]."]),
                        step("answer", ["answer": "You spent $123.45, or [F1]."])] {
            let script = Script([totals, invalid])
            let prompt = await script.book.opening(question: "How much did I spend in November?")
            let failure: ChatGPTAnswerError = invalid == totals ? .repeated : .evidence
            await #expect(throws: failure) { try await ask(script.conversation(), prompt) }
            #expect(script.logs.count == 1 && script.count == 2)
        }
        let denied = Script([totals])
        let prompt = await denied.book.opening(question: "What did I spend?")
        await #expect(throws: ChatGPTAnswerError.audit) { try await ask(denied.conversation(refuseLog: true), prompt) }
        #expect(denied.logs.isEmpty && denied.count == 1)
    }

    @Test func followUpRetainsPeriodAndMeasureAndRequiresNewEvidence() async throws {
        let original = step("totals")
        let first = step("answer", ["answer": "Your recorded spending was [F1]."])
        let filtered = step("totals", ["excludedCategories": ["Rent"]])
        let next = step("answer", ["answer": "Excluding rent, recorded spending was [F3]."])
        let good = Script([original, first, filtered, next])
        let chat = good.conversation()
        _ = try await ask(chat, good.book.opening(question: "What did I spend last month?"))
        let answer = try await ask(chat, good.book.followUp(question: "What if we exclude rent?"))
        #expect(answer.contains("[F3]"))
        #expect(good.logs.last?.contains("Excluding: Rent") == true)
        for bad in [
            [first], [filtered, first],
            [filtered, step("answer", ["answer": "You spent [F3] and [F1]."])],
            [step("totals", ["excludedCategories": ["Rent"], "from": "2026-10"])],
            [step("totals", ["excludedCategories": ["Rent"], "measure": "income"])]
        ] {
            let script = Script([original, first] + bad)
            let conversation = script.conversation()
            _ = try await ask(conversation, script.book.opening(question: "What did I spend last month?"))
            let followUp = await script.book.followUp(question: "What if we exclude rent?")
            await #expect(throws: ChatGPTAnswerError.self) { try await ask(conversation, followUp) }
            #expect(script.logs.count == bad.count)
        }
    }

    @Test func noUnscopedMerchantOrWrongDateQueries() async throws {
        for question in ["What did I spend at Example?", "What did I spend in October?", "What did I spend yesterday?"] {
            let script = Script([step("totals")])
            let prompt = await script.book.opening(question: question)
            await #expect(throws: ChatGPTAnswerError.self) { try await ask(script.conversation(), prompt) }
            #expect(script.logs.isEmpty && script.count == 1)
        }
        let lookup = Script([step("findMerchants", ["words": ["Example"]]), step("answer", ["answer": "You spent [F1]."])])
        let prompt = await lookup.book.opening(question: "What did I spend at Example?")
        await #expect(throws: ChatGPTAnswerError.evidence) { try await ask(lookup.conversation(), prompt) }
        #expect(lookup.logs.count == 1)
    }

    @Test func firstQuestionWithARealisticReplyAndNoUnsupportedFields() async throws {
        let s = Script([step("totals"), step("answer", ["breakdown": "none",
            "answer": "You spent [F1] in November.\n\nThat covers [F2] recorded purchase."])])
        let result = try await ask(s.conversation(), s.book.opening(question: "How much did I spend in November?"))
        let slots = await s.book.currentSlots()
        #expect(slots.validates(result))
        #expect(slots.render(result, currency: "USD", isComplete: true).text.contains("18.43"))
        #expect(s.count == 2)
    }

    @Test func noFactsUseLocalOutcomeWithoutAskingForMadeUpFigures() async throws {
        let script = Script([step("recurring", ["breakdown": "none"])])
        let response = try await ask(script.conversation(), script.book.opening(question: "Which charges repeat every month?"))
        #expect(response.contains("no recurring charges"))
        #expect(script.reads == 1 && script.count == 1)
        let comparison = Script([step("compare", ["from": "2026-10", "to": "2026-10",
            "secondFrom": "2026-11", "secondTo": "2026-11", "breakdown": "category"])])
        let result = try await ask(comparison.conversation(), comparison.book.opening(question: "Why did my spending change last month?"))
        #expect(result.contains("both periods"))
        #expect(comparison.reads == 1)
    }

    @Test func identifiesFormatAndScopeFailures() async throws {
        let malformed = Script(["{}"])
        let question = await malformed.book.opening(question: "What did I spend last month?")
        await #expect(throws: ChatGPTAnswerError.action) { try await ask(malformed.conversation(), question) }
        let wrongPeriod = Script([step("totals", ["from": "2026-10", "to": "2026-10"])])
        await #expect(throws: ChatGPTAnswerError.scope) { try await ask(wrongPeriod.conversation(), question) }
        #expect(malformed.logs.isEmpty && wrongPeriod.logs.isEmpty)
    }

    @Test func boundedHistoryAndCost() async throws {
        let script = Script(Array(repeating: step("unavailable"), count: 12))
        let chat = script.conversation()
        _ = try await ask(chat, script.book.opening(question: "Initial question"))
        for turn in 1...11 {
            _ = try await ask(chat, script.book.followUp(question: "Marker \(turn) end"))
        }
        let last = try #require(script.requests.withLock { $0.last })
        let body = String(decoding: last, as: UTF8.self)
        #expect(body.contains("Marker 8 end") && body.contains("Marker 11 end"))
        #expect(!body.contains("Marker 7 end") && !body.contains("Initial question"))
        let question = await script.book.followUp(question: "Over budget")
        await #expect(throws: CloudMerchantError.conversationLimit) { try await ask(chat, question) }
        #expect(script.reads == 12 && script.count == 12)

        let loop = Script(AssistantBreakdown.allCases.map { step("totals", ["breakdown": $0.rawValue]) })
        let prompt = await loop.book.opening(question: "What did I spend in November?")
        await #expect(throws: CloudMerchantError.conversationLimit) { try await ask(loop.conversation(), prompt) }
        #expect(loop.logs.count == 4 && loop.count == 5 && loop.reads == 5)
    }
}
