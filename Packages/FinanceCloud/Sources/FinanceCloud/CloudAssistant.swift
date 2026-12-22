import Foundation
import FinanceIntelligence

/// The caller may present these fixed messages and stage identifiers. No raw
/// model output, server response, ledger value or token can appear in them.
public enum ChatGPTAnswerError: String, LocalizedError, Sendable, Equatable {
    case stream, action, scope, repeated, evidence, audit

    public var errorDescription: String? {
        switch self {
        case .stream: "ChatGPT’s reply was interrupted or incomplete. Check the connection and try again."
        case .action: "ChatGPT returned a step Stashed couldn’t read. Try asking again or choose another model."
        case .scope: "The proposed lookup didn’t match your question. Try specifying a calendar month and a category or merchant."
        case .repeated: "ChatGPT repeated a lookup. Stashed stopped to avoid using more of your plan."
        case .evidence: "Stashed couldn’t verify ChatGPT’s explanation against the figures for this question."
        case .audit: "Stashed couldn’t save the request to the cloud log. No further requests were sent."
        }
    }
}

extension CloudEngines {
    public static func chatGPTAssistant(model: String, accessToken: @escaping @Sendable () async throws -> String) -> any AssistantEngine {
        CloudAssistant(model: model, accessToken: accessToken)
    }
}

struct CloudAssistant: AssistantEngine {
    let model: String
    let accessToken: @Sendable () async throws -> String
    var protocolClass: URLProtocol.Type?
    var engine: Engine { .openAI }

    func conversation(instructions: String, toolbox: AssistantToolbox) -> any AssistantConversation {
        // Use the audited instructions only. A caller cannot embed ledger data
        // or change the allowed operations in an additional system message.
        CloudConversation(engine: self, toolbox: toolbox)
    }

}

private actor CloudConversation: AssistantConversation {
    private let engine: CloudAssistant
    private let toolbox: AssistantToolbox
    private var writing = false
    private var attempts = 0
    private var opening: String?
    private var previous = [Turn]()
    // Only the last validated local query, never model prose. This is not part
    // of the serialized context. It guards against dropped follow-up filters.
    private var priorLookup: AssistantAction?

    private struct Turn: Encodable {
        let question: String
        var results = [String]()
    }

    private struct Context: Encodable {
        let opening: String
        let previous: [Turn]
        let current: Turn
    }

    init(engine: CloudAssistant, toolbox: AssistantToolbox) {
        self.engine = engine
        self.toolbox = toolbox
    }

    nonisolated func send(_ prompt: String) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let answer = try await self.run(prompt)
                    try Task.checkCancellation()
                    // Never stream an unvalidated partial amount, identifier or tool call.
                    continuation.yield(answer)
                    continuation.finish()
                } catch is CancellationError { continuation.finish(throwing: CancellationError()) }
                catch {
                    if Task.isCancelled { continuation.finish(throwing: CancellationError()) }
                    else if let step = error as? ChatGPTAnswerError { continuation.finish(throwing: step) }
                    else { continuation.finish(throwing: error as? CloudMerchantError ?? .response) }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ prompt: String) async throws -> String {
        try Task.checkCancellation()
        guard !writing, attempts < 12 else { throw CloudMerchantError.conversationLimit }
        writing = true
        defer { writing = false }
        attempts += 1
        // Accept only the exact opening or follow-up prepared and logged by
        // the host. Keep the opening context separate from the first question.
        let marker = "Question: \""
        guard prompt.utf8.count <= 32_768, let line = prompt.split(separator: "\n").last,
              line.hasPrefix(marker), line.hasSuffix("\"") else { throw CloudMerchantError.input }
        let question = String(line.dropFirst(marker.count).dropLast())
        guard (1...2000).contains(question.count), question.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw CloudMerchantError.input
        }
        let followUp = await toolbox.book.followUp(question: question)
        if opening == nil {
            let expected = await toolbox.book.opening(question: question)
            guard prompt == expected, prompt.hasSuffix(followUp) else { throw CloudMerchantError.input }
            opening = String(prompt.dropLast(followUp.count))
        } else if prompt != followUp { throw CloudMerchantError.input }
        guard let opening else { throw CloudMerchantError.input }
        try Task.checkCancellation()
        await toolbox.book.setQuestion(question)
        let client = CloudMerchantCategorizer(model: engine.model, accessToken: engine.accessToken, protocolClass: engine.protocolClass)
        let baseline = await toolbox.book.factCount()
        var turn = Turn(question: followUp)
        var actions = Set<AssistantAction>()
        var resolvedMerchants: Set<String>?
        var merchantWords = [String]()
        var lookup: AssistantAction?
        var visible = AssistantAction.ids(in: opening + previous.flatMap(\.results).joined(separator: "\n"))
        visible = visible.filter { !$0.hasPrefix("F") }
        for step in 0...4 {
            try Task.checkCancellation()
            let context = Context(opening: opening, previous: previous, current: turn)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(context), data.count <= 32_768 else { throw CloudMerchantError.conversationLimit }
            let action = try await client.nextAction(input: String(decoding: data, as: UTF8.self))
            try Task.checkCancellation()
            guard actions.insert(action).inserted else { throw ChatGPTAnswerError.repeated }
            if action.action == .answer || action.action == .unavailable {
                let answer: String
                if action.action == .answer {
                    guard lookup != nil, AssistantAction.ids(in: action.answer).isSubset(of: visible),
                          await toolbox.book.validates(action.answer, since: baseline) else { throw ChatGPTAnswerError.evidence }
                    answer = action.answer
                } else {
                    answer = "I couldn’t verify that from the available records. Can you narrow the question to a month, category or merchant?"
                }
                try Task.checkCancellation()
                // Reuse logged material only. Neither generated prose nor raw
                // model arguments ever enter another provider request.
                previous = Array((previous + [turn]).suffix(3))
                priorLookup = action.action == .answer ? lookup : nil
                return answer
            }
            guard step < 4 else { throw CloudMerchantError.conversationLimit }
            let before = await toolbox.book.factCount()
            let report: String
            do {
                report = try await action.perform(toolbox: toolbox, question: question, opening: opening,
                                                  visible: visible, resolvedMerchants: resolvedMerchants,
                                                  prior: priorLookup, merchantWords: merchantWords)
            } catch is CancellationError { throw CancellationError() }
            catch CloudMerchantError.response { throw ChatGPTAnswerError.scope }
            catch let failure as CloudMerchantError { throw failure }
            catch { throw ChatGPTAnswerError.audit }
            try Task.checkCancellation()
            if action.action == .propose {
                // The card says the rest, so the plan isn't asked for another message.
                turn.results.append(report)
                previous = Array((previous + [turn]).suffix(3))
                priorLookup = nil
                return report.hasPrefix("No change was proposed.") ?
                    "I couldn’t turn that into a change. Name one merchant and a category, a category and a monthly limit, or a goal and an amount." :
                    "Review this change. Nothing has changed yet."
            }
            let ids = AssistantAction.ids(in: report)
            if action.action == .findMerchants {
                // A search count is not an amount or a spending result.
                merchantWords = action.words
                resolvedMerchants = ids.filter { $0.hasPrefix("M") }
                visible.formUnion(ids.filter { !$0.hasPrefix("F") })
            } else {
                lookup = action
                visible.formUnion(ids)
            }
            turn.results.append(report)
            // No fresh evidence means no model-supplied number can be verified.
            // Answer from the actual tool outcome without a second plan request.
            if await toolbox.book.factCount() == before {
                try Task.checkCancellation()
                previous = Array((previous + [turn]).suffix(3))
                priorLookup = nil
                switch action.action {
                case .recurring: return "Stashed found no recurring charges in the recorded activity."
                case .findMerchants: return "I couldn’t match that merchant. Try the name shown in Transactions."
                case .compare: return "Stashed needs recorded activity in both periods to calculate a change."
                case .largest where report.hasSuffix("None."): return "Stashed found no matching transactions in the recorded activity."
                default: return "There isn’t enough recorded activity to answer that question for the selected period."
                }
            }
        }
        throw CloudMerchantError.conversationLimit
    }
}
