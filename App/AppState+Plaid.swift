import Foundation
import FinanceCore
import FinanceIntegrations
import FinanceServices
import FinanceStorage

protocol BankConnection: Sendable {
    func exchange(_ data: Data) async throws -> Data
    func invalidate()
}

extension BankHelperClient: BankConnection {}

/// Only opaque references and display metadata travel with a workspace.
/// A server origin exists solely for previously configured remote relays.
struct PlaidDirectory: Codable, Sendable {
    struct Bank: Identifiable, Codable, Sendable {
        let id: UUID
        let handle: String
        var trialDetails: Bool?
        var pendingDetails: Date?
        var detailIssue: String?
        var connected = false
        var title = "Bank sign-in"
        var lastSync: Date?
        var lastAttempt: Date?
        var retryAt: Date?
        var retryCount: Int?
        var throttledUntil: Date?
        var refreshCooldown: Date?
        // A confirmed refresh can finish before the feed changes. This only
        // authorizes one silent incremental read, never a second refresh.
        var checkAfterRefresh: Date?
        var categoryRetryAt: Date?
        var checkedIncidents: [String: Date]?
        var dismissedIncidents: [String: Date]?

        var jitter: TimeInterval { TimeInterval(id.uuid.0) / 255 }
        var periodicCheck: Date {
            retryAt ?? lastSync?.addingTimeInterval(21600 + jitter * 600) ?? .distantPast
        }

        mutating func retry(_ reason: PlaidRetry, now: Date = .now) {
            let delays: [TimeInterval] = [60, 300, 900, 3600, 21600]
            let attempt = min(retryCount ?? 0, delays.count - 1)
            retryCount = attempt + 1
            if case .throttled = reason { throttledUntil = now.addingTimeInterval(3600) }
            retryAt = max(throttledUntil ?? now, now.addingTimeInterval(delays[attempt] * (1 + jitter / 10)))
            manualSyncRequired = nil
        }
        var historyComplete = false
        // Hashed IDs returned by the latest accounts read. Older directories
        // have only the persisted mappings and acquire this list on next sync.
        var syncedAccounts: Set<String>?
        // Older directories predate category enrichment. Never reset the live cursor.
        var categoryVersion: Int?
        var needsCategoryRefresh: Bool { (categoryVersion ?? 0) < PlaidDirectory.categoryVersion }
        var source: String { "production:" + id.uuidString }

        // Keep the retry budget with the encrypted link, including across lock
        // and relaunch. Never store error text or credentials here.
        var check: HistoryCheck?
        var manualSyncRequired: Bool?
        var needsCatchUp: Bool { connected && (lastSync == nil || !historyComplete || needsCategoryRefresh) }
        var pendingWork: String {
            if lastSync == nil { return "First import pending" }
            if !historyComplete { return needsCategoryRefresh ? "History and categories pending" : "History pending" }
            return "Category update pending"
        }

        struct HistoryCheck: Codable, Sendable {
            static let delays: [TimeInterval] = [4, 25, 90, 240]
            let at: Date
            let attempts: Int

            func count(at now: Date) -> Int {
                now.timeIntervalSince(at) >= 6 * 3600 ? 0 : attempts
            }
        }

        func delay(at now: Date = .now) -> TimeInterval? {
            guard needsCatchUp, manualSyncRequired != true else { return nil }
            if let retryAt { return max(1, retryAt.timeIntervalSince(now)) }
            if historyComplete, let categoryRetryAt { return max(1, categoryRetryAt.timeIntervalSince(now)) }
            let attempt = check?.count(at: now) ?? 0
            guard HistoryCheck.delays.indices.contains(attempt) else { return nil }
            let elapsed = max(0, check.map { now.timeIntervalSince($0.at) } ?? 0)
            return max(1, HistoryCheck.delays[attempt] - elapsed)
        }

        mutating func recordCheck(followUp: Bool, now: Date = .now) {
            manualSyncRequired = nil
            let attempts = followUp ? (check?.count(at: now) ?? 0) + 1 : 0
            check = needsCatchUp ? HistoryCheck(at: now, attempts: attempts) : nil
        }
    }

    static let setting = "bank.plaid.bridge.v2"
    // v3 can use a specific bank category for a statement's generic Other.
    static let categoryVersion = 3
    let id: UUID
    let server: URL?
    var banks: [Bank]
    // nil continues unfinished imports only. Preserve prior explicit opt-outs.
    var automaticReads: Bool?
    // Persist across lock and relaunch without changing the user's preference
    // or any link's independent review, undo or sign-in requirements.
    var keychainPaused: Bool?

    static func load(_ store: LedgerStore) throws -> Self? {
        guard let data = try store.setting(setting) else { return nil }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard Set(value.banks.map(\.id)).count == value.banks.count,
              Set(value.banks.map(\.handle)).count == value.banks.count else { throw LedgerStoreError.corruptLedger }
        return value.banks.isEmpty ? nil : value
    }

    func password(_ value: String?) throws {
        guard let server else { return }
        try KeychainVault.setBridgePassword(value, profile: id, origin: server)
    }

    func client(using exchange: @escaping PlaidClient.Exchange, background: Bool = false) throws -> PlaidClient {
        guard let server else { return PlaidClient(profile: id, environment: .production, background: background, exchange: exchange) }
        // A legacy relay password belongs to the app, outside the isolated helper.
        guard !background else { throw PlaidKeychainError.needsForeground }
        guard let credential = try KeychainVault.bridgePassword(profile: id, origin: server) else {
            throw ProviderError.providerMessage("Open Add Data and select Plaid to enter this Mac’s server key.")
        }
        return try PlaidClient(server: server, bearer: credential, environment: .production)
    }
}

/// Load the directory and its local ledger bindings off the main actor. No bank
/// credentials, network reads or assumptions about account names are involved.
struct PlaidWorkspace: Sendable {
    let directory: PlaidDirectory?
    let hasLegacy: Bool
    var receipts = [UUID: PlaidReceipt]()
    var accountIDs: [UUID: Set<String>] = [:]
    var firstPosting: [UUID: [String: Date]] = [:]

    var bankHistoryStart: [String: Date] {
        PlaidCoverage(directory: directory, accountIDs: accountIDs, firstPosting: firstPosting).historyStart
    }

    static func load(_ store: LedgerStore) throws -> Self {
        let legacy = try store.hasLegacyPlaidConnection()
        guard var directory = try PlaidDirectory.load(store) else { return Self(directory: nil, hasLegacy: legacy) }
        var ids = [UUID: Set<String>](), first = [UUID: [String: Date]]()
        var receipts = [UUID: PlaidReceipt]()
        for index in directory.banks.indices {
            var bank = directory.banks[index]
            guard bank.connected else { continue }
            if let receipt = try store.plaidReceipt(linkID: bank.source) {
                receipts[bank.id] = receipt
                if receipt.committed > bank.lastSync ?? .distantPast {
                    bank.lastSync = receipt.committed
                    bank.syncedAccounts = receipt.accounts
                    bank.historyComplete = receipt.historyComplete
                    directory.banks[index] = bank
                }
            }
            guard bank.lastSync != nil else { continue }
            // Undo deliberately invalidates the cursor. A background check
            // must not restore transactions the user just removed.
            if try store.plaidCursor(linkID: bank.source) == nil {
                directory.banks[index].manualSyncRequired = true
                directory.banks[index].historyComplete = false
            }
            let binding = try accounts(for: bank, in: store)
            ids[bank.id] = binding.ids
            first[bank.id] = binding.first
        }
        return Self(directory: directory, hasLegacy: legacy, receipts: receipts, accountIDs: ids, firstPosting: first)
    }

    static func accounts(for bank: PlaidDirectory.Bank, in store: LedgerStore) throws -> (ids: Set<String>, first: [String: Date]) {
        let mapping = try store.plaidMapping(linkID: bank.source)
        let ids = Set(mapping.filter { bank.syncedAccounts?.contains($0.key) != false }.values)
        let first = try store.plaidFirstPostings(linkID: bank.source).filter { ids.contains($0.key) }
        return (ids, first)
    }
}

/// A successful history download is scoped to the data the bank made available.
/// It never certifies an empty day or a reconciled statement period.
struct PlaidCoverage {
    var linked = Set<String>()
    var collecting = Set<String>()
    var needsAttention = Set<String>()
    var historyStart: [String: Date] = [:]

    init(directory: PlaidDirectory? = nil, accountIDs: [UUID: Set<String>] = [:],
         firstPosting: [UUID: [String: Date]] = [:], problems: Set<UUID> = []) {
        for bank in directory?.banks ?? [] where bank.connected && bank.lastSync != nil {
            guard let ids = accountIDs[bank.id] else { continue }
            linked.formUnion(ids)
            if problems.contains(bank.id) { needsAttention.formUnion(ids) }
            guard bank.historyComplete else { collecting.formUnion(ids); continue }
            for (id, first) in firstPosting[bank.id] ?? [:] where ids.contains(id) {
                historyStart[id] = min(first, historyStart[id] ?? first)
            }
        }
    }
}

/// The sandbox owns an isolated, volatile dataset. It has no ledger reference,
/// persistence, import receipt, notification or automatic synchronization path.
struct PlaidSandbox {
    let client: PlaidClient
    let handle: String
    var connected = false
    var cursor: String?
    var accounts = [FinancialAccount]()
    var postings = [TransactionKey: LedgerTransaction]()

    init(client: PlaidClient, handle: String) throws {
        guard client.environment == .sandbox else { throw ProviderError.providerMessage("This Plaid connection does not match the selected workspace. Reopen Add Data and try again.") }
        self.client = client
        self.handle = handle
    }

    mutating func apply(_ delta: PlaidDelta) throws {
        guard delta.isSandbox else { throw ProviderError.providerMessage("This Plaid connection does not match the selected workspace. Reopen Add Data and try again.") }
        for key in delta.removed { postings[key] = nil }
        for row in delta.snapshot.transactions where !row.isPending { postings[TransactionKey(row)] = row }
        accounts = delta.snapshot.accounts
        cursor = delta.nextCursor
    }
}

struct PlaidMatchReview {
    let cursor: String?
    let delta: PlaidDelta
    let unmapped: [FinancialAccount]
    var categoryHistory: PlaidDelta?
    var categoryProblem: String?
}

extension AppState {
    var canSync: Bool { hasConnection || plaid?.banks.contains(where: \.connected) == true }

    func loadPlaid(_ linked: PlaidWorkspace?) {
        plaid = linked?.directory
        plaidReceipts = linked?.receipts ?? [:]
        showPlaidPause()
        hasLegacyPlaid = linked?.hasLegacy ?? false
        plaidAccountIDs = linked?.accountIDs ?? [:]
        plaidFirstPosting = linked?.firstPosting ?? [:]
        plaidUnavailable = linked == nil
    }

    var plaidCoverage: PlaidCoverage {
        guard personalReady, let plaid else { return PlaidCoverage() }
        let paused = plaid.banks.filter { $0.manualSyncRequired == true }.map(\.id)
        let problems = Set(plaidProblems.keys).union(plaidRecovery.keys).union(plaidReviews.keys).union(paused)
        return PlaidCoverage(directory: plaid, accountIDs: plaidAccountIDs, firstPosting: plaidFirstPosting, problems: problems)
    }

    var bankHistoryStart: [String: Date] { plaidCoverage.historyStart }

    var bankPaused: Bool { plaid?.keychainPaused == true && plaid?.banks.contains(where: \.connected) == true }

    func resumePlaid() async {
        guard personalReady, bankPaused, !isBusy, bankHelper != nil else { return }
        _ = await performOperation(protectedAccess: true) { [self] in try await syncPlaid() }
    }

    static let plaidPause = "Bank checks paused. Sync manually to resume. Your existing links are saved."

    private func showPlaidPause() {
        // Keep bank-specific diagnostics and pending reviews intact.
        plaidProblems = plaidProblems.filter { $0.value != Self.plaidPause }
        guard let plaid, plaid.keychainPaused == true else { return }
        for bank in plaid.banks where bank.connected && plaidProblems[bank.id] == nil {
            plaidProblems[bank.id] = Self.plaidPause
        }
    }

    func savePlaid(_ directory: PlaidDirectory, in store: LedgerStore) throws {
        try Task.checkCancellation()
        guard personalReady, self.store === store else { throw CancellationError() }
        // Even if the ledger write fails, never retry a refused prompt in
        // this session. Only a committed retry may resume automatic reads.
        if directory.keychainPaused == true, plaid?.id == directory.id {
            plaid?.keychainPaused = true
            showPlaidPause()
        }
        try store.setSetting(JSONEncoder().encode(directory), for: PlaidDirectory.setting)
        plaid = directory.banks.isEmpty ? nil : directory
        showPlaidPause()
    }

    var plaidExchange: PlaidClient.Exchange {
        let helper = bankHelper
        return { data in
            guard let helper else { throw AppIssue.workspaceUnavailable }
            return try await helper.exchange(data)
        }
    }

    /// Revalidate the live workspace after the operation has acquired its slot.
    /// Bank configuration and credential changes remain noninteractive.
    private func requireUnlockedBankSession(_ generation: UInt64) throws {
        try Task.checkCancellation()
        guard session == generation, personalReady, store != nil, bankHelper != nil else {
            throw AppIssue.workspaceUnavailable
        }
    }

    func startPlaid(clientID: String = "", secret: String = "", environment: PlaidEnvironment, trialDetails: Bool = false) async -> URL? {
        guard bankHelper != nil, personalReady else { return nil }
        let generation = session
        var url: URL?
        let success = await performOperation(protectedAccess: true) { [self] in
            try requireUnlockedBankSession(generation)
            let identifier = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
            if environment == .sandbox {
                guard sandboxPreview == nil else { throw ProviderError.providerMessage("This Plaid connection does not match the selected workspace. Reopen Add Data and try again.") }
                let client = PlaidClient(profile: UUID(), environment: .sandbox, exchange: plaidExchange)
                let link = try await client.start(clientID: identifier, secret: key)
                try Task.checkCancellation()
                sandboxPreview = try PlaidSandbox(client: client, handle: link.id)
                url = link.url
                return
            }
            guard let store, !plaidUnavailable, !hasLegacyPlaid else { throw AppIssue.workspaceUnavailable }
            let existing = try PlaidDirectory.load(store)
            var directory = existing ?? PlaidDirectory(id: UUID(), server: nil, banks: [])
            guard directory.banks.allSatisfy(\.connected) else {
                throw ProviderError.providerMessage("Finish or cancel the pending sign-in before adding another bank.")
            }
            if existing != nil && (!identifier.isEmpty || !key.isEmpty) { throw ProviderError.providerMessage("This Plaid connection does not match the selected workspace. Reopen Add Data and try again.") }
            let client = try directory.client(using: plaidExchange)
            let link = try await client.start(clientID: existing == nil ? identifier : nil, secret: existing == nil ? key : nil, trialDetails: trialDetails)
            guard !directory.banks.contains(where: { $0.handle == link.id }) else { throw ProviderError.providerMessage("This Plaid connection already exists.") }
            directory.banks.append(.init(id: UUID(), handle: link.id, trialDetails: trialDetails ? true : nil))
            do { try savePlaid(directory, in: store) }
            catch {
                // The browser has not opened. This is still a pending link.
                try? await client.remove(linkID: link.id)
                throw error
            }
            url = link.url
        }
        return success && personalReady ? url : nil
    }

    private func pendingPlaidHandle(for environment: PlaidEnvironment) -> String? {
        switch environment {
        case .sandbox:
            guard let sandboxPreview, !sandboxPreview.connected else { return nil }
            return sandboxPreview.handle
        case .production:
            return plaid?.banks.first(where: { !$0.connected })?.handle
        }
    }

    // Launch Services can call SwiftUI's completion on a background queue.
    // Keep the callback itself nonisolated, even when the browser opens successfully.
    func plaidBrowserCompletion(for environment: PlaidEnvironment) -> @Sendable (Bool) -> Void {
        let openedSession = session
        let pending = pendingPlaidHandle(for: environment)
        return { @Sendable [weak self] accepted in
            guard !accepted, let pending else { return }
            Task { @MainActor [weak self] in
                guard let self, self.session == openedSession, self.personalReady,
                      self.pendingPlaidHandle(for: environment) == pending else { return }
                let action = environment == .sandbox ? "End test" : "Cancel link"
                self.errorMessage = "Stashed couldn’t open Plaid. If the sign-in tab is open, finish there. If no tab opened, check your default browser, choose “\(action)” and try again."
            }
        }
    }

    func updatePlaidCredentials(clientID: String, secret: String) async -> Bool {
        guard personalReady, let plaid, plaid.server == nil else { return false }
        let generation = session
        return await performOperation(protectedAccess: true) { [self] in
            try requireUnlockedBankSession(generation)
            try await plaid.client(using: plaidExchange).rotate(clientID: clientID.trimmingCharacters(in: .whitespacesAndNewlines),
                                                                secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
            try Task.checkCancellation()
            plaidProblems = [:]
            showPlaidPause()
            notice = "Plaid credentials updated on this Mac."
        }
    }

    func setPlaidAutomaticReads(_ enabled: Bool?) {
        guard personalReady, !isBusy, let store, var directory = plaid else { return }
        directory.automaticReads = enabled
        if enabled == false {
            for index in directory.banks.indices { directory.banks[index].checkAfterRefresh = nil }
        }
        do {
            try savePlaid(directory, in: store)
            schedulePlaidCatchUp()
        }
        catch { errorMessage = "Stashed could not save your bank refresh preference." }
    }

    func nextPlaidCheck(_ bank: PlaidDirectory.Bank, now: Date = .now) -> Date? {
        guard allowsBackgroundRead(bank), !defaults.bool(forKey: "disablePlaidScheduler") else { return nil }
        let regular: Date? = plaid?.automaticReads == true ? bank.periodicCheck : nil
        let initial = bank.delay(at: now).map { now.addingTimeInterval($0) }
        let followUp = bank.checkAfterRefresh.map { max($0, bank.retryAt ?? now) }
        return [regular, initial, followUp].compactMap { $0 }.min().map { max($0, bank.throttledUntil ?? now, now) }
    }

    private func allowsBackgroundRead(_ bank: PlaidDirectory.Bank) -> Bool {
        personalReady && store != nil && bankHelper != nil && !hasLegacyPlaid && !plaidUnavailable &&
            plaid?.server == nil && plaid?.automaticReads != false && plaid?.keychainPaused != true && bank.connected && bank.manualSyncRequired != true &&
            (plaidProblems[bank.id] == nil || bank.retryAt != nil || bank.categoryRetryAt != nil) && plaidRecovery[bank.id] == nil && plaidReviews[bank.id] == nil
    }

    func willCheckPlaid(_ bank: PlaidDirectory.Bank) -> Bool {
        allowsBackgroundRead(bank) && bank.delay() != nil
    }

    var plaidCatchUpPending: Bool { plaid?.banks.contains(where: { willCheckPlaid($0) }) == true }

    func cancelPlaidCatchUp() {
        plaidCatchUpGeneration &+= 1
        plaidCatchUpTask?.cancel()
        plaidCatchUpTask = nil
    }

    /// One cancellable timer, with independent persistent deadlines per connection.
    func schedulePlaidCatchUp() {
        cancelPlaidCatchUp()
        guard let directory = plaid else { return }
        let now = Date()
        let waits = directory.banks.compactMap { bank -> (UUID, TimeInterval)? in
            guard let deadline = nextPlaidCheck(bank, now: now) else { return nil }
            return (bank.id, max(1, deadline.timeIntervalSince(now)))
        }
        guard let delay = waits.map(\.1).min() else { return }
        let ids = Set(waits.filter { $0.1 <= delay + 1 }.map(\.0))
        let generation = plaidCatchUpGeneration, opened = session, profile = directory.id
        plaidCatchUpTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
                guard let self else { return }
                while self.isBusy { try await Task.sleep(for: .seconds(2)) }
                try Task.checkCancellation()
                guard self.plaidCatchUpGeneration == generation, self.session == opened,
                      self.plaid?.id == profile else { return }
                await self.checkPendingPlaid(ids)
                guard self.plaidCatchUpGeneration == generation, !Task.isCancelled else { return }
                self.plaidCatchUpTask = nil
                self.schedulePlaidCatchUp()
            } catch { return }
        }
    }

    func checkPendingPlaid(_ ids: Set<UUID>) async {
        guard !isBusy else { return }
        let generation = plaidCatchUpGeneration
        _ = await performOperation(automatic: true) { [self] in
            for id in ids {
                try Task.checkCancellation()
                guard generation == plaidCatchUpGeneration else { return }
                guard let bank = plaid?.banks.first(where: { $0.id == id }), allowsBackgroundRead(bank),
                      bank.retryAt ?? .distantPast <= Date(), bank.throttledUntil ?? .distantPast <= Date() else { continue }
                let periodic = plaid?.automaticReads == true && bank.periodicCheck <= Date()
                let afterRefresh = (bank.checkAfterRefresh ?? .distantFuture) <= Date()
                guard periodic || afterRefresh || willCheckPlaid(bank) else { continue }
                do { try await syncPlaidBank(id, mode: periodic ? .periodic : .followUp) }
                catch is PlaidKeychainError {
                    return
                }
                catch {
                    try Task.checkCancellation()
                    if plaid?.keychainPaused == true { throw error }
                    plaidProblems[id] = error.localizedDescription
                    if !(error is PlaidRetry) { notice = "A bank update needs attention. Open Add Data and select Plaid." }
                }
            }
        }
    }

    func updatePlaidPassword(_ password: String) {
        guard personalReady, !isBusy, let plaid, let server = plaid.server else { return }
        do {
            let value = password.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try PlaidClient(server: server, bearer: value, environment: .production)
            try plaid.password(value)
            errorMessage = nil
            plaidProblems = [:]
        } catch { errorMessage = error.localizedDescription }
    }

    func sandboxAction(remove: Bool = false) async {
        guard personalReady, var preview = sandboxPreview else { return }
        _ = await performOperation(protectedAccess: true) { [self] in
            do {
                if remove {
                    try await preview.client.remove(linkID: preview.handle)
                    try Task.checkCancellation()
                    sandboxPreview = nil
                    return
                }
                if !preview.connected {
                    guard try await preview.client.finish(linkID: preview.handle) else { throw Self.pendingSignIn }
                    try Task.checkCancellation()
                    preview.connected = true
                    sandboxPreview = preview
                }
                let delta = try await preview.client.sync(linkID: preview.handle, cursor: preview.cursor)
                try Task.checkCancellation()
                try preview.apply(delta)
                sandboxPreview = preview
            } catch PlaidHelperError.previewExpired {
                try Task.checkCancellation()
                sandboxPreview = nil
                throw PlaidHelperError.previewExpired
            }
        }
    }

    private static var pendingSignIn: ProviderError {
        .providerMessage("Finish signing in with Plaid in your browser, then try again.")
    }

    enum DetailAction { case begin, finish, cancel }

    func changeDetails(_ id: UUID, action: DetailAction) async -> URL? {
        guard personalReady, bankHelper != nil, !isBusy else { return nil }
        let generation = session
        var url: URL?
        let success = await performOperation(protectedAccess: true) { [self] in
            try requireUnlockedBankSession(generation)
            guard var directory = plaid, directory.server == nil, let store,
                  let index = directory.banks.firstIndex(where: { $0.id == id && $0.connected }) else {
                throw AppIssue.workspaceUnavailable
            }
            let bank = directory.banks[index]
            let client = try directory.client(using: plaidExchange)
            switch action {
            case .begin:
                switch try await client.upgrade(linkID: bank.handle) {
                case .signIn(let page):
                    url = page
                    directory.banks[index].pendingDetails = Date().addingTimeInterval(1800)
                case .ready:
                    directory.banks[index].trialDetails = true
                    directory.banks[index].pendingDetails = nil
                }
            case .finish:
                guard let expiration = bank.pendingDetails, expiration > Date(),
                      try await client.confirmUpgrade(linkID: bank.handle) else { throw Self.pendingSignIn }
                directory.banks[index].trialDetails = true
                directory.banks[index].pendingDetails = nil
            case .cancel:
                bankHelper?.invalidate()
                directory.banks[index].pendingDetails = nil
            }
            try requireUnlockedBankSession(generation)
            try savePlaid(directory, in: store)
        }
        guard success, personalReady, generation == session else { return nil }
        if action != .cancel && url == nil { await refreshPlaid(id, allowBankPrompt: false) }
        return url
    }

    func refreshPlaid(_ id: UUID, mapping: [String: String]? = nil, allowBankPrompt: Bool = true) async {
        guard personalReady, bankHelper != nil, !isBusy else { return }
        let opened = session
        _ = await performOperation(protectedAccess: true) { [self] in
            guard var directory = plaid, let store, let index = directory.banks.firstIndex(where: { $0.id == id }) else {
                throw AppIssue.workspaceUnavailable
            }
            let explicitSync = allowBankPrompt && directory.banks[index].connected && mapping == nil
            if !directory.banks[index].connected {
                let bank = directory.banks[index]
                do {
                    guard try await directory.client(using: plaidExchange).finish(linkID: bank.handle) else { throw Self.pendingSignIn }
                } catch let error as PlaidKeychainError {
                    directory.keychainPaused = true
                    try savePlaid(directory, in: store)
                    throw error
                } catch let error as PlaidHelperError {
                    try Task.checkCancellation()
                    plaidRecovery[id] = error
                    throw error
                }
                try Task.checkCancellation()
                directory.banks[index].connected = true
                directory.banks[index].title = "Linked bank"
                try savePlaid(directory, in: store)
            }
            try await syncPlaidBank(id, mapping: mapping, allowBankPrompt: explicitSync)
        }
        if session == opened, personalReady { schedulePlaidCatchUp() }
    }

    enum PlaidSyncMode { case manual, periodic, followUp }

    func syncPlaidBank(_ id: UUID, mapping: [String: String]? = nil, mode: PlaidSyncMode = .manual,
                       allowBankPrompt: Bool = false) async throws {
        guard personalReady, var directory = plaid, let store,
              let index = directory.banks.firstIndex(where: { $0.id == id && $0.connected }) else {
            throw AppIssue.workspaceUnavailable
        }
        let bank = directory.banks[index]
        guard bank.throttledUntil ?? .distantPast <= Date() else { throw PlaidRetry.throttled }
        directory.banks[index].lastAttempt = Date()
        if (bank.checkAfterRefresh ?? .distantFuture) <= Date() { directory.banks[index].checkAfterRefresh = nil }
        try savePlaid(directory, in: store)
        var replayDenial: PlaidKeychainError?
        do {
            try await readPlaidBank(id, mapping: mapping, mode: mode, allowBankPrompt: allowBankPrompt, replayDenial: &replayDenial)
        } catch ProviderError.plaidNotReady where bank.needsCatchUp {
            try Task.checkCancellation()
            // A completed sign-in can precede Plaid's first usable cursor.
            // Never advance the cursor or synthesize a successful sync here.
            directory.keychainPaused = nil
            directory.banks[index].retryAt = nil
            directory.banks[index].retryCount = nil
            directory.banks[index].recordCheck(followUp: mode == .followUp)
            try savePlaid(directory, in: store)
            plaidProblems[id] = nil
            plaidRecovery[id] = nil
        } catch {
            try Task.checkCancellation()
            if error is PlaidKeychainError || replayDenial != nil { directory.keychainPaused = true }
            // Account review, authentication errors and revocations must not
            // turn into unattended retries, including after the next unlock.
            if let reason = error as? PlaidRetry {
                directory.banks[index].retry(reason)
                plaidProblems[id] = reason.localizedDescription
            } else if !(error is PlaidKeychainError) {
                directory.banks[index].manualSyncRequired = true
                plaidProblems[id] = error.localizedDescription
            }
            try savePlaid(directory, in: store)
            if let replayDenial { throw replayDenial }
            throw error
        }
        // Successful incremental data is already committed. The declined
        // history replay still needs to stop this entire batch of reads.
        if let replayDenial { throw replayDenial }
        if mapping == nil && plaidReceipts[id]?.statusKnown == true && plaid?.automaticReads == true {
            try await checkMissingPay(id)
        }
    }

    private func readPlaidBank(_ id: UUID, mapping: [String: String]?, mode: PlaidSyncMode,
                               allowBankPrompt: Bool, replayDenial: inout PlaidKeychainError?) async throws {
        guard var directory = plaid, let store, let index = directory.banks.firstIndex(where: { $0.id == id && $0.connected }) else {
            throw AppIssue.workspaceUnavailable
        }
        let bank = directory.banks[index]
        let delta: PlaidDelta
        let cursor: String?
        let categoryHistory: PlaidDelta?
        var categoryProblem: String?
        var observation = PlaidReceipt()
        var categoryLimited = false
        if let mapping {
            guard let review = plaidReviews[id], Set(mapping.keys) == Set(review.unmapped.map(\.id)),
                  Set(mapping.values).count == mapping.count else { throw PlaidImportError.needsReview }
            delta = review.delta
            cursor = review.cursor
            categoryHistory = review.categoryHistory
            categoryProblem = review.categoryProblem
        } else {
            cursor = try await Self.background { try store.plaidCursor(linkID: bank.source) }
            if mode != .manual, bank.lastSync != nil, cursor == nil {
                throw PlaidImportError.staleCursor
            }
            let client = try directory.client(using: plaidExchange, background: mode != .manual)
            guard client.environment == .production else { throw ProviderError.providerMessage("This Plaid connection does not match the selected workspace. Reopen Add Data and try again.") }
            if directory.server == nil {
                do {
                    try Task.checkCancellation()
                    let status = try await client.status(linkID: bank.handle, manualSync: mode == .manual && allowBankPrompt)
                    observation = PlaidReceipt(success: status.success, failure: status.failure, attention: status.needsAttention)
                } catch let error as PlaidKeychainError { throw error }
                catch { try Task.checkCancellation() }
            }
            try Task.checkCancellation()
            do { delta = try await client.sync(linkID: bank.handle, cursor: cursor) }
            catch let error as PlaidHelperError {
                try Task.checkCancellation()
                plaidRecovery[id] = error
                throw error
            }
            // A normal sync never returns unchanged transactions. Read available
            // history once for older links. Only the live delta can advance the
            // cursor, introduce postings or retire them.
            if cursor != nil && bank.needsCategoryRefresh && (mode == .manual || (bank.categoryRetryAt ?? .distantPast) <= Date()) &&
                (bank.historyComplete || delta.historyComplete || mode != .followUp || bank.check == nil) {
                do {
                    categoryHistory = try await client.sync(linkID: bank.handle, cursor: nil)
                } catch PlaidRetry.throttled {
                    categoryHistory = nil
                    categoryProblem = "Category updates paused until Plaid’s cooldown ends."
                    categoryLimited = true
                } catch ProviderError.plaidNotReady {
                    categoryHistory = nil
                } catch let error as PlaidKeychainError {
                    categoryHistory = nil
                    replayDenial = error
                } catch {
                    try Task.checkCancellation()
                    // A failed historical read must not drop the incremental update.
                    categoryHistory = nil
                    categoryProblem = "New activity synced, but the earlier category update failed. " + error.localizedDescription
                }
            } else { categoryHistory = nil }
            // Applying a cached account mapping is not a Keychain retry.
            directory.keychainPaused = replayDenial == nil ? nil : true
        }
        try Task.checkCancellation()
        guard !delta.isSandbox else { throw ProviderError.providerMessage("This Plaid connection does not match the selected workspace. Reopen Add Data and try again.") }
        let choices = mapping ?? [:]
        let status = observation
        guard personalReady, self.store === store, plaid?.id == directory.id,
              plaid?.banks.contains(where: { $0.id == id && $0.handle == bank.handle }) == true,
              mode == .manual || allowsBackgroundRead(bank) else { throw CancellationError() }
        let changed: Bool
        do {
            changed = try await Self.background {
                try store.applyPlaid(delta, linkID: bank.source, expectedCursor: cursor, accountMapping: choices,
                                     categoryHistory: categoryHistory, observation: status)
            }
        } catch PlaidImportError.needsReview {
            try Task.checkCancellation()
            let existing = try await Self.background { try store.plaidMapping(linkID: bank.source) }
            let remaining = delta.snapshot.accounts.filter { existing[$0.id] == nil }
            if !remaining.isEmpty {
                plaidReviews[id] = PlaidMatchReview(cursor: cursor, delta: delta, unmapped: remaining,
                                                    categoryHistory: categoryHistory, categoryProblem: categoryProblem)
            }
            throw PlaidImportError.needsReview
        } catch PlaidImportError.staleCursor {
            plaidReviews[id] = nil
            throw PlaidImportError.staleCursor
        }
        directory.banks[index].syncedAccounts = Set(delta.snapshot.accounts.map(\.id))
        let updated = directory.banks[index]
        let receipt = try await Self.background { try store.plaidReceipt(linkID: bank.source) }
        try Task.checkCancellation()
        guard personalReady, self.store === store else { throw CancellationError() }
        if changed || bank.manualSyncRequired == true || plaidReceipts[id]?.revision != receipt?.revision {
            let (snapshot, edits, history, binding) = try await Self.background {
                (try store.snapshot(), try store.overlay(), try store.imports(), try PlaidWorkspace.accounts(for: updated, in: store))
            }
            let projection = try await preparedLedger(snapshot, overlay: edits)
            if !snapshot.accounts.contains(where: { $0.currency.uppercased() == currency }), let first = snapshot.accounts.first {
                currency = first.currency.uppercased()
            }
            plaidAccountIDs[id] = binding.ids
            plaidFirstPosting[id] = binding.first
            present(snapshot, overlay: edits, imports: history, preparation: projection)
        } else if bank.syncedAccounts != updated.syncedAccounts || plaidAccountIDs[id] == nil {
            let binding = try await Self.background { try PlaidWorkspace.accounts(for: updated, in: store) }
            plaidAccountIDs[id] = binding.ids
            plaidFirstPosting[id] = binding.first
        }
        try Task.checkCancellation()
        guard personalReady, self.store === store else { throw CancellationError() }
        plaidReceipts[id] = receipt
        directory.banks[index].lastSync = receipt?.committed ?? Date()
        directory.banks[index].retryAt = nil
        directory.banks[index].retryCount = nil
        directory.banks[index].throttledUntil = nil
        // An idle incremental page can omit the completion flag. The category
        // replay never imports missing postings, so it cannot establish coverage.
        let sameScope = bank.syncedAccounts == nil || bank.syncedAccounts == updated.syncedAccounts
        directory.banks[index].historyComplete = delta.historyComplete || (cursor != nil && bank.historyComplete && sameScope)
        if cursor == nil || categoryHistory?.historyComplete == true {
            directory.banks[index].categoryVersion = PlaidDirectory.categoryVersion
        }
        directory.banks[index].recordCheck(followUp: mode == .followUp)
        if categoryProblem != nil { directory.banks[index].categoryRetryAt = Date().addingTimeInterval(3600) }
        else if categoryHistory != nil || !directory.banks[index].needsCategoryRefresh || (bank.categoryRetryAt ?? .distantFuture) <= Date() {
            directory.banks[index].categoryRetryAt = nil
        }
        if categoryLimited { directory.banks[index].throttledUntil = directory.banks[index].categoryRetryAt }
        if receipt?.attention == true { directory.banks[index].manualSyncRequired = true }
        if let title = delta.snapshot.accounts.first?.institution { directory.banks[index].title = title }
        try savePlaid(directory, in: store)
        plaidReviews[id] = nil
        plaidRecovery[id] = nil
        plaidProblems[id] = categoryProblem ?? (directory.keychainPaused == true ? Self.plaidPause : nil)
        if bank.trialDetails == true, mode != .followUp, directory.server == nil, replayDenial == nil, !categoryLimited {
            do {
                let client = try directory.client(using: plaidExchange, background: mode != .manual)
                let aliases = try store.plaidMapping(linkID: bank.source).filter { updated.syncedAccounts?.contains($0.key) == true }
                let details = try await client.details(linkID: bank.handle, mapping: aliases, accounts: rawSnapshot.accounts)
                try Task.checkCancellation()
                guard personalReady, self.store === store, plaid?.banks.contains(where: { $0.id == id }) == true else { return }
                let saved = updateRecords { records in
                    let affected = Set(aliases.values)
                    records.incompleteDetails.subtract(affected)
                    if details.incomplete { records.incompleteDetails.formUnion(affected) }
                    for id in affected where records.linkedDebt.contains(id) && !details.terms.contains(where: { $0.accountID == id }) {
                        records.debts.removeAll { $0.accountID == id }
                        records.linkedDebt.remove(id)
                        records.detailsAsOf[id] = nil
                    }
                    for (account, items) in details.positions {
                        records.detailsAsOf[account] = .now
                        guard !records.positions.contains(where: { $0.accountID == account && !$0.linked }) else { continue }
                        records.positions.removeAll { $0.accountID == account }
                        records.positions.append(contentsOf: items)
                    }
                    for (account, events) in details.events { records.investmentActivity[account] = events }
                    for terms in details.terms {
                        let key = terms.accountID
                        guard records.linkedDebt.contains(key) || !records.debts.contains(where: { $0.accountID == key }) else { continue }
                        records.debts.removeAll { $0.accountID == key }
                        records.debts.append(terms)
                        records.detailsAsOf[key] = .now
                        records.linkedDebt.insert(key)
                    }
                }
                directory.banks[index].detailIssue = !saved || details.incomplete ? "Some investment or debt details are unavailable. Check the dates and terms before planning." : nil
            } catch {
                try Task.checkCancellation()
                guard personalReady, self.store === store else { return }
                let affected = plaidAccountIDs[id] ?? []
                updateRecords { records in
                    records.incompleteDetails.formUnion(affected)
                    records.debts.removeAll { affected.contains($0.accountID) && records.linkedDebt.contains($0.accountID) }
                    records.linkedDebt.subtract(affected)
                }
                directory.banks[index].detailIssue = "Transactions synced. Investment or debt details couldn’t refresh."
            }
            if directory.banks[index].detailIssue != bank.detailIssue { try savePlaid(directory, in: store) }
        }
        if payCheckTask == nil || payEvidenceDay != Calendar.current.startOfDay(for: reference) { schedulePayEvidence() }
        if changed { Task { await refreshReminders() } }
        if changed || (bank.needsCategoryRefresh && !directory.banks[index].needsCategoryRefresh) {
            scheduleLocalPurchaseCategories()
        }
    }

    /// Each Item owns its cursor. One unavailable bank cannot roll back or
    /// prevent the next bank from committing its own update.
    func syncPlaid(automatic: Bool = false) async throws {
        let ready = plaid?.banks.filter { bank in
            guard automatic else { return bank.connected }
            return allowsBackgroundRead(bank) && plaid?.automaticReads == true &&
                bank.periodicCheck <= Date() && (bank.throttledUntil ?? .distantPast) <= Date() &&
                !defaults.bool(forKey: "disablePlaidScheduler")
        } ?? []
        defer { if !Task.isCancelled { schedulePlaidCatchUp() } }
        // Only the opening status check may ask macOS for the shared vault
        // key. Never grant a second attempt to another bank, page or replay.
        let first = automatic ? nil : ready.first { ($0.throttledUntil ?? .distantPast) <= Date() }?.id
        var failures = 0
        for bank in ready {
            try Task.checkCancellation()
            let wasPaused = plaid?.keychainPaused == true
            do {
                try await syncPlaidBank(bank.id, mode: automatic ? .periodic : .manual, allowBankPrompt: bank.id == first)
            }
            catch let error as PlaidKeychainError {
                if automatic { return }
                throw error
            }
            catch {
                try Task.checkCancellation()
                if !wasPaused && plaid?.keychainPaused == true { throw error }
                if !automatic || !(error is PlaidRetry) { failures += 1 }
                plaidProblems[bank.id] = error.localizedDescription
            }
        }
        #if DEBUG
        if !automatic { await PersonalLedgerVerification.reportPay(self) }
        #endif
        if failures > 0 {
            throw ProviderError.providerMessage("Plaid updated \(ready.count - failures) of \(ready.count) bank links. Open Add Data and select Plaid to review the others.")
        }
        if !ready.isEmpty {
            if automatic { return }
            if !plaidProblems.isEmpty { notice = "A bank update needs attention. Open Add Data and select Plaid." }
            else if plaid?.banks.contains(where: \.needsCatchUp) == true { notice = "Some bank history or categories are still pending." }
            else if !automatic { notice = "Bank connections synchronized." }
        }
    }

    func disconnectPlaid(_ id: UUID, forget: Bool = false) async {
        guard personalReady, let store, var directory = plaid,
              let bank = directory.banks.first(where: { $0.id == id }) else { return }
        let generation = session
        _ = await performOperation(protectedAccess: true) { [self] in
            try requireUnlockedBankSession(generation)
            let client = try directory.client(using: plaidExchange)
            do {
                if forget {
                    guard plaidRecovery[id] != nil else { throw ProviderError.providerMessage("This Plaid connection does not match the selected workspace. Reopen Add Data and try again.") }
                    try await client.forgetUncertain(linkID: bank.handle)
                } else {
                    try await client.remove(linkID: bank.handle)
                }
            } catch let error as PlaidHelperError {
                try Task.checkCancellation()
                plaidRecovery[id] = error
                throw error
            }
            try Task.checkCancellation()
            directory.banks.removeAll { $0.id == id }
            try savePlaid(directory, in: store)
            try store.clearPlaidReceipt(linkID: bank.source)
            plaidReceipts[id] = nil
            plaidAccountIDs[id] = nil
            plaidFirstPosting[id] = nil
            plaidReviews[id] = nil
            plaidRecovery[id] = nil
            plaidProblems[id] = nil
            schedulePlaidCatchUp()
            if directory.banks.isEmpty { try directory.password(nil) }
            notice = forget ? "Local reference removed. Imported records remain available." :
                "Bank link removed. Imported records remain available."
        }
    }

    func removeLegacyPlaid() {
        guard personalReady, let store, !isBusy, hasLegacyPlaid else { return }
        do {
            try store.removeLegacyPlaidConnection()
            hasLegacyPlaid = false
        } catch { errorMessage = error.localizedDescription }
    }
}
