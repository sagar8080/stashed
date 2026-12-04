import Foundation
import FoundationModels
import FinanceCore
import FinanceCloud
import FinanceIntelligence

/// An Ask Stashed question on its way to an engine. A cloud request is shown in full first.
struct PendingQuestion: Identifiable {
    let id = UUID()
    let engine: Engine
    /// Exactly what is sent.
    let request: QuestionRequest
    /// Each account label in the request, mapped back to the account. Kept on the Mac.
    let accounts: [String: String]
}

extension AppState {
    /// The engine that reads questions, in the same order as categorizing: the person's model on
    /// a 24 GB Mac, the cloud provider they turned on on a smaller one, then Apple's on-device
    /// model. Nil means the field searches for the words typed.
    var questionReader: (any QuestionReader)? {
        #if DEBUG
        if let testQuestionReader { return testQuestionReader }
        #endif
        if hardwareTier == .local, let model = models.selected { return LocalQuestionReader(model: model, helper: models.helper) }
        if hardwareTier == .cloud, let provider = intelligence.cloudProvider {
            switch provider {
            case .privateCloudCompute: if let reader = CloudEngines.privateCloudComputeQuestions() { return reader }
            case .claude: if let reader = CloudEngines.claudeQuestions(clientID: Self.claudeClientID) { return reader }
            }
        }
        if intelligence.useOnDeviceModel, SystemLanguageModel.default.isAvailable {
            return FoundationModelsQuestionReader(model: SystemLanguageModel.default, engine: .appleOnDevice)
        }
        return nil
    }

    /// Builds what the engine would receive: the question, today's date, category names and
    /// account labels. When it leaves the Mac the question is scrubbed and accounts go as
    /// aliases such as "Account 2 (credit card)".
    func prepareQuestion(_ text: String) -> PendingQuestion? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isReady, !isLocked, !text.isEmpty, let reader = questionReader else { return nil }
        let cloud = reader.engine.isCloud
        var labels: [String: String] = [:]
        for (index, account) in snapshot.accounts.filter({ $0.currency.uppercased() == currency }).enumerated() {
            var label = cloud ? "Account \(index + 1) (\(Self.kindName(account.kind)))" : account.name
            if labels[label] != nil { label += " (\(index + 1))" }
            labels[label] = account.id
        }
        let today = reference.formatted(.iso8601.year().month().day())
        let request = QuestionRequest(question: cloud ? QuestionScrubber.scrub(text) : text, today: today,
                                      categories: categoryNames.filter { SpendingCategory.key($0) != "uncategorized" },
                                      accounts: labels.keys.sorted())
        return PendingQuestion(engine: reader.engine, request: request, accounts: labels)
    }

    /// Asks the engine to read a prepared question, then checks the reading in code. A cloud
    /// request is written to the "Sent to the cloud" log first; if the log can't be saved, it
    /// isn't sent.
    func read(_ pending: PendingQuestion) async throws -> LedgerQuestion {
        guard let reader = questionReader, reader.engine == pending.engine else { throw ModelHelperError.stopped }
        let opened = session
        if pending.engine.isCloud {
            try recordCloud(CloudLog.Entry(sentAt: .now, engine: pending.engine, question: pending.request), session: opened)
        }
        let reading = try await reader.read(pending.request)
        guard session == opened, isReady, !isLocked else { throw CancellationError() }
        var question = LedgerQuestion(reading: reading, categories: categoryNames, accounts: pending.accounts)
        question.keepNamedCategories(from: pending.request.question)
        // A date the person named ("last month", "since September") is worked out in code, not by the model.
        if let dates = QuestionDates.resolve(pending.request.question, today: reference) {
            question.start = dates.start
            question.end = dates.end
        }
        return question
    }

    /// The answer, worked out in code over the ledger in the current currency.
    func answer(_ question: LedgerQuestion) -> LedgerAnswer {
        LedgerAnswering.answer(question, in: snapshot, currency: currency)
    }

    static func kindName(_ kind: AccountKind) -> String {
        switch kind {
        case .checking: "checking"
        case .savings: "savings"
        case .credit: "credit card"
        case .investment: "investment"
        case .loan: "loan"
        case .other: "other"
        }
    }
}
