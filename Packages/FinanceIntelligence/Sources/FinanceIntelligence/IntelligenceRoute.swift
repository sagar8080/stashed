import Foundation

/// A capability decision only. No credentials, ledger access or network requests.
/// Memory limits apply to downloaded weights, never to the user's cloud choice.
public struct IntelligenceRoute: Equatable, Sendable {
    public let device: [Engine]
    public let reviewCloud: Engine?

    public init(hardware: HardwareTier, installed: Engine?, appleReady: Bool,
                appleEnabled: Bool, personalUnlocked: Bool, approvedCloud: Engine?) {
        var available = [Engine]()
        if hardware == .local, case .local(let name) = installed, !name.isEmpty {
            available.append(.local(name: name))
        }
        if appleReady && appleEnabled { available.append(.appleOnDevice) }
        device = available
        reviewCloud = personalUnlocked && approvedCloud?.isCloud == true ? approvedCloud : nil
    }

    /// A user action still needs a payload preview and approval for a cloud engine.
    public var review: Engine? { reviewCloud ?? device.first }

    /// No provider can receive an automatic request, including after a local error.
    public func automatic(enabled: Bool) -> [Engine] { enabled ? device : [] }
}

extension ModelCategorization {
    /// Try the next *local* engine only for merchants the first could not place.
    /// Preserve per-answer attribution and never treat an outage as an abstention.
    public static func runOnDevice(_ prepared: PrivacyGate.Prepared, engines: [any MerchantCategorizing],
                                   beforeBatch: @Sendable (Engine, CategorizationRequest) async throws -> Void)
        async throws -> (answers: [String: ModelSuggestion], unanswered: Set<String>) {
        var answers: [String: ModelSuggestion] = [:]
        var completed = false
        for engine in engines where !engine.engine.isCloud {
            try Task.checkCancellation()
            let answered = Set(prepared.merchantKeys.compactMap { key, merchant in answers[merchant] == nil ? nil : key })
            let remaining = prepared.excluding(answered)
            guard !remaining.request.items.isEmpty else { break }
            do {
                let next = try await run(remaining, with: engine) { batch in
                    try await beforeBatch(engine.engine, batch)
                }
                answers.merge(next) { first, _ in first }
                completed = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
            }
        }
        return (answers, completed ? Set(prepared.merchantKeys.values).subtracting(answers.keys) : [])
    }
}
