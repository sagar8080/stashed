import Foundation
import FoundationModels
import FinanceIntelligence
import ClaudeForFoundationModels
import DeviceCheck
import Security

/// Inspect this process once, independently of settings or saved provider choices.
/// A locally re-signed copy can claim arbitrary entitlements. Require an Apple-issued
/// signature on the host app as well as the relevant value on the running task.
private struct ManagedAccess: Sendable {
    let privateCloudCompute: Bool
    let claudeClientID: String?

    static let current: Self = {
        let denied = Self(privateCloudCompute: false, claudeClientID: nil)
        #if os(macOS)
        guard Bundle.main.bundleIdentifier == "com.stashed.personal",
              let task = SecTaskCreateFromSelf(nil) else { return denied }

        let pcc = SecTaskCopyValueForEntitlement(task, "com.apple.developer.private-cloud-compute" as CFString, nil)
        let hasPCC = pcc.map { CFGetTypeID($0) == CFBooleanGetTypeID() && ($0 as? Bool) == true } ?? false
        let environment = SecTaskCopyValueForEntitlement(task,
            "com.apple.developer.devicecheck.appattest-environment" as CFString, nil) as? String
        let hasAppAttest = environment == "development" || environment == "production"
        guard hasPCC || hasAppAttest else { return denied }

        var code: SecCode?
        var requirement: SecRequirement?
        let host = #"anchor apple generic and identifier "com.stashed.personal" and info[CFBundleIdentifier] = "com.stashed.personal""#
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(host as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return denied }

        let clientID = (Bundle.main.object(forInfoDictionaryKey: "StashedClaudeClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self(privateCloudCompute: hasPCC, claudeClientID: hasAppAttest ? clientID : nil)
        #else
        // This capability check relies on public macOS code-signing APIs.
        return denied
        #endif
    }()
}

/// Optional cloud models. Merchant categorization accepts only the privacy
/// gate's request and runs without tools. Conversations can request local
/// calculations through the reporting gate. Exact figures stay on the Mac.
public enum CloudEngines {
    public enum Status: Equatable, Sendable {
        case available
        /// Why the engine can't be used on this Mac, in a sentence.
        case unavailable(String)
    }

    // MARK: Apple Private Cloud Compute

    /// Safe for a settings picker before consent. Constructing the model can
    /// initiate authentication, and availability alone cannot prove entitlement.
    public static var privateCloudComputeEntitled: Bool { ManagedAccess.current.privateCloudCompute }

    private static let pcc: PrivateCloudComputeLanguageModel? =
        privateCloudComputeEntitled ? PrivateCloudComputeLanguageModel() : nil

    /// After opt-in, check current device readiness and the user's remaining quota.
    public static var privateCloudComputeStatus: Status {
        guard let pcc else { return .unavailable("This build doesn’t have access to Apple Private Cloud Compute.") }
        switch pcc.availability {
        case .available:
            return pcc.quotaUsage.isLimitReached ? .unavailable("The daily Private Cloud Compute limit has been reached.") : .available
        case .unavailable(.deviceNotEligible): return .unavailable("This Mac can’t use Private Cloud Compute.")
        case .unavailable(.systemNotReady): return .unavailable("Private Cloud Compute isn’t ready. Check that Apple Intelligence is on.")
        case .unavailable: return .unavailable("Private Cloud Compute is unavailable right now.")
        }
    }

    private static var availablePCC: PrivateCloudComputeLanguageModel? {
        privateCloudComputeStatus == .available ? pcc : nil
    }

    public static func privateCloudCompute() -> (any MerchantCategorizing)? {
        guard let model = availablePCC else { return nil }
        return FoundationModelsCategorizer(model: model, engine: .privateCloudCompute, batchSize: 40)
    }

    public static func privateCloudComputeQuestions() -> (any QuestionReader)? {
        guard let model = availablePCC else { return nil }
        return FoundationModelsQuestionReader(model: model, engine: .privateCloudCompute)
    }

    public static func privateCloudComputeCharges() -> (any ChargeExplaining)? {
        guard let model = availablePCC else { return nil }
        return FoundationModelsChargeExplainer(model: model, engine: .privateCloudCompute, batchSize: 30)
    }

    public static func privateCloudComputeAssistant() -> (any AssistantEngine)? {
        guard let model = availablePCC else { return nil }
        return FoundationModelsAssistant(model: model, engine: .privateCloudCompute)
    }

    // MARK: Claude

    /// Local checks only. The public client ID must be the integration in this
    /// signed build. Anthropic verifies its registration during authentication.
    public static func claudeStatus(clientID: String) -> Status {
        guard isClientID(clientID) else {
            return .unavailable("Claude needs an app integration from the Claude Console before it can be used.")
        }
        guard ManagedAccess.current.claudeClientID == clientID else {
            return .unavailable("This build isn’t signed for the Claude integration with App Attest.")
        }
        guard DCAppAttestService.shared.isSupported else {
            return .unavailable("App Attest isn’t available on this Mac.")
        }
        return .available
    }

    /// This is the only Claude configuration for managed access. All external
    /// server tools stay disabled, including search, web fetch and code execution.
    private static func attestedClaude(clientID: String) -> ClaudeLanguageModel? {
        guard claudeStatus(clientID: clientID) == .available else { return nil }
        return ClaudeLanguageModel(name: .opus5_5, auth: .appAttest(clientID: clientID), fixedEffort: .low,
                                   serverTools: [], timeout: 60)
    }

    public static func claude(clientID: String) -> (any MerchantCategorizing)? {
        guard let model = attestedClaude(clientID: clientID) else { return nil }
        return FoundationModelsCategorizer(model: model, engine: .claude, batchSize: 60)
    }

    public static func claudeCharges(clientID: String) -> (any ChargeExplaining)? {
        guard let model = attestedClaude(clientID: clientID) else { return nil }
        return FoundationModelsChargeExplainer(model: model, engine: .claude, batchSize: 40)
    }

    public static func claudeQuestions(clientID: String) -> (any QuestionReader)? {
        guard let model = attestedClaude(clientID: clientID) else { return nil }
        return FoundationModelsQuestionReader(model: model, engine: .claude)
    }

    public static func claudeAssistant(clientID: String) -> (any AssistantEngine)? {
        guard let model = attestedClaude(clientID: clientID) else { return nil }
        return FoundationModelsAssistant(model: model, engine: .claude)
    }

    /// Authenticate only after the person opts in. No prompt or ledger data is
    /// needed to check registration. Keep provider diagnostics out of the UI.
    public static func prepareClaude(clientID: String) async throws {
        try Task.checkCancellation()
        guard let model = attestedClaude(clientID: clientID) else { throw CloudEngineError.notConfigured }
        do {
            try await model.authenticateIfNeeded()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw CloudEngineError.authenticationFailed
        }
        try Task.checkCancellation()
    }

    static func isClientID(_ value: String) -> Bool {
        value.hasPrefix("clid_") && (6...256).contains(value.utf8.count) &&
            value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
}

public enum CloudEngineError: LocalizedError, Equatable, Sendable {
    case notConfigured, authenticationFailed

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Claude isn’t set up in this build of Stashed."
        case .authenticationFailed: "Claude couldn’t verify this copy of Stashed. Check your connection and try again."
        }
    }
}
