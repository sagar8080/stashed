import Foundation
import Observation
import FinanceCloud
import FinanceCore
import FinanceIntelligence
import FinanceServices

extension AppState {
    // Consent to categorize merchants never opts a person into answering questions.
    var answerProvider: IntelligenceSettings.CloudProvider? {
        guard personalReady, !intelligence.privacySettingsUnavailable else { return nil }
        let provider = intelligence.answerProvider ?? (intelligence.claudeAnswers ? .claude : nil)
        guard let provider, cloudModelsAllowed,
              cloudStatus(provider) == .available else { return nil }
        return provider
    }

    var localAssistant: any AssistantEngine {
        LocalLedgerAssistant(reader: intelligence.privacySettingsUnavailable ? nil : questionReader)
    }

    var assistantEngine: (any AssistantEngine)? {
        guard isReady, !isLocked else { return nil }
        #if DEBUG
        if let testAssistant { return testAssistant }
        #endif
        guard let provider = answerProvider else { return localAssistant }
        switch provider {
        case .claude: return CloudEngines.claudeAssistant(clientID: Self.claudeClientID)
        case .privateCloudCompute: return CloudEngines.privateCloudComputeAssistant()
        case .chatGPT:
            guard let plan = chatGPTSelection else { return nil }
            return CloudEngines.chatGPTAssistant(model: plan.model, accessToken: planToken(for: plan, use: .ask))
        }
    }

    /// Prepare the read-only tool data off the main actor. Reuse the same account
    /// order in the question scrubber and the book's local account lookup.
    func startAssistantChat(page: UUID, local: Bool = false) async -> AssistantChat? {
        guard isReady, !isLocked, let engine = local ? localAssistant : assistantEngine else { return nil }
        let rev = ledgerRevision, opened = session, unit = currency, settings = intelligence
        guard !engine.engine.isCloud || CurrencyPrecision.isValid(unit) else { return nil }
        let build = assistantBook(proposing: true)
        guard let book = try? await Self.background(build), isReady, !isLocked, session == opened, ledgerRevision == rev, unit == currency,
              settings == intelligence, !Task.isCancelled else { return nil }
        return AssistantChat(state: self, page: page, engine: engine, book: book, currency: unit, revision: rev)
    }

    /// The figures an assistant or a connected app can ask for, ready to be put together off the main actor.
    /// Only a conversation can propose a change.
    func assistantBook(proposing: Bool) -> @Sendable () throws -> AssistantBook {
        let ledger = snapshot, unit = currency, through = throughToday, rev = ledgerRevision
        let ignored = reviewDecisions.notBills
        let hidden = journal?.presented.hidden ?? [], invalid = journal?.invalidSources ?? []
        let cache = watched.flatMap { $0.revision == rev && $0.through == through ? $0.recurring : nil }
        let edits = overlay, raw = rawSnapshot, plans = preferences
        return {
            let accounts = ledger.accounts.filter { $0.currency.uppercased() == unit }
                .map { AssistantBook.Account(id: $0.id, name: $0.name, kind: Self.kindName($0.kind)) }
            let bills = cache ?? LedgerAnalytics(snapshot: ledger, currency: unit).recurring(asOf: through)
            return AssistantBook(snapshot: ledger, currency: unit, accounts: accounts, categories: edits.categoryNames(in: raw),
                                 recurring: bills.filter { !ignored.contains($0.id) }, today: through,
                                 hidden: hidden, invalidSources: invalid,
                                 proposals: !proposing ? nil : ProposalBook(presented: ledger, raw: raw, overlay: edits, budgets: plans.budgets, goals: plans.goals, currency: unit, today: through))
        }
    }

    func scrubbedAssistantQuestion(_ question: String) -> String? {
        guard personalReady, !intelligence.privacySettingsUnavailable, question.count <= 2_000 else { return nil }
        let privacy = HistoricalMerchantPrivacy.outbound(self)
        guard privacy.display(question) == question else { return nil }
        let accounts = snapshot.accounts.filter { $0.currency.uppercased() == currency }
        let aliases = Dictionary(uniqueKeysWithValues: accounts.enumerated().map { ("A\($0.offset + 1)", $0.element.id) })
        guard let text = Self.cloudQuestion(question, accounts: snapshot.accounts, aliases: aliases),
              !text.isEmpty, privacy.display(text) == text else { return nil }
        return text
    }
}

/// One conversation on a workbook page. Every message that leaves the Mac, the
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
        /// A change the assistant asked Stashed to show, already checked by code.
        var proposal: ProposalReading?
        /// The answer so far, with ids still in it.
        var text = ""
        var isWriting = true
        var problem: String?
    }

    let id = UUID()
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
    @ObservationIgnored private let plan: ChatGPTSelection?
    @ObservationIgnored private var conversation: (any AssistantConversation)?
    @ObservationIgnored private var pending: (question: String, prompt: String, scrubbed: String)?
    @ObservationIgnored private var ended = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var conversationID = UUID()
    @ObservationIgnored private var limit: Duration = .seconds(75)
    #if DEBUG
    func setTestDeadline(_ duration: Duration) { limit = duration }
    #endif

    // A completed reply and its in-flight view must never coexist in the transcript.
    var activeTurn: Turn? {
        guard isWriting, let last = turns.last, last.isWriting else { return nil }
        return last
    }

    init(state: AppState, page: UUID, engine assistant: any AssistantEngine, book: AssistantBook, currency: String, revision: UInt64) {
        self.state = state
        self.page = page
        self.revision = revision
        self.assistant = assistant
        self.engine = assistant.engine
        self.book = book
        self.currency = currency
        opened = state.session
        plan = assistant.engine == .openAI ? state.chatGPTSelection : nil
    }

    private var current: Bool {
        guard let state, !ended, state.session == opened, state.ledgerRevision == revision, state.currency == currency,
              state.isReady, !state.isLocked else { return false }
        if engine.isCloud {
            return state.personalReady && state.assistantEngine?.engine == engine &&
                (engine != .openAI || state.chatGPTSelection == plan)
        }
        return true
    }

    /// An approval covers one prompt on this conversation and ledger revision.
    func prompt(for question: String) async -> String {
        pending = nil
        guard current, !isWriting, let state, !question.isEmpty else { return "" }
        let input: String
        if engine.isCloud {
            guard question.count <= 2_000, HistoricalMerchantPrivacy.outbound(state).display(question) == question else { return "" }
            let masked = await book.maskPrivateLabels(in: question)
            guard current, let text = state.scrubbedAssistantQuestion(masked) else { return "" }
            input = text
        } else { input = question }
        let prompt = conversation == nil ? await book.opening(question: input) : await book.followUp(question: input)
        guard current, !isWriting, !Task.isCancelled else { return "" }
        pending = (question, prompt, input)
        return prompt
    }

    /// Bind the readable preview to the exact pending request, including redactions.
    func reviewQuestion(for prompt: String) -> String? {
        guard current, let pending, pending.prompt == prompt else { return nil }
        return pending.scrubbed.replacingOccurrences(of: "\"", with: "'")
    }

    @discardableResult
    func send(_ question: String, prompt: String, replacing entry: UUID? = nil) -> Bool {
        guard current, !isWriting, let pending, !prompt.isEmpty, pending.question == question, pending.prompt == prompt,
              !engine.isCloud || state?.scrubbedAssistantQuestion(question) != nil else { return false }
        self.pending = nil
        turns.append(Turn(question: question, replaces: entry, prompt: prompt))
        isWriting = true
        let index = turns.count - 1
        task = Task { await self.run(prompt, question: pending.scrubbed, turn: index) }
        // The budget covers all lookups, including time spent waiting for Keychain.
        // A cancelled provider need not cooperate for the UI to become usable.
        deadline = Task { [weak self, limit] in
            do { try await Task.sleep(for: limit) } catch { return }
            guard let self, self.activeTurn?.id == self.turns[index].id else { return }
            self.interrupt("This answer timed out. Try again or choose Answer on This Mac.")
        }
        return true
    }

    func stop() { interrupt("Stopped before the answer was ready.") }

    private func interrupt(_ reason: String) {
        guard activeTurn != nil else { return }
        task?.cancel()
        conversationID = UUID()
        conversation = nil
        let index = turns.count - 1
        turns[index].text = ""
        turns[index].problem = reason
        finish(index)
    }

    private func finish(_ index: Int) {
        guard turns[index].isWriting else { return }
        deadline?.cancel()
        deadline = nil
        turns[index].isWriting = false
        isWriting = false
        task = nil
        keep(turns[index])
    }

    func end() {
        ended = true
        pending = nil
        conversation = nil
        stop()
    }

    func render(_ turn: Turn) -> AssistantRendering {
        slots.render(turn.text, currency: currency, isComplete: !turn.isWriting)
    }

    private func run(_ prompt: String, question: String, turn index: Int) async {
        defer { finish(index) }
        do {
            try Task.checkCancellation()
            guard let state, current else { throw CancellationError() }
            await book.setQuestion(question)
            let slots = await book.currentSlots()
            try Task.checkCancellation()
            adopt(slots)
            try Task.checkCancellation()
            guard current else { throw CancellationError() }
            if engine.isCloud {
                do {
                    try state.recordCloud(CloudLog.Entry(sentAt: .now, engine: engine, step: AssistantStep(title: "Your question", sent: prompt)),
                                          session: opened)
                } catch is CancellationError { throw CancellationError() }
                catch { throw ChatGPTAnswerError.audit }
            }
            let conversation = conversation ?? assistant.conversation(instructions: AssistantInstructions.text, toolbox: toolbox())
            self.conversation = conversation
            for try await text in conversation.send(prompt) {
                try Task.checkCancellation()
                guard current else { throw CancellationError() }
                turns[index].text = text
            }
            try Task.checkCancellation()
            if render(turns[index]).text.isEmpty && turns[index].tables.isEmpty {
                turns[index].problem = "I couldn’t verify an answer from the available records."
            }
        } catch {
            guard turns[index].isWriting else { return }
            if current, engine == .openAI, error as? CloudMerchantError == .credentials {
                state?.chatGPTAccess.clear()
            }
            conversationID = UUID()
            conversation = nil
            turns[index].text = ""
            turns[index].problem = error is CancellationError || Task.isCancelled ? "Stopped before the answer was ready." :
                (engine.isCloud ? AppState.cloudProblem(error, engine: engine) :
                 "I couldn’t verify an answer from the available records.")
        }
    }

    private func toolbox() -> AssistantToolbox {
        AssistantToolbox(book: book) { [weak self, conversationID] reply in
            guard let self else { throw CancellationError() }
            try await self.record(reply, from: conversationID)
        }
    }

    /// Ids only accumulate, so the set that knows more is the newer one.
    private func adopt(_ next: AssistantSlots) {
        let known = { (slots: AssistantSlots) in slots.facts.count + slots.merchants.count + slots.categories.count }
        if known(next) >= known(slots) { slots = next }
    }

    /// Logs a tool's reply before the model gets it. Throwing stops the conversation.
    private func record(_ reply: AssistantReply, from source: UUID) throws {
        guard source == conversationID else { throw CancellationError() }
        guard let state, current, isWriting, !Task.isCancelled, task?.isCancelled == false else { throw CancellationError() }
        if engine.isCloud {
            try state.recordCloud(CloudLog.Entry(sentAt: .now, engine: engine, step: reply.step), session: opened)
        }
        adopt(reply.slots)
        if let index = turns.indices.last {
            turns[index].steps.append(reply.step)
            if let table = reply.table { turns[index].tables.append(table) }
            if let proposal = reply.proposal { turns[index].proposal = proposal }
        }
    }

    /// Puts a finished answer on the page, unless the ledger locked or changed workspace meanwhile.
    private func keep(_ turn: Turn) {
        guard let state, current else { return }
        if let proposal = turn.proposal {
            let id = turn.replaces ?? turn.id, steps = engine.isCloud ? [AssistantStep(title: "Your question", sent: turn.prompt)] + turn.steps : []
            if state.addProposal(proposal, question: turn.question, to: page, entry: id, asked: turn.asked, engine: engine, steps: steps, replacing: turn.replaces) { return }
        }
        let rendering = render(turn)
        let question = AssistantStep(title: "Your question", sent: turn.prompt)
        let answer = Workbook.ClaudeAnswer(text: rendering.text, tables: turn.tables, steps: engine.isCloud ? [question] + turn.steps : [],
                                           removedFigure: rendering.removedFigure, problem: turn.problem, currency: currency, engine: engine,
                                           snapshot: state.answerSnapshot,
                                           bankUpdate: ((state.plaid?.banks.compactMap(\.lastSync) ?? []) + [state.preferences.lastSync].compactMap { $0 }).max())
        state.addWorkbookEntry(Workbook.Entry(id: turn.replaces ?? turn.id, question: turn.question, asked: turn.asked, answer: .claude(answer)),
                               to: page, replacing: turn.replaces)
    }
}
