import Foundation
import LocalAuthentication
import FinanceServices

/// Recovery keys, backups and restores for the personal ledger.
extension AppState {
    /// Opens the ledger on a Mac that can't use its device key, then seals a new one for this Mac.
    func openPersonal(recoveryKey text: String) async -> Bool {
        guard let key = parseRecoveryKey(text) else { return false }
        return await performOperation(protectedAccess: true) { try await self.activatePersonal(recoveryKey: key) }
    }

    /// Records that the recovery key is stored. This also removes the key that earlier releases kept in Keychain.
    @discardableResult
    func confirmRecoveryKey() async -> Bool {
        guard personalReady else { return false }
        let vault = self.vault
        return await performOperation(protectedAccess: true) { [self] in
            try await Self.background { try vault.confirmRecoveryKey() }
            recoveryConfirmed = true
            pendingRecoveryKey = nil
        }
    }

    /// Reuse only the biometric session that opened this exact workspace.
    /// Never obtain a fresh interactive credential for a management operation.
    func replaceRecoveryKey() async {
        guard personalReady, !isBusy, let store else { return }
        guard let authentication = unlockedAuthentication, authentication.context.interactionNotAllowed else {
            errorMessage = "Recovery key unchanged. This action requires a workspace opened with Touch ID."
            return
        }
        let generation = session
        _ = await performOperation(protectedAccess: true) { [self] in
            guard personalReady, generation == session, self.store === store else { throw CancellationError() }
            let vault = self.vault
            do {
                let key = try await Self.background { try vault.replaceRecoveryKey(authentication: authentication) }
                try Task.checkCancellation()
                guard personalReady, generation == session, self.store === store else { throw CancellationError() }
                recoveryConfirmed = false
                pendingRecoveryKey = key
            } catch is LAError {
                throw KeyringError.authenticationRequired
            } catch KeyringError.recoveryRequired {
                throw KeyringError.authenticationRequired
            }
        }
    }

    /// Returns nil when the text isn't a well-formed recovery key.
    func verifyRecoveryKey(_ text: String) async -> Bool? {
        guard personalReady, let key = parseRecoveryKey(text) else { return nil }
        let vault = self.vault
        do { return try await Self.background { try vault.verify(recoveryKey: key) } }
        catch { errorMessage = error.localizedDescription; return nil }
    }

    func exportBackup(to destination: URL) async {
        guard personalReady, let store else { return }
        let vault = self.vault
        _ = await performOperation(protectedAccess: true) { [self] in
            try await Self.background { try vault.exportBackup(from: store, to: destination) }
            notice = "Backup saved. Restoring it needs the recovery key you have now."
        }
    }

    /// Replaces the personal ledger with a backup. The ledger it replaces is kept beside it on this Mac.
    func restoreBackup(from backup: URL, recoveryKey text: String) async -> Bool {
        guard !isBusy, let key = parseRecoveryKey(text) else { return false }
        if !isSample { lock() }
        let vault = self.vault
        return await performOperation(protectedAccess: true) { [self] in
            try await openWorkspace { try vault.restore(backup: backup, recoveryKey: key) }
            notice = "Backup restored. The ledger it replaced is kept in Stashed’s data folder."
        }
    }

    private func parseRecoveryKey(_ text: String) -> RecoveryKey? {
        do { return try RecoveryKey(text: text) }
        catch { errorMessage = error.localizedDescription; return nil }
    }
}
