import Foundation
import Observation
import FinanceCloud
import FinanceCore
import FinanceIntelligence

extension AppState {
    /// Claude for Ask Stashed, when the person turned it on and this build can reach Claude.
    /// It is offered on every Mac, since what it receives is the same on all of them.
    var assistantEngine: (any AssistantEngine)? {
        #if DEBUG
        if let testAssistant { return testAssistant }
        #endif
        guard intelligence.claudeAnswers else { return nil }
        return CloudEngines.claudeAssistant(clientID: Self.claudeClientID)
    }

    /// A conversation over the ledger as it is now, in the current currency, for one workbook page.
    func startAssistantChat(page: UUID) -> AssistantChat? {
        guard isReady, !isLocked, let engine = assistantEngine else { return nil }
        let accounts = snapshot.accounts.filter { $0.currency.uppercased() == currency }
            .map { AssistantBook.Account(id: $0.id, name: $0.name, kind: Self.kindName($0.kind)) }
        let book = AssistantBook(snapshot: snapshot, currency: currency, accounts: accounts, categories: categoryNames,
                                 recurring: recurring(asOf: reference), today: reference)
        return AssistantChat(state: self, page: page, engine: engine, book: book, currency: currency, revision: ledgerRevision)
    }
}

/// One conversation with Claude on a workbook page. Every message that leaves the Mac, the
/// question and each tool's reply, is written to the "Sent to the cloud" log first, and isn't
/// sent if it can't be. Each finished answer is kept on the page. Locking the ledger ends the
/// conversation, and an answer still being written then is not kept.
@MainActor @Observable
final class AssistantChat {
    struct Turn: Identifiable {
        let id = UUID()
        /// What the person typed. Shown on the Mac only; the scrubbed version is what's sent.
        let question: String
        let asked = Date()
        /// The answer on the page this one takes the place of, when the person asked again.
        var replaces: UUID?
        /// The question as sent.
        var prompt = ""
        /// The tools' replies, as sent.
        var steps: [AssistantStep] = []
        /// What each tool worked out, with exact figures, for the person.
        var tables: [AssistantTable] = []
        /// The answer so far, with ids still in it.
        var text = ""
        var isWriting = true
        var problem: String?
    }

    let engine: Engine
    let currency: String
    let page: UUID
    /// The ledger revision the conversation's figures come from.
    let revision: UInt64
    private(set) var turns: [Turn] = []
    private(set) var slots = AssistantSlots()
    private(set) var isWriting = false
    @ObservationIgnored private weak var state: AppState?
    @ObservationIgnored private let assistant: any AssistantEngine
    @ObservationIgnored private let book: AssistantBook
    @ObservationIgnored private let opened: UInt64
    @ObservationIgnored private var conversation: (any AssistantConversation)?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(state: AppState, page: UUID, engine assistant: any AssistantEngine, book: AssistantBook, currency: String, revision: UInt64) {
        self.state = state
        self.page = page
        self.revision = revision
        self.assistant = assistant
        self.engine = assistant.engine
        self.book = book
        self.currency = currency
        opened = state.session
    }

    /// Exactly what the next question sends: the question with names, email addresses and long
    /// numbers removed and, to start a conversation, today's date, category names and accounts by kind.
    func prompt(for question: String) async -> String {
        let scrubbed = QuestionScrubber.scrub(question)
        return conversation == nil ? await book.opening(question: scrubbed) : await book.followUp(question: scrubbed)
    }

    func send(_ question: String, prompt: String, replacing entry: UUID? = nil) {
        guard !isWriting, state != nil else { return }
        turns.append(Turn(question: question, replaces: entry, prompt: prompt))
        isWriting = true
        let index = turns.count - 1
        task = Task { await self.run(prompt, question: QuestionScrubber.scrub(question), turn: index) }
    }

    func stop() {
        task?.cancel()
    }

    func render(_ turn: Turn) -> AssistantRendering {
        slots.render(turn.text, currency: currency, isComplete: !turn.isWriting)
    }

    private func run(_ prompt: String, question: String, turn index: Int) async {
        defer {
            turns[index].isWriting = false
            isWriting = false
            task = nil
            keep(turns[index])
        }
        do {
            guard let state else { throw CancellationError() }
            await book.setQuestion(question)
            adopt(await book.currentSlots())
            try state.recordCloud(CloudLog.Entry(sentAt: .now, engine: engine, step: AssistantStep(title: "Your question", sent: prompt)),
                                  session: opened)
            let conversation = conversation ?? assistant.conversation(instructions: AssistantInstructions.text, toolbox: toolbox())
            self.conversation = conversation
            for try await text in conversation.send(prompt) {
                guard state.session == opened, state.isReady, !state.isLocked else { throw CancellationError() }
                turns[index].text = text
            }
        } catch is CancellationError {
            if turns[index].text.isEmpty { turns[index].problem = "Stopped before Claude answered." }
        } catch {
            turns[index].problem = "Claude couldn’t answer. " + error.localizedDescription
            // The next question starts a new conversation, so Claude gets the context again.
            conversation = nil
        }
    }

    private func toolbox() -> AssistantToolbox {
        AssistantToolbox(book: book) { [weak self] reply in
            guard let self else { throw CancellationError() }
            try await self.record(reply)
        }
    }

    /// Ids only accumulate, so the set that knows more is the newer one.
    private func adopt(_ next: AssistantSlots) {
        let known = { (slots: AssistantSlots) in slots.facts.count + slots.merchants.count + slots.categories.count }
        if known(next) >= known(slots) { slots = next }
    }

    /// Logs a tool's reply before the model gets it. Throwing stops the conversation.
    private func record(_ reply: AssistantReply) throws {
        guard let state else { throw CancellationError() }
        try state.recordCloud(CloudLog.Entry(sentAt: .now, engine: engine, step: reply.step), session: opened)
        adopt(reply.slots)
        if let index = turns.indices.last {
            turns[index].steps.append(reply.step)
            if let table = reply.table { turns[index].tables.append(table) }
        }
    }

    /// Puts a finished answer on the page, unless the ledger locked or changed workspace meanwhile.
    private func keep(_ turn: Turn) {
        guard let state, state.session == opened, state.isReady, !state.isLocked else { return }
        let rendering = render(turn)
        let question = AssistantStep(title: "Your question", sent: turn.prompt)
        let answer = Workbook.ClaudeAnswer(text: rendering.text, tables: turn.tables, steps: [question] + turn.steps,
                                           removedFigure: rendering.removedFigure, problem: turn.problem, currency: currency)
        state.addWorkbookEntry(Workbook.Entry(id: turn.replaces ?? turn.id, question: turn.question, asked: turn.asked, answer: .claude(answer)),
                               to: page, replacing: turn.replaces)
    }
}
