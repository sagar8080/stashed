import Foundation
import FinanceCore
import FinanceIntegrations
import FinanceServices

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
        guard bankAccess != nil, !isSample, !isBusy, hasConnection, store != nil else { return }
        if automatic {
            guard defaults.object(forKey: "autoSync") as? Bool ?? true else { return }
            if let last = defaults.object(forKey: "lastAutoAttempt") as? Date, Date().timeIntervalSince(last) < 6 * 3600 { return }
        }
        _ = await performOperation(automatic: automatic) { [self] in
            defaults.set(Date(), forKey: "lastAutoAttempt")
            guard let address = try store?.bankAccessURL() else { hasConnection = false; return }
            try await sync(address: address)
        }
    }

    private func sync(address: String) async throws {
        guard let store else { throw AppIssue.workspaceUnavailable }
        let plan = SyncPlan(lastSync: preferences.lastSync, now: Date())
        let provider = try SimpleFINProvider(accessURL: address)
        for range in plan.ranges {
            let result = try await synchronizer.sync(provider: provider, store: store, from: range.start, to: range.end,
                                                     source: ImportSource(.sync, label: "SimpleFIN"))
            try Task.checkCancellation()
            apply(result)
            var saved = preferences
            saved.lastSync = range.end
            try store.saveWorkspace(saved)
            preferences = saved
            if !result.accounts.contains(where: { $0.currency.uppercased() == currency }), let first = result.accounts.first {
                currency = first.currency.uppercased()
            }
        }
        present(rawSnapshot, imports: try await Self.background { try store.imports() })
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
