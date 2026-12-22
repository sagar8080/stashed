import Foundation
import FinanceCloud
import FinanceCore
import FinanceIntelligence
import FinanceStorage
import FinanceServices
import FoundationModels

/// How the person lets Stashed use models. Saved inside the encrypted ledger.
struct IntelligenceSettings: Codable, Equatable, Sendable {
    enum CloudProvider: String, Codable, CaseIterable, Identifiable, Sendable {
        case privateCloudCompute, claude, chatGPT
        var id: Self { self }
        var engine: Engine {
            switch self {
            case .chatGPT: .openAI
            case .claude: .claude
            case .privateCloudCompute: .privateCloudCompute
            }
        }

        var title: String {
            switch self {
            case .chatGPT: "ChatGPT"
            case .claude: "Claude"
            case .privateCloudCompute: "Apple Private Cloud Compute"
            }
        }
    }

    /// Nil while cloud help is off, which is the default.
    var cloudProvider: CloudProvider?
    var answerProvider: CloudProvider?
    var chatGPT = ChatGPTAccounts()
    /// Obsolete references are retained solely for explicit removal from Keychain.
    var keyReferences: [String: UUID] = [:]
    var privacySettingsUnavailable = false
    /// Merchants that never leave the Mac: `MerchantName.key` to the name the person saw.
    var neverSend: [String: String] = [:]
    /// Apple's model on this Mac. On unless the person turns it off.
    var useOnDeviceModel = true
    var classifyPlaidPurchases = true
    /// Claude answers Ask Stashed questions with tools that run on the Mac. Off until the
    /// person turns it on, on any Mac.
    var claudeAnswers = false

    static let setting = "intelligence.settings.v1"

    init() {}

    /// Settings saved by an earlier version keep their values; new ones take their defaults.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Legacy developer credentials never grant access to the person's plan.
        func provider(_ key: CodingKeys) throws -> CloudProvider? {
            guard let name = try values.decodeIfPresent(String.self, forKey: key) else { return nil }
            if name == "openAI" || name == "anthropic" { return nil }
            return try values.decode(CloudProvider.self, forKey: key)
        }
        cloudProvider = try provider(.cloudProvider)
        answerProvider = try provider(.answerProvider)
        chatGPT = try values.decodeIfPresent(ChatGPTAccounts.self, forKey: .chatGPT) ?? ChatGPTAccounts()
        keyReferences = try values.decodeIfPresent([String: UUID].self, forKey: .keyReferences) ?? [:]
        neverSend = try values.decodeIfPresent([String: String].self, forKey: .neverSend) ?? [:]
        useOnDeviceModel = try values.decodeIfPresent(Bool.self, forKey: .useOnDeviceModel) ?? true
        classifyPlaidPurchases = try values.decodeIfPresent(Bool.self, forKey: .classifyPlaidPurchases) ?? true
        claudeAnswers = try values.decodeIfPresent(Bool.self, forKey: .claudeAnswers) ?? false
    }

    static func load(from store: LedgerStore) throws -> IntelligenceSettings {
        guard let data = try store.setting(setting) else { return IntelligenceSettings() }
        do { return try JSONDecoder().decode(Self.self, from: data) }
        catch {
            // Preserve unreadable settings on disk. Never silently lose the exclusion list.
            var disabled = IntelligenceSettings()
            disabled.privacySettingsUnavailable = true
            disabled.useOnDeviceModel = false
            disabled.classifyPlaidPurchases = false
            return disabled
        }
    }
}

/// Model answers by merchant key, so each merchant is asked about at most once.
struct ModelSuggestionCache: Codable, Equatable, Sendable {
    var answers: [String: ModelSuggestion] = [:]
    /// Merchants a model was asked about and couldn't place.
    var unanswered: Set<String> = []
    // A failed local classification must not prevent a second opinion.
    var cloudAttempts: [String: Set<String>]?

    func wasAsked(_ key: String, by engine: Engine?) -> Bool {
        guard let engine, engine.isCloud else { return wasAsked(key) }
        if let answer = answers[key], answer.engine == engine { return true }
        return cloudAttempts?[engine.name]?.contains(key) == true
    }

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

    /// Newest first, at most `limit` for assistants and as many again for connected apps, so a busy
    /// app can't push out the record of what an assistant was sent.
    var entries: [Entry] = []

    mutating func insert(_ entry: Entry) {
        entries.insert(entry, at: 0)
        var kept = [Bool: Int]()
        entries = entries.filter { item in
            kept[item.engine == .connectedApp, default: 0] += 1
            return kept[item.engine == .connectedApp, default: 0] <= Self.limit
        }
    }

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
    let session: UInt64
    let revision: UInt64
    let provider: IntelligenceSettings.CloudProvider?
    let plan: ChatGPTSelection?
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
        case .chatGPT:
            chatGPTSelection == nil ? .unavailable("Connect ChatGPT in the Assistants tab of Settings.") : .available
        case .privateCloudCompute:
            CloudEngines.privateCloudComputeEntitled ? .available : .unavailable("Unavailable in this build.")
        case .claude: CloudEngines.claudeStatus(clientID: Self.claudeClientID)
        }
    }

    var reviewProvider: IntelligenceSettings.CloudProvider? {
        guard cloudModelsAllowed, let provider = intelligence.cloudProvider,
              cloudStatus(provider) == .available else { return nil }
        return provider
    }

    private var deviceRoute: IntelligenceRoute { route(cloud: nil) }

    private func route(cloud: Engine?) -> IntelligenceRoute {
        IntelligenceRoute(hardware: hardwareTier, installed: models.categorizer?.engine,
            appleReady: SystemLanguageModel.default.isAvailable, appleEnabled: intelligence.useOnDeviceModel,
            personalUnlocked: personalReady, approvedCloud: cloud)
    }

    var reviewEngine: Engine? {
        guard !intelligence.privacySettingsUnavailable else { return nil }
        #if DEBUG
        if let testEngine { return testEngine.engine }
        #endif
        return route(cloud: reviewProvider?.engine).review
    }

    private func localEngine(_ engine: Engine, batchSize: Int) -> (any MerchantCategorizing)? {
        switch engine {
        case .local:
            guard let model = models.categorizer, model.engine == engine else { return nil }
            return model
        case .appleOnDevice:
            return FoundationModelsCategorizer(model: SystemLanguageModel.default, engine: engine, batchSize: batchSize)
        default: return nil
        }
    }

    /// No Keychain read until a specific, current preview has been approved.
    private func approvedEngine(for pending: PendingCloudRequest) async throws -> (any MerchantCategorizing)? {
        #if DEBUG
        if let testEngine { return testEngine }
        #endif
        if !pending.engine.isCloud { return localEngine(pending.engine, batchSize: 15) }
        guard let provider = pending.provider else { return nil }
        switch provider {
        case .privateCloudCompute: return CloudEngines.privateCloudCompute()
        case .claude: return CloudEngines.claude(clientID: Self.claudeClientID)
        case .chatGPT:
            guard let plan = pending.plan else { return nil }
            return CloudEngines.chatGPT(model: plan.model, accessToken: planToken(for: plan, use: .review))
        }
    }

    func preview(_ prepared: PrivacyGate.Prepared, engine: Engine) -> PendingCloudRequest {
        let provider = engine.isCloud ? reviewProvider : nil
        return PendingCloudRequest(engine: engine, prepared: prepared, session: session, revision: ledgerRevision,
            provider: provider, plan: provider == .chatGPT ? chatGPTSelection : nil)
    }

    func previewIsCurrent(_ pending: PendingCloudRequest) -> Bool {
        guard isReady, !isLocked, pending.session == session, pending.revision == ledgerRevision,
              overlay.privateMerchants.isDisjoint(with: pending.prepared.merchantKeys.values) else { return false }
        guard pending.engine.isCloud else { return true }
        return personalReady && pending.provider == reviewProvider &&
            pending.plan == (pending.provider == .chatGPT ? chatGPTSelection : nil) &&
            Set(intelligence.neverSend.keys).isDisjoint(with: pending.prepared.merchantKeys.values)
    }

    /// Merchant groups a model could help with: no confident guess from history, and not asked before.
    var groupsForModel: [ReviewGroup] {
        let engine = reviewEngine
        return reviewGroups.filter { $0.needsModel && !modelSuggestions.wasAsked($0.merchantKey, by: engine) &&
            (engine?.isCloud != true || intelligence.neverSend[$0.merchantKey] == nil) }
    }

    /// The categories a model may answer with. Only spending is ever asked about, so income,
    /// transfers and "Uncategorized" aren't offered.
    var spendingCategoryNames: [String] {
        categoryNames.filter { !SpendingCategory.isReserved($0) && !LocalSpendingCategory.needsDetail($0) }
    }

    /// Runs the privacy gate over merchant groups for the engine that would answer.
    func prepareSuggestions(for groups: [ReviewGroup]) -> PendingCloudRequest? {
        guard isReady, !isLocked, !intelligence.privacySettingsUnavailable, let engine = reviewEngine else { return nil }
        let candidates = groups.compactMap { group -> PrivacyGate.Candidate? in
            guard let row = group.rows.first, !overlay.privateMerchants.contains(group.merchantKey), !isPrivateMerchant(row) else { return nil }
            return PrivacyGate.Candidate(merchant: group.descriptors[Self.rowKey(row)] ?? group.merchant, amount: row.amount)
        }
        let categories = engine.isCloud ? LocalSpendingCategory.allowed.filter {
            overlay.category($0) == $0 && overlay.hiddenCategories[SpendingCategory.key($0)] == nil
        } : spendingCategoryNames
        let prepared = PrivacyGate.prepare(candidates, categories: categories, neverSend: Set(intelligence.neverSend.keys),
                                           destination: engine.isCloud ? .cloud : .mac)
        return preview(prepared, engine: engine)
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
        guard suggesting == nil, reviewEngine == pending.engine, previewIsCurrent(pending) else { return }
        let approved = preview(pending.prepared.excluding(excluded), engine: pending.engine)
        if !excluded.isEmpty {
            updateIntelligence { settings in
                for item in pending.prepared.request.items where excluded.contains(item.key) {
                    if let key = pending.prepared.merchantKeys[item.key] { settings.neverSend[key] = item.merchant }
                }
            }
            guard excluded.compactMap({ pending.prepared.merchantKeys[$0] }).allSatisfy({ intelligence.neverSend[$0] != nil }) else { return }
        }
        let prepared = approved.prepared
        guard !prepared.request.items.isEmpty else { return }
        let opened = session
        suggesting = (pending.engine, prepared.request.items.count)
        defer { if session == opened { suggesting = nil; reviewTask = nil } }
        do {
            guard let engine = try await approvedEngine(for: approved), engine.engine == approved.engine else {
                if session == opened { errorMessage = "Check your connection in the Assistants tab of Settings." }
                return
            }
            guard previewIsCurrent(approved), !Task.isCancelled else { return }
            let task = Task { [weak self] in
                try await ModelCategorization.run(prepared, with: engine) { [weak self] batch in
                    guard let self else { throw CancellationError() }
                    try await MainActor.run {
                        guard !Task.isCancelled, self.previewIsCurrent(approved), self.reviewEngine == approved.engine else { throw CancellationError() }
                        try self.validateBatch(batch, engine: engine.engine, session: opened, prepared: prepared)
                    }
                }
            }
            reviewTask = task
            let answers = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            // The ledger locked or changed workspace while the model worked: drop the answers.
            guard previewIsCurrent(approved), reviewEngine == approved.engine else { return }
            var cache = modelSuggestions
            cache.answers.merge(answers) { _, new in new }
            if engine.engine.isCloud {
                var attempts = cache.cloudAttempts ?? [:]
                attempts[engine.engine.name, default: []].formUnion(prepared.merchantKeys.values)
                cache.cloudAttempts = attempts
            } else {
                cache.unanswered.formUnion(Set(prepared.merchantKeys.values).subtracting(answers.keys))
            }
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
            if pending.engine == .openAI, pending.plan == chatGPTSelection,
               error as? CloudMerchantError == .credentials { chatGPTAccess.clear() }
            errorMessage = pending.engine.isCloud
                ? Self.cloudProblem(error, engine: pending.engine) + " Your records are unchanged."
                : "The model couldn’t answer. Your records are unchanged."
        }
    }

    /// Writes a payload to the log before it leaves. Throws, and so stops the request, when the
    /// ledger locked or the log can't be saved.
    private func validateBatch(_ request: CategorizationRequest, engine: Engine, session opened: UInt64,
                               prepared: PrivacyGate.Prepared) throws {
        guard session == opened, isReady, !isLocked, overlay.privateMerchants.isDisjoint(with: prepared.merchantKeys.values)
            else { throw CancellationError() }
        if engine.isCloud { try recordCloud(CloudLog.Entry(sentAt: .now, engine: engine, request: request), session: opened) }
    }

    func recordCloud(_ entry: CloudLog.Entry, session opened: UInt64) throws {
        guard session == opened, isReady, !isLocked else { throw CancellationError() }
        var log = cloudLog
        log.insert(entry)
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
        guard isReady, !isLocked, !intelligence.privacySettingsUnavailable else { return }
        var next = intelligence
        change(&next)
        let reschedule = next.classifyPlaidPurchases != intelligence.classifyPlaidPurchases ||
            next.useOnDeviceModel != intelligence.useOnDeviceModel || next.neverSend != intelligence.neverSend
        if isSample {
            sampleIntelligence = next
            intelligence = next
            return
        }
        guard let store else { return }
        do {
            try store.setSetting(JSONEncoder().encode(next), for: IntelligenceSettings.setting)
            if next.cloudProvider != intelligence.cloudProvider || next.chatGPT != intelligence.chatGPT ||
                next.neverSend != intelligence.neverSend || next.answerProvider != intelligence.answerProvider ||
                next.claudeAnswers != intelligence.claudeAnswers || next.useOnDeviceModel != intelligence.useOnDeviceModel {
                chatGPTAccess.clear()
                endAssistantChats()
                reviewTask?.cancel()
            }
            intelligence = next
            if reschedule { scheduleLocalPurchaseCategories() }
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

extension AppState {
    // Automatic categorization never opens Keychain or constructs a cloud engine.
    var purchaseEngine: (any MerchantCategorizing)? { purchaseEngines.first }

    private var purchaseEngines: [any MerchantCategorizing] {
        guard intelligence.classifyPlaidPurchases, !intelligence.privacySettingsUnavailable else { return [] }
        #if DEBUG
        if let testEngine { return testEngine.engine.isCloud ? [] : [testEngine] }
        #endif
        return deviceRoute.automatic(enabled: intelligence.classifyPlaidPurchases)
            .compactMap { localEngine($0, batchSize: 8) }
    }

    // Wait for an in-flight import to finish. A later import supersedes the
    // task, and publishing an unchanged plan never increments the revision.
    func scheduleLocalPurchaseCategories() {
        localPurchaseTask?.cancel()
        localPurchaseTask = nil
        guard personalReady, intelligence.classifyPlaidPurchases,
              !rawSnapshot.transactions.isEmpty || !overlay.localCategories.isEmpty else { return }
        let opened = session
        localPurchaseTask = Task { @MainActor [weak self] in
            repeat {
                while self?.isBusy == true && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                }
                guard !Task.isCancelled, self?.session == opened else { return }
                await self?.categorizePlaidPurchases()
            } while self?.isBusy == true && !Task.isCancelled
        }
    }

    func categorizePlaidPurchases() async {
        guard personalReady, !isBusy, let store, intelligence.classifyPlaidPurchases else { return }
        let opened = session, revision = ledgerRevision, through = throughToday
        let dismissed = reviewDecisions.dismissed, withheld = Set(intelligence.neverSend.keys)
        func current() -> Bool {
            !Task.isCancelled && session == opened && ledgerRevision == revision &&
                personalReady && self.store === store && !isBusy && intelligence.classifyPlaidPurchases &&
                dismissed == reviewDecisions.dismissed && withheld == Set(intelligence.neverSend.keys)
        }
        do {
            let ledger = rawSnapshot, visible = snapshot, initial = overlay, suggestions = modelSuggestions
            let plan = try await Self.background {
                try PurchaseCategoryPlan(rawSnapshot: ledger, snapshot: visible, overlay: initial,
                    mapped: store.mappedPlaidKeys(), dismissed: dismissed, withheld: withheld,
                    asked: Set(suggestions.answers.keys).union(suggestions.unanswered), through: through)
            }
            guard current() else { return }
            let engines = plan.needsModel ? purchaseEngines : []
            let sources = engines.map(\.engine)
            let request = plan.request
            if !sources.isEmpty, !request.request.items.isEmpty {
                let result = try await ModelCategorization.runOnDevice(request, engines: engines) { [weak self] source, batch in
                    guard let self else { throw CancellationError() }
                    try await MainActor.run {
                        guard self.personalReady, !self.isBusy, self.ledgerRevision == revision,
                              self.purchaseEngines.map(\.engine) == sources, !source.isCloud,
                              self.reviewDecisions.dismissed == dismissed,
                              Set(self.intelligence.neverSend.keys) == withheld else { throw CancellationError() }
                        try self.validateBatch(batch, engine: source, session: opened, prepared: request)
                    }
                }
                guard current(), purchaseEngines.map(\.engine) == sources, modelSuggestions == suggestions else { return }
                var cache = modelSuggestions
                cache.answers.merge(result.answers) { _, new in new }
                cache.unanswered.formUnion(result.unanswered)
                if cache != modelSuggestions { saveModelSuggestions(cache) }
            }
            let cache = modelSuggestions
            let prepared = try await Self.background { () throws -> [TransactionKey: LocalSpendingCategory]? in
                let next = try plan.categories(answers: cache.answers, engines: sources)
                return next == initial.localCategories ? nil : next
            }
            guard let next = prepared, current() else { return }
            var edits = overlay
            edits.localCategories = next
            let projection = try await preparedLedger(ledger, overlay: edits)
            guard current(), sources.isEmpty || (purchaseEngines.map(\.engine) == sources && modelSuggestions == cache) else { return }
            // Commit only after checking the session and revision. Metadata edits can
            // arrive during preparation without changing the financial projection.
            try store.setLocalCategories(next)
            edits = overlay
            edits.localCategories = next
            present(ledger, overlay: edits, preparation: projection)
        } catch {
            if current() { notice = "Some purchases still need a category. Review them in Stashed." }
        }
    }
}
