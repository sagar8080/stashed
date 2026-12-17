import AppKit
import FinanceCloud
import FinanceIntelligence
import FinanceServices

/// Registration metadata belongs to this encrypted workspace. OAuth tokens
/// never enter these types, even temporarily, or any workbook or cloud log.
struct ChatGPTAccounts: Codable, Equatable, Sendable {
    struct Profile: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let host: UUID
        let number: Int
        var registration: ChatGPTRegistration
        var credential: UUID?
        var models = [ChatGPTModel]()
        var selection: String?
        var needsPermission = false

        var label: String {
            let name = "Account \(number)"
            guard let email = registration.email, let first = email.first, first.isLetter,
                  let domain = email.split(separator: "@").last?.first, domain.isLetter else { return name }
            return "\(name) (\(first)…@\(domain)…)"
        }
    }

    var profiles = [Profile]()
    var active: UUID?
    var welcomed = false

    mutating func save(_ profile: Profile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
        else { profiles.append(profile) }
    }
}

/// Bind each approval to a single login and model. A new login has a new
/// credential reference, even for the same person on the same computer.
struct ChatGPTSelection: Equatable, Sendable {
    let credential: UUID
    let registration: ChatGPTRegistration
    let model: String
}

extension AppState {
    enum PlanUse { case ask, review, connectionTest }

    private static let hostKey = "chatgpt.host.v1"

    var chatGPTHost: UUID? {
        defaults.string(forKey: Self.hostKey).flatMap(UUID.init(uuidString:))
    }

    var chatGPTProfiles: [ChatGPTAccounts.Profile] {
        guard cloudModelsAllowed, let host = chatGPTHost else { return [] }
        return intelligence.chatGPT.profiles.filter { $0.host == host }
    }

    var activeChatGPT: ChatGPTAccounts.Profile? {
        guard let id = intelligence.chatGPT.active else { return nil }
        return chatGPTProfiles.first { $0.id == id && $0.credential != nil }
    }

    var chatGPTSelection: ChatGPTSelection? {
        guard !chatGPTBusy, let profile = activeChatGPT, let credential = profile.credential,
              profile.registration.subject != nil, !profile.needsPermission,
              let model = profile.selection, profile.models.contains(where: { $0.slug == model }) else { return nil }
        return ChatGPTSelection(credential: credential, registration: profile.registration, model: model)
    }

    /// Runs once for each network request, after approval and logging. A lock,
    /// workspace switch or privacy change while Keychain is open cancels it.
    func planToken(for selection: ChatGPTSelection, use: PlanUse) -> @Sendable () async throws -> String {
        let opened = session, revision = ledgerRevision
        return { [weak self] in
            guard let self else { throw CancellationError() }
            try await self.requirePlan(selection, use, opened, revision)
            let token: String
            do {
                token = try await self.sessionToken(selection.credential, registration: selection.registration, opened: opened)
            } catch is CancellationError { throw CancellationError() }
            catch ChatGPTSignInError.reauthenticate { throw CloudMerchantError.credentials }
            catch ChatGPTSignInError.denied { throw CloudMerchantError.restricted }
            catch CloudMerchantError.keychain { throw CloudMerchantError.keychain }
            catch { throw CloudMerchantError.unavailable }
            try await self.requirePlan(selection, use, opened, revision)
            return token
        }
    }

    private func sessionToken(_ reference: UUID, registration: ChatGPTRegistration, opened: UInt64) async throws -> String {
        try requireOpen(opened)
        guard !interactiveOperation else { throw CloudMerchantError.unavailable }
        planReaders += 1
        defer { if opened == session { planReaders -= 1 } }
        do {
            let token = try await chatGPTAccess.token(reference: reference, registration: registration, workspace: opened)
            try requireOpen(opened)
            return token
        }
        catch CloudMerchantError.keychain, ChatGPTSignInError.storage {
            if session == opened {
                chatGPTMessage = CloudMerchantError.keychain.localizedDescription
            }
            throw CloudMerchantError.keychain
        }
        catch ChatGPTSignInError.reauthenticate {
            if session == opened {
                forgetSession(reference, registration: registration)
                let message = "ChatGPT needs a new sign-in. Choose Continue with ChatGPT in the Assistants tab of Settings."
                chatGPTMessage = message
                if !chatGPTBusy { errorMessage = message }
            }
            throw ChatGPTSignInError.reauthenticate
        }
    }

    func forgetSession(_ reference: UUID, registration: ChatGPTRegistration) {
        guard var profile = chatGPTProfiles.first(where: { $0.credential == reference && $0.registration == registration }) else { return }
        profile.credential = nil
        profile.selection = nil
        profile.models = []
        updateIntelligence {
            $0.chatGPT.save(profile)
            if $0.chatGPT.active == profile.id {
                $0.chatGPT.active = nil
                if $0.answerProvider == .chatGPT { $0.answerProvider = nil }
                if $0.cloudProvider == .chatGPT { $0.cloudProvider = nil }
            }
        }
    }

    private func requirePlan(_ selection: ChatGPTSelection, _ use: PlanUse, _ opened: UInt64, _ revision: UInt64) throws {
        guard !Task.isCancelled, session == opened, chatGPTSelection == selection else { throw CancellationError() }
        // The explicit connection test uses an isolated book with no workspace data.
        guard use == .connectionTest || (ledgerRevision == revision &&
              (use == .ask ? answerProvider : reviewProvider) == .chatGPT) else { throw CancellationError() }
    }

    func selectChatGPTModel(_ slug: String) {
        guard !chatGPTBusy, var active = activeChatGPT,
              active.models.contains(where: { $0.slug == slug }) else { return }
        active.selection = slug
        updateIntelligence { $0.chatGPT.save(active) }
    }

    private func accountAction(_ work: @escaping @MainActor (UInt64) async throws -> Void) {
        guard cloudModelsAllowed, !chatGPTBusy else { return }
        guard !interactiveOperation, planReaders == 0 else {
            chatGPTMessage = "Finish the current access request first."
            return
        }
        chatGPTAccess.clear()
        let opened = session
        chatGPTMessage = nil
        chatGPTBusy = true
        if intelligence.answerProvider == .chatGPT { endAssistantChats() }
        if intelligence.cloudProvider == .chatGPT { reviewTask?.cancel() }
        chatGPTTask = Task {
            defer {
                if self.session == opened {
                    self.chatGPTBusy = false
                    self.chatGPTTask = nil
                }
            }
            do { try await work(opened) }
            catch {
                guard self.session == opened, self.cloudModelsAllowed, !Task.isCancelled, !(error is CancellationError) else { return }
                self.chatGPTMessage = Self.cloudProblem(error, engine: .openAI)
            }
        }
    }

    private func requireOpen(_ opened: UInt64) throws {
        guard session == opened, cloudModelsAllowed, !Task.isCancelled else { throw CancellationError() }
    }

    private func remember(_ profile: ChatGPTAccounts.Profile, opened: UInt64, activate: Bool = false) throws {
        try requireOpen(opened)
        guard profile.host == chatGPTHost, !chatGPTProfiles.contains(where: {
            $0.id != profile.id && $0.registration.clientID == profile.registration.clientID
        }) else { throw ChatGPTSignInError.invalidClient }
        updateIntelligence { settings in
            settings.chatGPT.save(profile)
            if activate && settings.chatGPT.active != profile.id {
                settings.chatGPT.active = profile.id
                // Changing the recipient requires separate fresh permission for each feature.
                if settings.answerProvider == .chatGPT { settings.answerProvider = nil }
                if settings.cloudProvider == .chatGPT { settings.cloudProvider = nil }
            }
        }
        guard chatGPTProfiles.contains(profile), !activate || activeChatGPT == profile else {
            throw ChatGPTSignInError.storage
        }
    }

    func connectChatGPT(_ existing: ChatGPTAccounts.Profile? = nil, reconnect: Bool = false) {
        if let existing, !chatGPTProfiles.contains(existing) || (existing.credential != nil) != reconnect { return }
        if reconnect && existing?.registration.subject == nil { return }
        accountAction { [self] opened in
            try requireOpen(opened)
            let host = chatGPTHost ?? UUID()
            defaults.set(host.uuidString, forKey: Self.hostKey)
            guard chatGPTHost == host else { throw ChatGPTSignInError.storage }
            let id = existing?.id ?? UUID()
            let number = existing?.number ?? (chatGPTProfiles.count + 1)
            let login = try await ChatGPTSession.signIn(
                hostID: host, registration: existing?.registration, requestConsent: existing?.needsPermission == true,
                remember: { [weak self] registration in
                    guard let self else { throw CancellationError() }
                    let profile = existing ?? ChatGPTAccounts.Profile(id: id, host: host, number: number, registration: registration)
                    try await self.remember(profile, opened: opened)
                },
                openBrowser: { [weak self] url in
                    guard let self, self.session == opened, self.cloudModelsAllowed else { return false }
                    return NSWorkspace.shared.open(url)
                })
            var profile = ChatGPTAccounts.Profile(id: id, host: host, number: number, registration: login.registration)
            let reference = UUID()
            var saved = false
            do {
                try requireOpen(opened)
                profile.needsPermission = !login.canUsePlan
                if let existing, reconnect {
                    // Do not break an existing connection when the browser is cancelled,
                    // the account changes or the replacement cannot be persisted.
                    guard chatGPTProfiles.contains(existing),
                          existing.registration.subject == login.registration.subject,
                          existing.registration.clientID == login.registration.clientID else {
                        throw ChatGPTSignInError.invalidClient
                    }
                    profile.models = existing.models
                    profile.selection = existing.selection
                } else {
                    try remember(profile, opened: opened)
                }
                guard login.canUsePlan else { throw ChatGPTSignInError.denied }
                try await ChatGPTVault.save(login, reference: reference)
                saved = true
                profile.credential = reference
                try remember(profile, opened: opened, activate: true)
            } catch {
                // The workspace may have locked during the final handoff.
                Task.detached {
                    if saved { _ = try? await ChatGPTVault.signOut(reference: reference, registration: login.registration) }
                    else if login.canRevoke { try? await login.revoke() }
                }
                throw error
            }
            if let old = existing?.credential, old != reference {
                Task { [weak self] in
                    let removed = await ChatGPTVault.retire(old)
                    guard !removed, let self, session == opened, activeChatGPT?.credential == reference else { return }
                    chatGPTMessage = "Reconnected. macOS kept the previous Keychain item. Stashed no longer uses it."
                }
            }
            NSApp.activate()
            try await loadCatalog(profile, token: login.accessToken, opened: opened)
        }
    }

    func refreshChatGPT(_ profile: ChatGPTAccounts.Profile) {
        guard chatGPTProfiles.contains(profile), let reference = profile.credential else { return }
        accountAction { [self] opened in
            try requireOpen(opened)
            let token = try await sessionToken(reference, registration: profile.registration, opened: opened)
            try await loadCatalog(profile, token: token, opened: opened)
        }
    }

    private func loadCatalog(_ account: ChatGPTAccounts.Profile, token: String, opened: UInt64) async throws {
        try requireOpen(opened)
        let models = try await CloudEngines.chatGPTModels(accessToken: token)
        try requireOpen(opened)
        guard chatGPTProfiles.contains(account) else { throw CancellationError() }
        var profile = account
        profile.models = models
        if !models.contains(where: { $0.slug == account.selection }) { profile.selection = models.first?.slug }
        try remember(profile, opened: opened, activate: true)
        if models.isEmpty {
            chatGPTMessage = "No ChatGPT models are available to this account. Check plan access and refresh models."
        } else if !intelligence.chatGPT.welcomed {
            welcomeChatGPT = true
        }
    }

    func signOutChatGPT(_ profile: ChatGPTAccounts.Profile) {
        guard chatGPTProfiles.contains(profile), let reference = profile.credential else { return }
        accountAction { [self] opened in
            try requireOpen(opened)
            if activeChatGPT?.id == profile.id {
                updateIntelligence {
                    $0.chatGPT.active = nil
                    if $0.answerProvider == .chatGPT { $0.answerProvider = nil }
                    if $0.cloudProvider == .chatGPT { $0.cloudProvider = nil }
                }
                guard intelligence.chatGPT.active == nil else { throw ChatGPTSignInError.storage }
            }
            let revoked = try await ChatGPTVault.signOut(reference: reference, registration: profile.registration)
            try requireOpen(opened)
            forgetSession(reference, registration: profile.registration)
            if !revoked {
                chatGPTMessage = "Signed out on this Mac. Remote sign-out couldn’t be confirmed. Disconnect Stashed in ChatGPT settings."
            }
        }
    }

    func removeLegacyCredentials() async {
        guard cloudModelsAllowed else { return }
        let opened = session
        for (name, reference) in intelligence.keyReferences {
            guard let provider = KeychainVault.ModelService(rawValue: name), session == opened else { return }
            do {
                try await Self.background { try KeychainVault.deleteModelKey(provider, reference: reference) }
                guard session == opened else { return }
                updateIntelligence { $0.keyReferences[name] = nil }
            } catch {
                if session == opened { errorMessage = "Keychain couldn’t remove an old credential. Stashed won’t use it." }
            }
        }
    }

    static func cloudProblem(_ error: any Error, engine: Engine) -> String {
        if let step = error as? ChatGPTAnswerError { return step.localizedDescription }
        if let signIn = error as? ChatGPTSignInError { return signIn.localizedDescription }
        if let provider = error as? CloudMerchantError { return provider.localizedDescription }
        if let managed = error as? CloudEngineError { return managed.localizedDescription }
        return engine.name + " couldn’t verify a result. Check your connection or use This Mac."
    }
}
