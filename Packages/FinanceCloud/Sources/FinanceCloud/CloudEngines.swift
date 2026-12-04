import Foundation
import FoundationModels
import FinanceIntelligence
import ClaudeForFoundationModels

/// The two cloud engines a Mac with less than 24 GB can use, once the person turns cloud help on.
/// Both receive only a `CategorizationRequest` from the privacy gate, through a session with no
/// tools, and both can only fill the typed answer.
public enum CloudEngines {
    public enum Status: Equatable, Sendable {
        case available
        /// Why the engine can't be used on this Mac, in a sentence.
        case unavailable(String)
    }

    // MARK: Apple Private Cloud Compute

    /// Apple's server model. The OS authenticates through the person's Apple Account; the app
    /// holds no credential. Apple says prompts are not stored, and the servers can be inspected.
    public static func privateCloudCompute() -> (any MerchantCategorizing)? {
        let model = PrivateCloudComputeLanguageModel()
        guard model.isAvailable else { return nil }
        return FoundationModelsCategorizer(model: model, engine: .privateCloudCompute, batchSize: 40)
    }

    /// Reads Ask Stashed questions, after `QuestionScrubber` and with accounts as aliases.
    public static func privateCloudComputeQuestions() -> (any QuestionReader)? {
        let model = PrivateCloudComputeLanguageModel()
        guard model.isAvailable else { return nil }
        return FoundationModelsQuestionReader(model: model, engine: .privateCloudCompute)
    }

    public static var privateCloudComputeStatus: Status {
        switch PrivateCloudComputeLanguageModel().availability {
        case .available: .available
        case .unavailable(.deviceNotEligible): .unavailable("This Mac can’t use Private Cloud Compute.")
        case .unavailable(.systemNotReady): .unavailable("Private Cloud Compute isn’t ready. Check that Apple Intelligence is on.")
        case .unavailable: .unavailable("Private Cloud Compute is unavailable right now.")
        }
    }

    // MARK: Claude

    /// Claude, from Anthropic, through App Attest: each install proves it's a genuine copy of
    /// Stashed, so the app ships no key and Stashed runs no server. Tokens identify the app,
    /// not the person. Anthropic's server tools (web search, web fetch, code execution) stay
    /// off, so the model can't reach anything; it only fills the typed answer.
    ///
    /// `clientID` is the app integration's public client ID from the Claude Console (`clid_…`).
    public static func claude(clientID: String) -> (any MerchantCategorizing)? {
        guard isClientID(clientID) else { return nil }
        // Low effort is enough to name a merchant's category, and keeps each request cheap.
        let model = ClaudeLanguageModel(name: .opus5_5, auth: .appAttest(clientID: clientID), fixedEffort: .low,
                                        serverTools: [], timeout: 60)
        return FoundationModelsCategorizer(model: model, engine: .claude, batchSize: 60)
    }

    public static func claudeQuestions(clientID: String) -> (any QuestionReader)? {
        guard isClientID(clientID) else { return nil }
        let model = ClaudeLanguageModel(name: .opus5_5, auth: .appAttest(clientID: clientID), fixedEffort: .low,
                                        serverTools: [], timeout: 60)
        return FoundationModelsQuestionReader(model: model, engine: .claude)
    }

    /// Claude answering questions with Stashed's tools. Each tool runs on the Mac and replies
    /// with rounded totals by month, merchants and accounts as ids; no merchant name, date,
    /// exact amount or balance is ever in a reply. Server tools stay off.
    public static func claudeAssistant(clientID: String) -> (any AssistantEngine)? {
        guard isClientID(clientID) else { return nil }
        let model = ClaudeLanguageModel(name: .opus5_5, auth: .appAttest(clientID: clientID), fixedEffort: .low,
                                        serverTools: [], timeout: 60)
        return FoundationModelsAssistant(model: model, engine: .claude)
    }

    public static func claudeStatus(clientID: String) -> Status {
        isClientID(clientID) ? .available : .unavailable("Claude needs an app integration from the Claude Console before it can be used.")
    }

    /// Proves this install to Anthropic ahead of the first request, so a failure shows in
    /// Settings instead of in the middle of categorizing.
    public static func prepareClaude(clientID: String) async throws {
        guard isClientID(clientID) else { throw CloudEngineError.notConfigured }
        try await ClaudeLanguageModel(name: .opus5_5, auth: .appAttest(clientID: clientID)).authenticateIfNeeded()
    }

    static func isClientID(_ value: String) -> Bool {
        value.hasPrefix("clid_") && value.count > 5 && value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }
}

public enum CloudEngineError: LocalizedError, Sendable {
    case notConfigured

    public var errorDescription: String? {
        "Claude isn’t set up in this build of Stashed."
    }
}
