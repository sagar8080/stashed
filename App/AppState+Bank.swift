import Foundation
import FinanceCore
import FinanceIntegrations
import FinanceServices
import FinanceStorage

/// The SimpleFIN connection and its periodic sync.
extension AppState {
    func connect(token: String) async -> Bool {
        guard bankAccess != nil, !isLocked else { return false }
        return await performOperation { [self] in
            try await activatePersonal()
            guard let store else { throw AppIssue.workspaceUnavailable }
            if let existing = try store.bankAccessURL() {
                hasConnection = true
                try await sync(address: existing)
                return
            }
            let address = try await SimpleFINProvider.claim(setupToken: token)
            try Task.checkCancellation()
            try store.setBankAccessURL(address)
            hasConnection = true
            preferences.lastSync = nil
            try await sync(address: address)
        }
    }

    func synchronize(automatic: Bool = false) async {
        guard bankAccess != nil || bankHelper != nil, !isSample, !isBusy, canSync, store != nil else { return }
        let last = defaults.object(forKey: "lastAutoAttempt") as? Date ?? .distantPast
        let refreshSimpleFIN = hasConnection && (!automatic || Date().timeIntervalSince(last) >= 21600) && (!automatic || (defaults.object(forKey: "autoSync") as? Bool ?? true))
        let refreshPlaid = plaid?.banks.contains(where: \.connected) == true && (!automatic || plaid?.automaticReads == true)
        guard refreshSimpleFIN || refreshPlaid else { return }
        _ = await performOperation(automatic: automatic, protectedAccess: !automatic && refreshPlaid) { [self] in
            if refreshSimpleFIN { defaults.set(Date(), forKey: "lastAutoAttempt") }
            var problems = [String]()
            if refreshSimpleFIN {
                do {
                    if let address = try store?.bankAccessURL() { try await sync(address: address) } else { hasConnection = false }
                } catch {
                    try Task.checkCancellation()
                    problems.append(error.localizedDescription)
                }
            }
            if refreshPlaid {
                do { try await syncPlaid(automatic: automatic) }
                catch let denial as PlaidKeychainError where bankPaused {
                    try Task.checkCancellation()
                    if !automatic { notice = denial.localizedDescription }
                }
                catch {
                    try Task.checkCancellation()
                    problems.append(error.localizedDescription)
                }
            }
            if !problems.isEmpty { throw ProviderError.providerMessage(problems.joined(separator: "\n")) }
        }
    }

    private func sync(address: String) async throws {
        try await sync(provider: try SimpleFINProvider(accessURL: address), label: "SimpleFIN", lastSync: preferences.lastSync) { [self] store, end in
            var saved = preferences
            saved.lastSync = end
            try store.saveWorkspace(saved)
            preferences = saved
        }
    }

    /// One provider's sync: plans the date ranges from its own last sync and records each finished range.
    func sync(provider: any FinancialDataProvider, label: String, lastSync: Date?,
              record: (LedgerStore, Date) throws -> Void) async throws {
        guard let store else { throw AppIssue.workspaceUnavailable }
        let plan = SyncPlan(lastSync: lastSync, now: Date())
        for range in plan.ranges {
            let result = try await synchronizer.sync(provider: provider, store: store, from: range.start, to: range.end,
                                                     source: ImportSource(.sync, label: label))
            try Task.checkCancellation()
            let edits = overlay
            let projection = try await preparedLedger(result, overlay: edits)
            present(result, preparation: projection)
            scheduleLocalPurchaseCategories()
            try record(store, range.end)
            if !result.accounts.contains(where: { $0.currency.uppercased() == currency }), let first = result.accounts.first {
                currency = first.currency.uppercased()
            }
        }
        updateImportHistory(try await Self.background { try store.imports() })
        defaults.set(plan.now, forKey: "lastAutoAttempt")
        if plan.isComplete { notice = "Accounts synchronized." }
        else {
            let through = (plan.ranges.last?.end ?? plan.now).formatted(date: .abbreviated, time: .omitted)
            notice = "History synchronized through \(through). Another sync will continue the import."
        }
        await refreshReminders()
    }

    func disconnect() {
        guard bankAccess != nil, isReady, !isLocked, !isSample, !isBusy, let store else { return }
        do {
            try store.setBankAccessURL(nil)
            hasConnection = false
            updatePreferences { $0.lastSync = nil }
            notice = "SimpleFIN disconnected. Imported records are available locally."
        } catch { errorMessage = error.localizedDescription }
    }
}
