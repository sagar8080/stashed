import Foundation
import FinanceCloud
import FinanceCore
import FinanceIntelligence
import FinanceStorage
import FoundationModels

/// How the person lets Stashed use models. Saved inside the encrypted ledger.
struct IntelligenceSettings: Codable, Equatable, Sendable {
    enum CloudProvider: String, Codable, CaseIterable, Identifiable, Sendable {
        case privateCloudCompute, claude
        var id: Self { self }
        var engine: Engine { self == .claude ? .claude : .privateCloudCompute }
    }

    /// Nil while cloud help is off, which is the default.
    var cloudProvider: CloudProvider?
    /// Merchants that never leave the Mac: `MerchantName.key` to the name the person saw.
    var neverSend: [String: String] = [:]
    /// Apple's model on this Mac. On unless the person turns it off.
    var useOnDeviceModel = true
    /// Claude answers Ask Stashed questions with tools that run on the Mac. Off until the
    /// person turns it on, on any Mac.
    var claudeAnswers = false
    /// Shows each question, exactly as it will be sent, before Claude gets it.
    var previewQuestions = true

    static let setting = "intelligence.settings.v1"

    init() {}

    /// Settings saved by an earlier version keep their values; new ones take their defaults.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        cloudProvider = try values.decodeIfPresent(CloudProvider.self, forKey: .cloudProvider)
        neverSend = try values.decodeIfPresent([String: String].self, forKey: .neverSend) ?? [:]
        useOnDeviceModel = try values.decodeIfPresent(Bool.self, forKey: .useOnDeviceModel) ?? true
        claudeAnswers = try values.decodeIfPresent(Bool.self, forKey: .claudeAnswers) ?? false
        previewQuestions = try values.decodeIfPresent(Bool.self, forKey: .previewQuestions) ?? true
    }

    static func load(from store: LedgerStore) throws -> IntelligenceSettings {
        guard let data = try store.setting(setting) else { return IntelligenceSettings() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? IntelligenceSettings()
    }
}

/// Model answers by merchant key, so each merchant is asked about at most once.
struct ModelSuggestionCache: Codable, Equatable, Sendable {
    var answers: [String: ModelSuggestion] = [:]
    /// Merchants a model was asked about and couldn't place.
    var unanswered: Set<String> = []

    func wasAsked(_ merchantKey: String) -> Bool { answers[merchantKey] != nil || unanswered.contains(merchantKey) }

    static let setting = "intelligence.suggestions.v1"

    static func load(from store: LedgerStore) throws -> ModelSuggestionCache {
        guard let data = try store.setting(setting) else { return ModelSuggestionCache() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? ModelSuggestionCache()
    }
}

/// Every payload sent to a cloud engine, written to the encrypted ledger before it leaves.
struct CloudLog: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        /// When it was sent. Kept on the Mac only; requests carry no time.
        let sentAt: Date
        let engine: Engine
        /// Exactly one of these: merchants to categorize, an Ask Stashed question, or one
        /// message in a conversation with Claude (a question or a tool's reply).
        var request: CategorizationRequest? = nil
        var question: QuestionRequest? = nil
        var step: AssistantStep? = nil

        var preview: String { request?.preview ?? question?.preview ?? step?.sent ?? "" }
        var summary: String {
            if let request { return request.items.count == 1 ? "1 merchant" : "\(request.items.count.formatted()) merchants" }
            return step?.title ?? "A question"
        }
    }

    /// Newest first, at most `limit`.
    var entries: [Entry] = []
    static let limit = 200
    static let setting = "intelligence.cloudLog.v1"

    static func load(from store: LedgerStore) throws -> CloudLog {
        guard let data = try store.setting(setting) else { return CloudLog() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? CloudLog()
    }
}

/// A cloud request the person is looking at before it is sent.
struct PendingCloudRequest: Identifiable {
    let id = UUID()
    let engine: Engine
    let prepared: PrivacyGate.Prepared
}

extension AppState {
    /// Which engines suit this Mac.
    var hardwareTier: HardwareTier { HardwareTier() }

    /// The public client ID of Stashed's app integration in the Claude Console, from the build.
    static var claudeClientID: String {
        (Bundle.main.object(forInfoDictionaryKey: "StashedClaudeClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Cloud providers this build and this Mac can use.
    func cloudStatus(_ provider: IntelligenceSettings.CloudProvider) -> CloudEngines.Status {
        switch provider {
        case .privateCloudCompute: CloudEngines.privateCloudComputeStatus
        case .claude: CloudEngines.claudeStatus(clientID: Self.claudeClientID)
        }
    }

    /// The engine that would answer now, or nil when only rules and history are available.
    ///
    /// - Macs with 24 GB or more use the open model the person picked, in the sealed helper.
    /// - Smaller Macs use the cloud provider the person turned on, through the privacy gate.
    /// - Any Mac falls back to Apple's on-device model, then to rules and history.
    var categorizingEngine: (any MerchantCategorizing)? {
        #if DEBUG
        if let testEngine { return testEngine }
        #endif
        if hardwareTier == .local, let local = models.categorizer { return local }
        if hardwareTier == .cloud, let provider = intelligence.cloudProvider {
            switch provider {
            case .privateCloudCompute: if let engine = CloudEngines.privateCloudCompute() { return engine }
            case .claude: if let engine = CloudEngines.claude(clientID: Self.claudeClientID) { return engine }
            }
        }
        if intelligence.useOnDeviceModel, SystemLanguageModel.default.isAvailable {
            return FoundationModelsCategorizer(model: SystemLanguageModel.default, engine: .appleOnDevice, batchSize: 15)
        }
        return nil
    }

    /// Merchant groups a model could help with: no confident guess from history, and not asked before.
    var groupsForModel: [ReviewGroup] {
        reviewGroups.filter { $0.needsModel && !modelSuggestions.wasAsked($0.merchantKey) }
    }

    /// The categories a model may answer with. Only spending is ever asked about, so income,
    /// transfers and "Uncategorized" aren't offered.
    var spendingCategoryNames: [String] {
        categoryNames.filter { !SpendingCategory.isReserved($0) && SpendingCategory.key($0) != "uncategorized" }
    }

    /// Runs the privacy gate over merchant groups for the engine that would answer.
    func prepareSuggestions(for groups: [ReviewGroup]) -> PendingCloudRequest? {
        guard isReady, !isLocked, let engine = categorizingEngine else { return nil }
        let candidates = groups.map { group in
            PrivacyGate.Candidate(merchant: group.descriptors[Self.rowKey(group.rows[0])] ?? group.merchant, amount: group.rows[0].amount)
        }
        let prepared = PrivacyGate.prepare(candidates, categories: spendingCategoryNames, neverSend: Set(intelligence.neverSend.keys),
                                           destination: engine.engine.isCloud ? .cloud : .mac)
        return PendingCloudRequest(engine: engine.engine, prepared: prepared)
    }

    /// Asks the engine on this Mac straight away. A cloud engine goes through `send(_:)` after
    /// the person has seen the request.
    func suggestCategories(for groups: [ReviewGroup]) async {
        guard let pending = prepareSuggestions(for: groups) else { return }
        if pending.engine.isCloud { return }
        await send(pending)
    }

    /// Sends a prepared request. For a cloud engine each batch is written to the "Sent to the
    /// cloud" log first; if the log can't be saved, nothing is sent. Answers are suggestions only.
    func send(_ pending: PendingCloudRequest, keepingOnMac excluded: Set<String> = []) async {
        guard isReady, !isLocked, suggesting == nil, let engine = categorizingEngine, engine.engine == pending.engine else { return }
        if !excluded.isEmpty {
            updateIntelligence { settings in
                for item in pending.prepared.request.items where excluded.contains(item.key) {
                    if let key = pending.prepared.merchantKeys[item.key] { settings.neverSend[key] = item.merchant }
                }
            }
        }
        let prepared = pending.prepared.excluding(excluded)
        guard !prepared.request.items.isEmpty else { return }
        let opened = session
        suggesting = (engine.engine, prepared.request.items.count)
        defer { if session == opened { suggesting = nil } }
        do {
            let answers = try await ModelCategorization.run(prepared, with: engine) { [weak self] batch in
                guard engine.engine.isCloud else { return }
                try await self?.recordCloudRequest(batch, engine: engine.engine, session: opened)
            }
            // The ledger locked or changed workspace while the model worked: drop the answers.
            guard session == opened, isReady, !isLocked else { return }
            var cache = modelSuggestions
            cache.answers.merge(answers) { _, new in new }
            cache.unanswered.formUnion(Set(prepared.merchantKeys.values).subtracting(answers.keys))
            // Payments to people, transfers and the like never go to any engine, so stop offering them.
            // Names and Never send hold a merchant back only from the cloud; the Mac's own model may still help.
            cache.unanswered.formUnion(prepared.withheld.filter { ![.personalName, .neverSend].contains($0.reason) }.map(\.merchantKey))
            saveModelSuggestions(cache)
            let placed = answers.count
            notice = placed == 0 ? "\(engine.engine.name) couldn’t place these merchants." :
                "\(engine.engine.name) suggested categories for \(Self.count(placed, "merchant")). Nothing changes until you accept."
        } catch is CancellationError {
        } catch {
            guard session == opened else { return }
            errorMessage = "Suggestions are unavailable right now. " + error.localizedDescription
        }
    }

    /// Writes a payload to the log before it leaves. Throws, and so stops the request, when the
    /// ledger locked or the log can't be saved.
    private func recordCloudRequest(_ request: CategorizationRequest, engine: Engine, session opened: UInt64) throws {
        try recordCloud(CloudLog.Entry(sentAt: .now, engine: engine, request: request), session: opened)
    }

    func recordCloud(_ entry: CloudLog.Entry, session opened: UInt64) throws {
        guard session == opened, isReady, !isLocked else { throw CancellationError() }
        var log = cloudLog
        log.entries.insert(entry, at: 0)
        log.entries = Array(log.entries.prefix(CloudLog.limit))
        if isSample {
            sampleCloudLog = log
        } else {
            guard let store else { throw AppIssue.workspaceUnavailable }
            try store.setSetting(JSONEncoder().encode(log), for: CloudLog.setting)
        }
        cloudLog = log
    }

    func clearCloudLog() {
        if isSample { sampleCloudLog = CloudLog(); cloudLog = CloudLog(); return }
        guard let store else { return }
        do {
            try store.setSetting(JSONEncoder().encode(CloudLog()), for: CloudLog.setting)
            cloudLog = CloudLog()
        } catch { errorMessage = error.localizedDescription }
    }

    /// Adds a merchant to the Never send list.
    func neverSend(_ group: ReviewGroup) {
        updateIntelligence { $0.neverSend[group.merchantKey] = group.merchant }
    }

    /// Forgets every model answer, so merchants can be asked about again.
    func clearModelSuggestions() { saveModelSuggestions(ModelSuggestionCache()) }

    func updateIntelligence(_ change: (inout IntelligenceSettings) -> Void) {
        guard isReady, !isLocked else { return }
        var next = intelligence
        change(&next)
        if isSample {
            sampleIntelligence = next
            intelligence = next
            return
        }
        guard let store else { return }
        do {
            try store.setSetting(JSONEncoder().encode(next), for: IntelligenceSettings.setting)
            intelligence = next
        } catch { errorMessage = error.localizedDescription }
    }

    private func saveModelSuggestions(_ cache: ModelSuggestionCache) {
        if isSample {
            sampleModelSuggestions = cache
            modelSuggestions = cache
            return
        }
        guard let store else { return }
        do {
            try store.setSetting(JSONEncoder().encode(cache), for: ModelSuggestionCache.setting)
            modelSuggestions = cache
        } catch { errorMessage = error.localizedDescription }
    }
}
