import FinanceCore
import FinanceIntelligence
import Foundation
import Synchronization
@testable import Stashed

/// The Review screen and learning from corrections, against the real encrypted ledger:
/// a rule offered after one correction, suggestions learned from the person's own choices,
/// undo, decisions that survive locking, and nothing learned left in memory after a lock.
@MainActor func checkReview(state: AppState, relock: () async -> Void) async throws {
    try check(state.personalReady, "Could not open the personal workspace for review")
    let day = Date()
    let card = FinancialAccount(id: "review-card", name: "Review card", institution: "Fixture bank",
                                kind: .credit, currency: "USD", balance: -60, asOf: day)
    func row(_ id: String, _ merchant: String, _ amount: Decimal, _ category: String) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: card.id, date: day, merchant: merchant, amount: amount, category: category)
    }
    let rows = [
        row("review-bb-1", "SQ *BLUE BOTTLE COFFEE #0423 OAKLAND CA", -6, "Uncategorized"),
        row("review-bb-2", "BLUE BOTTLE COFFEE 0912 SAN FRANCISCO CA", -5, "Uncategorized"),
        row("review-bb-3", "TST* BLUE BOTTLE COFFEE BERKELEY CA", -7, "Uncategorized"),
        row("review-philz", "PHILZ COFFEE 12", -6, "Dining"),
        row("review-zzq", "ZZQ HOLDINGS 55821", -6, "Uncategorized"),
        row("review-qxv", "QXV SUPPLY 4417", -45, "Uncategorized"),
        row("review-zelle", "ZELLE PAYMENT TO JOHN SMITH CONF# 8823JD", -50, "Uncategorized"),
        // The same charge twice on one day, and a monthly charge, for "Watch for problems" and recurring review.
        row("review-dup-1", "FIXTURE OUTFITTERS 00012345", -54.2, "Shopping"),
        row("review-dup-2", "FIXTURE OUTFITTERS 00012345", -54.2, "Shopping"),
    ] + (0...2).map { months in
        LedgerTransaction(id: "review-stream-\(months)", accountID: card.id,
                          date: Calendar.current.date(byAdding: .month, value: -months, to: day)!,
                          merchant: "FIXTURE STREAMING", amount: -12.99, category: "Subscriptions")
    }
    let imported = await state.importData(origin: ImportSource(.statement, label: "review.csv")) {
        LedgerSnapshot(accounts: [card], transactions: rows)
    }
    try check(imported, "The review fixture did not import")
    let batch = try state.imports.first { $0.source.label == "review.csv" }.unwrapped("The review import was not recorded")
    func group(_ merchant: String) -> ReviewGroup? { state.reviewGroups.first { $0.merchant == merchant } }
    func shown(_ id: String) -> LedgerTransaction? { state.snapshot.transactions.first { $0.id == id } }

    // Three descriptors, one merchant, with a guess from a similar merchant the person already has.
    let coffee = try group("Blue Bottle Coffee").unwrapped("Blue Bottle Coffee was not grouped for review")
    try check(coffee.rows.count == 3, "The three Blue Bottle descriptors were not grouped together")
    try check(coffee.suggestion?.category == "Dining" && coffee.suggestion?.basis == .similarMerchants,
              "No suggestion from the similar merchant")
    try check(state.reviewCount == state.reviewGroups.count + state.suggestedTransfers.count + state.possibleProblems.count +
              state.recurringToReview.count, "The review count is wrong")

    // Correcting one transaction offers a rule for that merchant, and only that merchant.
    let first = try shown("review-bb-1").unwrapped("Missing a Blue Bottle row")
    try check(state.setCategory("Coffee", for: first), "Could not recategorize a row")
    let offer = try state.ruleOffer(for: first, category: "Coffee").unwrapped("No rule was offered after a correction")
    try check(offer.merchant == "Blue Bottle Coffee" && offer.changes == 2, "The rule offer counted the wrong rows")
    try check(state.acceptRuleOffer(offer), "Could not accept the rule")
    try check(["review-bb-2", "review-bb-3"].allSatisfy { shown($0)?.category == "Coffee" }, "The rule did not move the other rows")
    try check(group("Blue Bottle Coffee") == nil, "A categorized merchant is still waiting for review")
    try check(state.ruleOffer(for: first, category: "Coffee") == nil, "A rule was offered again for what a rule already does")

    // What the person chose becomes the strongest evidence.
    let learned = state.categorizer.guesses(merchant: "SQ *BLUE BOTTLE COFFEE #9 PORTLAND OR", amount: -6)
    try check(learned.first?.category == "Coffee" && learned.first?.basis == .sameMerchant &&
              learned.first?.reason == "You put Blue Bottle Coffee in Coffee 3 times.", "The categorizer did not learn the correction")

    // Accepting a group, then undoing it, leaves the ledger as it was.
    let zzq = try group("Zzq Holdings").unwrapped("The unknown merchant was not grouped")
    try check(zzq.suggestion == nil, "Stashed guessed without evidence")
    let rulesBefore = state.overlay.rules
    let categorized = try state.categorize(zzq, as: "Other").unwrapped("Could not categorize a group")
    try check(shown("review-zzq")?.category == "Other" && group("Zzq Holdings") == nil, "Categorizing did not apply")
    state.undo(categorized)
    let restored = try shown("review-zzq").unwrapped("Missing the unknown row")
    let restoredEdit = state.edit(for: restored)
    try check(restored.category == "Uncategorized" && state.overlay.rules == rulesBefore && restoredEdit.category == nil,
              "Undo left changes behind")

    // Leaving a merchant uncategorized is a decision saved in the encrypted ledger.
    let regrouped = try group("Zzq Holdings").unwrapped("Undo did not bring the group back")
    let dismissed = try state.dismiss(regrouped).unwrapped("Could not leave a merchant uncategorized")
    try check(group("Zzq Holdings") == nil, "A dismissed merchant is still listed")
    await relock()
    try check(state.personalReady && group("Zzq Holdings") == nil && state.reviewDecisions.dismissed.contains(regrouped.id),
              "The review decision did not survive locking")
    state.undo(dismissed)
    try check(group("Zzq Holdings") != nil, "Undoing the dismissal did not bring the merchant back")

    // A model is asked only about merchants history can't place, through the privacy gate,
    // and only once. Its answers are suggestions, labelled with the engine, saved in the ledger.
    try check(state.intelligence.cloudProvider == nil, "Cloud help was on by default")
    let onMac = RecordingEngine(engine: .local(name: "Fixture model"))
    state.testEngine = onMac
    defer { state.testEngine = nil }
    try check(Set(state.groupsForModel.map(\.merchant)) == ["Zzq Holdings", "Qxv Supply", "Zelle Payment To John Smith"],
              "The model was offered merchants history already places")
    await state.suggestCategories(for: state.groupsForModel)
    let sent = onMac.requests.withLock { $0 }
    try check(sent.count == 1 && Set(sent[0].items.map(\.merchant)) == ["Zzq Holdings", "Qxv Supply"],
              "The engine received something other than the cleaned merchants, or a payment to a person")
    try check(sent[0].items.first { $0.merchant == "Zzq Holdings" }?.band == .under10, "The amount band was wrong")
    try check(!sent[0].categories.contains { ["Income", "Transfer", "Uncategorized"].contains($0) } && sent[0].categories.contains("Dining"),
              "A model was offered income, transfers or Uncategorized as answers")
    try check(!sent[0].preview.contains("55821") && !sent[0].preview.contains("review-") && !sent[0].preview.contains("Review card") &&
              !sent[0].preview.localizedCaseInsensitiveContains("smith"),
              "A descriptor's digits, a transaction ID, an account name or a person's name reached the engine")
    let suggested = try group("Zzq Holdings").flatMap(\.suggestion).unwrapped("The model's answer was not shown")
    try check(suggested.category == "Other" && suggested.basis == .model(.local(name: "Fixture model")) && !suggested.isConfident,
              "The model's suggestion was not labelled with its engine")
    try check(shown("review-zzq")?.category == "Uncategorized", "A model's answer changed the ledger")
    try check(state.groupsForModel.isEmpty, "A merchant would be offered to a model twice")
    try check(state.cloudLog.entries.isEmpty, "A request to a model on the Mac was logged as sent to the cloud")
    await relock()
    try check(state.modelSuggestions.answers[MerchantName.key("ZZQ HOLDINGS 55821")]?.category == "Other",
              "The model's answer was not saved in the encrypted ledger")
    state.clearModelSuggestions()

    // A cloud request is never sent without being shown first, and is logged before it leaves.
    let cloud = RecordingEngine(engine: .claude) { request in
        await MainActor.run { state.cloudLog.entries.first?.request == request }
    }
    state.testEngine = cloud
    await state.suggestCategories(for: state.groupsForModel)
    try check(cloud.requests.withLock { $0.isEmpty }, "A cloud request was sent without the person seeing it")
    let pending = try state.prepareSuggestions(for: state.groupsForModel).unwrapped("No cloud request was prepared")
    try check(pending.prepared.withheld.map(\.reason) == [.personToPerson], "A payment to a person was not held back from the cloud")
    let keep = try pending.prepared.request.items.first { $0.merchant == "Qxv Supply" }.unwrapped("Missing a merchant in the preview")
    await state.send(pending, keepingOnMac: [keep.key])
    let cloudSent = cloud.requests.withLock { $0 }
    try check(cloudSent.count == 1 && cloudSent[0].items.map(\.merchant) == ["Zzq Holdings"], "A merchant the person kept back was sent")
    try check(cloud.loggedFirst.withLock { $0 } == [true], "The request left before it was written to the log")
    try check(state.intelligence.neverSend[MerchantName.key("QXV SUPPLY 4417")] == "Qxv Supply", "Keeping a merchant back didn't add it to Never send")
    await relock()
    try check(state.cloudLog.entries.compactMap(\.request) == cloudSent && state.intelligence.neverSend.count == 1,
              "The cloud log or the Never send list was not saved in the encrypted ledger")
    state.clearCloudLog()
    state.updateIntelligence { $0.neverSend = [:] }
    state.clearModelSuggestions()

    // A possible duplicate reaches Review. "Not a problem" is saved in the ledger and can be undone.
    let duplicate = try state.possibleProblems.first { problem in
        problem.kind == .duplicate && problem.evidence.contains { $0.id == "review-dup-1" }
    }.unwrapped("The duplicate charge was not found")
    try check(duplicate.title == "Possible duplicate charge" && !duplicate.detail.localizedCaseInsensitiveContains("fraud"),
              "A problem was worded as more than possible")
    let setAside = try state.setAside(duplicate).unwrapped("Could not mark a problem as not a problem")
    await relock()
    try check(state.reviewDecisions.notProblems.contains(duplicate.id) && !state.possibleProblems.contains { $0.id == duplicate.id },
              "A problem set aside came back after locking")
    state.undo(setAside)
    try check(state.possibleProblems.contains { $0.id == duplicate.id }, "Undo did not bring the problem back")

    // A new recurring charge waits in Review. Setting it aside hides it from Recurring; confirming keeps it.
    let series = try state.recurringToReview.first { $0.merchantKey == MerchantName.key("FIXTURE STREAMING") }
        .unwrapped("The monthly charge was not offered for review")
    let notRecurring = try state.setAside(series).unwrapped("Could not set a recurring charge aside")
    try check(!state.recurring(asOf: .now).contains { $0.id == series.id } && !state.recurringToReview.contains { $0.id == series.id },
              "A charge set aside still shows in Recurring or Review")
    state.undo(notRecurring)
    let confirmed = try state.confirm([series]).unwrapped("Could not confirm a recurring charge")
    try check(!state.recurringToReview.contains { $0.id == series.id } && state.recurring(asOf: .now).contains { $0.id == series.id },
              "A confirmed charge is still waiting, or left Recurring")
    state.undo(confirmed)
    try check(state.recurringToReview.contains { $0.id == series.id }, "Undoing a confirmation did not bring the charge back")

    // Ask Stashed on the cloud: the question is scrubbed, accounts go as aliases, the request is
    // logged before it leaves, and the reading is checked in code before code answers it.
    let reader = RecordingReader(engine: .claude) { request in
        await MainActor.run { state.cloudLog.entries.first?.question == request }
    }
    state.testQuestionReader = reader
    defer { state.testQuestionReader = nil }
    let asked = try state.prepareQuestion("How much did I pay John Smith on card 4111 1111 1111 1111 for coffee since 2026?")
        .unwrapped("No question was prepared")
    try check(!asked.request.preview.localizedCaseInsensitiveContains("smith") && !asked.request.preview.contains("4111") &&
              !asked.request.preview.contains("Review card") && asked.request.accounts.allSatisfy { $0.hasPrefix("Account ") } &&
              asked.request.question.contains("2026"),
              "A name, a card number or an account name reached the cloud, or the year was lost")
    let read = try await state.read(asked)
    try check(reader.loggedFirst.withLock { $0 } == [true], "The question left before it was written to the log")
    try check(read.intent == .spending && read.categories == ["Dining"] && read.merchantWords == ["coffee"] &&
              Set(read.accountIDs) == Set(asked.accounts.values) && read.accountIDs.contains(card.id),
              "The reading was not checked against the person's categories and accounts")
    let answer = state.answer(read)
    try check(answer.rows.contains { $0.id == "review-philz" } && answer.sentence.hasPrefix("You spent"),
              "The answer was not worked out from the ledger")
    state.clearCloudLog()

    // Claude in Ask Stashed: the question and each tool's reply are logged before they leave,
    // no reply names a merchant or an account or holds an exact amount, and code writes the
    // exact figures and names into the answer.
    let scripted = ScriptedAssistant(state: state, lockMidway: false)
    state.testAssistant = scripted
    defer { state.testAssistant = nil }
    let page = try state.addWorkbookPage().unwrapped("No workbook page was added")
    let chat = try state.startAssistantChat(page: page).unwrapped("No conversation with Claude started")
    let typed = "Why did I spend more at Philz Coffee? Ask John Smith, card 4111 1111 1111 1111"
    let prompt = await chat.prompt(for: typed)
    try check(!prompt.localizedCaseInsensitiveContains("smith") && !prompt.contains("4111") && !prompt.contains("Review card") &&
              prompt.contains("(credit card)") && prompt.contains("Philz"),
              "The question to Claude kept a name, a card number or an account name, or lost the merchant")
    chat.send(typed, prompt: prompt)
    try await waitForChat("Claude's answer never finished") { !chat.isWriting }
    let turn = try chat.turns.first.unwrapped("The question wasn't kept")
    try check(turn.problem == nil && turn.steps.count == 2, "The conversation failed: \(turn.problem ?? "") (\(turn.steps.count) replies)")
    let sentSteps = state.cloudLog.entries.compactMap(\.step)
    try check(sentSteps.count == 3 && sentSteps.last?.sent == prompt, "The conversation wasn't logged in full")
    try check(scripted.loggedFirst.withLock { $0 } == [true, true, true], "A message left before it was written to the log")
    let replies = sentSteps.dropLast().map(\.sent).joined(separator: "\n")
    for secret in ["philz", "blue bottle", "review card", "fixture", "54.2", "-6", "zelle"] {
        try check(!replies.localizedCaseInsensitiveContains(secret), "A tool's reply to Claude contained “\(secret)”: \(replies)")
    }
    let rendering = chat.render(turn)
    try check(rendering.text.contains("Philz") && rendering.text.contains(Decimal(6).formatted(.currency(code: "USD"))) &&
              !rendering.removedFigure && rendering.figures.count == 1,
              "The answer didn't get the exact figure and name back: \(rendering.text)")
    let kept = try state.workbook.page(page).flatMap(\.entries.first).unwrapped("The answer wasn't kept on its page")
    guard case .claude(let keptAnswer) = kept.answer else { throw Failure("The answer was kept as a search") }
    try check(kept.question == typed && keptAnswer.text == rendering.text && keptAnswer.steps.map(\.sent) == [prompt] + turn.steps.map(\.sent) &&
              keptAnswer.tables.contains { $0.rows.contains { $0.contains(.money(6)) } } && state.workbook.page(page)?.title != Workbook.untitled,
              "The kept answer lost its text, what was sent, or its exact working")
    state.removeWorkbookPage(page)
    state.clearCloudLog()

    // Nothing learned stays in memory once the ledger locks, and a conversation still going
    // when it locks sends nothing more.
    let locking = ScriptedAssistant(state: state, lockMidway: true)
    state.testAssistant = locking
    let latePage = try state.addWorkbookPage().unwrapped("No second workbook page was added")
    let lateChat = try state.startAssistantChat(page: latePage).unwrapped("No second conversation started")
    lateChat.send("And last month?", prompt: await lateChat.prompt(for: "And last month?"))
    try await waitForChat("The conversation kept going after the lock") { !lateChat.isWriting }
    try check(state.isLocked && locking.refusedAfterLock.withLock { $0 } == true && lateChat.turns.first?.problem != nil,
              "A tool's reply was sent after the ledger locked")
    try check(state.watched == nil && state.workbook == Workbook() && state.assistantChats.isEmpty,
              "Findings, the workbook or a conversation outlived the lock")
    try check(state.learned == nil && state.reviewDecisions == ReviewDecisions() && state.reviewCount == 0 &&
              state.modelSuggestions == ModelSuggestionCache() && state.intelligence == IntelligenceSettings() &&
              state.cloudLog == CloudLog(),
              "Learned state outlived the lock")
    await relock()

    let summary = try await state.undoImport(batch.id).unwrapped("Could not undo the review import")
    try check(summary.removedTransactions == rows.count, "Undoing the review import left rows behind")
    try check(state.saveRules([]), "Could not clear the review rules")
}

/// Answers "Other" with medium confidence for every merchant, and keeps what it was sent.
private final class RecordingEngine: MerchantCategorizing {
    let engine: Engine
    let batchSize = 10
    let requests = Mutex<[CategorizationRequest]>([])
    /// Whether each request was already in the cloud log when it arrived.
    let loggedFirst = Mutex<[Bool]>([])
    private let wasLogged: (@Sendable (CategorizationRequest) async -> Bool)?

    init(engine: Engine, wasLogged: (@Sendable (CategorizationRequest) async -> Bool)? = nil) {
        self.engine = engine
        self.wasLogged = wasLogged
    }

    func answers(for request: CategorizationRequest) async throws -> [ModelAnswer] {
        requests.withLock { $0.append(request) }
        if let wasLogged {
            let logged = await wasLogged(request)
            loggedFirst.withLock { $0.append(logged) }
        }
        return request.items.map { ModelAnswer(key: $0.key, category: "Other", confidence: .medium) }
    }
}

/// Reads every question the same way, and keeps what it was sent.
private final class RecordingReader: QuestionReader {
    let engine: Engine
    let requests = Mutex<[QuestionRequest]>([])
    let loggedFirst = Mutex<[Bool]>([])
    private let wasLogged: @Sendable (QuestionRequest) async -> Bool

    init(engine: Engine, wasLogged: @escaping @Sendable (QuestionRequest) async -> Bool) {
        self.engine = engine
        self.wasLogged = wasLogged
    }

    func read(_ request: QuestionRequest) async throws -> QuestionReading {
        requests.withLock { $0.append(request) }
        let logged = await wasLogged(request)
        loggedFirst.withLock { $0.append(logged) }
        // An unknown category and account, which code must drop.
        return QuestionReading(intent: "spending", categories: ["Dining", "Bitcoin"], merchantWords: ["coffee"],
                               accounts: request.accounts + ["Offshore"], start: request.today)
    }
}

/// Stands in for Claude: finds the merchant the question names, asks for its total, and answers
/// with ids, as Claude is told to. Notes whether each message was in the log when it arrived.
private final class ScriptedAssistant: AssistantEngine {
    let engine = Engine.claude
    let state: AppState
    let lockMidway: Bool
    let loggedFirst = Mutex<[Bool]>([])
    let refusedAfterLock = Mutex<Bool?>(nil)

    init(state: AppState, lockMidway: Bool) {
        self.state = state
        self.lockMidway = lockMidway
    }

    func conversation(instructions: String, toolbox: AssistantToolbox) -> any AssistantConversation {
        ScriptedConversation(owner: self, toolbox: toolbox)
    }

    private func wasLogged(_ sent: String) async -> Bool {
        let state = state
        let logged = await MainActor.run { state.cloudLog.entries.first?.step?.sent == sent }
        loggedFirst.withLock { $0.append(logged) }
        return logged
    }

    func answer(_ prompt: String, toolbox: AssistantToolbox) async throws -> String {
        _ = await wasLogged(prompt)
        if lockMidway {
            let state = state
            await MainActor.run { state.lock() }
            do {
                _ = try await toolbox.totals(AssistantFilter(), by: .category)
                refusedAfterLock.withLock { $0 = false }
                return ""
            } catch {
                refusedAfterLock.withLock { $0 = true }
                throw error
            }
        }
        let found = try await toolbox.findMerchants(["philz"])
        _ = await wasLogged(found)
        guard let merchant = found.firstMatch(of: /(M\d+) \(/)?.output.1 else { throw Failure("No merchant id in: \(found)") }
        let totals = try await toolbox.totals(AssistantFilter(merchants: [String(merchant)]), by: .none)
        _ = await wasLogged(totals)
        guard let figure = totals.firstMatch(of: /Total: ≈\S+ \[(F\d+)\]/)?.output.1 else { throw Failure("No total in: \(totals)") }
        return "You spent [\(figure)] at [\(merchant)] this month."
    }
}

private final class ScriptedConversation: AssistantConversation {
    let owner: ScriptedAssistant
    let toolbox: AssistantToolbox

    init(owner: ScriptedAssistant, toolbox: AssistantToolbox) {
        self.owner = owner
        self.toolbox = toolbox
    }

    func send(_ prompt: String) -> AsyncThrowingStream<String, any Error> {
        let owner = owner, toolbox = toolbox
        return AsyncThrowingStream { continuation in
            Task {
                do {
                    let text = try await owner.answer(prompt, toolbox: toolbox)
                    continuation.yield(String(text.prefix(text.count / 2)))
                    continuation.yield(text)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }
}

@MainActor private func waitForChat(_ message: String, until done: () -> Bool) async throws {
    for _ in 0..<500 {
        if done() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw Failure(message)
}

private extension Optional {
    func unwrapped(_ message: String) throws -> Wrapped {
        guard let self else { throw Failure(message) }
        return self
    }
}
