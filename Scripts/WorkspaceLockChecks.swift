import AppKit
import FinanceCore
import FinanceServices
import FinanceStorage
import Foundation
import LocalAuthentication
import Synchronization
@testable import Stashed

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw Failure(message) }
}

@MainActor private func wait(for message: String, until ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while !ready() {
        guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for " + message) }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor private final class OwnerCheck {
    enum Reply { case deny, cancel, hold, allow }
    var reply = Reply.deny
    private(set) var held: CheckedContinuation<Bool, Never>?

    func evaluate(_ context: LAContext) async throws -> Bool {
        switch reply {
        case .deny: return false
        case .cancel: throw LAError(.userCancel)
        case .allow: return true
        case .hold: return await withCheckedContinuation { held = $0 }
        }
    }

    func release(_ accepted: Bool = true) {
        held?.resume(returning: accepted)
        held = nil
    }
}

@MainActor private func assertLocked(_ state: AppState, authenticating: Bool = false, allowsDenialMessage: Bool = false) throws {
    try check(state.isLocked && !state.isReady && !state.isSample, "Personal workspace became visible")
    try check(state.isBusy == authenticating && !state.hasConnection && !state.showingAddData, "Unexpected operation in locked state")
    try check(state.snapshot == LedgerSnapshot(), "Locked state exposed ledger data")
    try check(state.preferences.budgets.isEmpty && state.preferences.goals.isEmpty && state.preferences.cards.isEmpty &&
              state.preferences.lastSync == nil && state.preferences.showMenuBalance == nil, "Locked state exposed preferences")
    try check(state.overlay == LedgerOverlay() && state.hiddenTransactions.isEmpty && state.suggestedTransfers.isEmpty &&
              state.imports.isEmpty && state.query.isEmpty, "Locked state exposed edits, history or a search")
    try check(state.notice == nil && state.ledgerRequest == nil && state.statementSelection == nil, "Locked state exposed activity")
    try check(state.statementBatch.files.isEmpty && state.statementBatch.automatic == nil &&
              state.statementBatch.reusedAccountID == nil, "Locked state retained the statement queue or destination account")
    try check(state.statementAccountID == nil && state.purchaseMerchant.isEmpty && state.purchaseAmount.isEmpty,
              "Locked state retained an account or purchase selection")
    try check(state.pendingRecoveryKey == nil && state.keyProtection == nil, "Locked state retained the recovery key or key details")
    if !allowsDenialMessage { try check(state.errorMessage == nil, "An obsolete operation published an error") }
}

@main private enum WorkspaceLockChecks {
    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("ledger.sqlite")
        let key = Data(repeating: 143, count: 32)
        let account = FinancialAccount(id: "fixture", name: "Fixture checking", institution: "Fixture bank",
                                       kind: .checking, currency: "USD", balance: 100, asOf: Date())
        let posted = LedgerTransaction(id: "posted", accountID: account.id, date: Date(), merchant: "Fixture merchant",
                                       amount: -7, category: "Shopping")
        let original = LedgerSnapshot(accounts: [account], transactions: [posted])
        do {
            let seed = try LedgerStore(url: url, key: key)
            try seed.merge(original)
        }
        let suite = "com.stashed.workspace-lock-check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.setVolatileDomain(["personalWorkspace": true, "autoSync": false, "paymentReminders": false],
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.removePersistentDomain(forName: suite) }
        // Each reveal of the ledger key counts as one opening of the encrypted store.
        // The fixture predates the keyring, so the first unlock also migrates it.
        let opens = Mutex(0)
        let owner = OwnerCheck()
        let device = TestingKeyProtector(onReveal: { opens.withLock { $0 += 1 } })
        let vault = LedgerVault(location: .init(folder: folder), device: device, legacy: .init(read: { key }, delete: {}))
        let state = AppState(defaults: defaults, vault: vault, models: ModelLibrary(directory: nil), ownerCheck: owner.evaluate)

        await state.start()
        try assertLocked(state)
        for denial in [OwnerCheck.Reply.deny, .cancel] {
            owner.reply = denial
            await state.openPersonal()
            try assertLocked(state, allowsDenialMessage: true)
            try check(state.errorMessage != nil, "Authentication denial went unreported")
            try check(opens.withLock { $0 } == 0, "Accessed the store before successful authentication")
        }

        owner.reply = .hold
        let lateAuthentication = Task { await state.openPersonal() }
        try await wait(for: "pending owner authentication") { owner.held != nil }
        try check(opens.withLock { $0 } == 0, "Accessed the store during pending authentication")
        state.lock()
        try assertLocked(state)
        owner.release()
        await lateAuthentication.value
        try assertLocked(state)
        try check(opens.withLock { $0 } == 0, "A stale authentication result opened the store")

        owner.reply = .allow
        await state.openPersonal()
        try check(state.isReady && state.snapshot == original, "A fresh unlock failed to restore the fixture ledger")
        try check(state.pendingRecoveryKey != nil && !state.recoveryConfirmed,
                  "Migrating the earlier ledger did not present a new recovery key")
        try check(FileManager.default.fileExists(atPath: vault.location.keyring.path), "Migration did not write the keyring")
        try check(state.preferences.showMenuBalance == nil, "An older ledger exposed the balance by default")
        try check(state.updatePreferences { $0.showMenuBalance = true }, "Could not opt in to the menu balance")
        let savedPreferences = try LedgerStore(url: url, key: key).workspace()
        try check(savedPreferences.showMenuBalance == true, "Menu preference was not saved in the encrypted ledger")
        let started = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let lateImport = Task {
            await state.importData {
                started.withLock { $0 = true }
                guard release.wait(timeout: .now() + 10) == .success else { throw Failure("The held import timed out") }
                let late = LedgerTransaction(id: "late", accountID: account.id, date: posted.date,
                                             merchant: "Late fixture purchase", amount: -23, category: "Dining")
                return LedgerSnapshot(accounts: [account], transactions: [late])
            }
        }
        try await wait(for: "pending statement read") { started.withLock { $0 } }
        state.lock()
        try assertLocked(state)
        // An obsolete import must also leave a newer, still-pending authentication alone.
        owner.reply = .hold
        let freshUnlock = Task { await state.openPersonal() }
        try await wait(for: "fresh owner authentication") { owner.held != nil }
        release.signal()
        let imported = await lateImport.value
        try check(!imported, "A cancelled import reported success")
        try assertLocked(state, authenticating: true)
        try check(opens.withLock { $0 } == 1, "The late import reopened the locked store")
        owner.release()
        await freshUnlock.value
        try check(state.isReady && !state.isLocked && state.snapshot == original, "Reopen included obsolete statement data")
        try check(state.preferences.showMenuBalance == true, "Unlock did not restore the encrypted menu preference")
        try check(opens.withLock { $0 } == 2, "Fresh unlock did not reopen the encrypted ledger")
        let openStore = state.store
        state.lock()
        try check(openStore != nil && (try? openStore?.snapshot()) == nil, "Locking left the old store readable")
        try checkBankCredentialMove(url: url, key: key)
        owner.reply = .allow
        let workspace = NSWorkspace.shared
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            await state.openPersonal()
            try check(state.isReady && state.snapshot == original, "Could not open the fixture before " + event.rawValue)
            try check(state.setCategory(posted.category, for: posted), "Could not save the fixture edit")
            state.openLedger(transaction: posted)
            state.addStatement(forAccountID: account.id)
            state.addStatements(["winter.pdf", "spring.pdf"].map { folder.appendingPathComponent($0) })
            state.statementBatch.reusedAccountID = account.id
            try check(state.statementBatch.isBatch, "Could not stage the statement queue")
            state.purchaseAmount = "19"
            state.purchaseMerchant = "Fixture merchant"
            state.notice = "Fixture activity"
            // Exercise this process's registered callbacks without putting the Mac or its display to sleep.
            workspace.notificationCenter.post(name: event, object: workspace)
            try await wait(for: event.rawValue) { state.isLocked }
            try assertLocked(state)
        }
        state.openSample()
        let previousOpens = opens.withLock { $0 }
        let readerCalls = Mutex(0)
        owner.reply = .hold
        let deniedImport = Task {
            await state.importData {
                readerCalls.withLock { $0 += 1 }
                return original
            }
        }
        try await wait(for: "sample-to-personal import authentication") { owner.held != nil }
        guard let purchase = ShoppingHandoff(message: ["action": "compare", "amount": "8.75",
                                                       "category": "Shopping", "merchant": "fixture.example"]) else {
            throw Failure("Invalid purchase fixture")
        }
        state.openPurchase(purchase.url)
        try check(state.purchaseAmount.isEmpty, "Purchase intent appeared during a pending workspace switch")
        owner.release(false)
        let accepted = await deniedImport.value
        try check(!accepted && state.isSample && state.errorMessage != nil, "Denied import left the sample workspace")
        try check(readerCalls.withLock { $0 } == 0, "The importer read statement data despite authentication denial")
        try check(opens.withLock { $0 } == previousOpens, "Denied import opened the personal store")
        owner.reply = .allow
        await state.openPersonal()
        try check(state.isReady && !state.isSample && state.snapshot == original, "Fresh personal switch failed")
        try check(state.destination != .shopping && state.purchaseAmount.isEmpty && state.purchaseMerchant.isEmpty,
                  "A purchase queued during the denied switch was replayed")
        try await checkStatementBatch(state: state, folder: folder)
        try await checkLedgerEditing(state: state, owner: owner, account: account, folder: folder)
        try await checkReview(state: state) {
            state.lock()
            owner.reply = .allow
            await state.openPersonal()
        }
        state.lock()
        print("Passed denial, late completion, encrypted menu preference, store wipe on lock, bank credential move, denied import and handoff, reopen, workspace lock, statement batch, ledger editing, and review checks.")
    }
}

/// Bank credentials an earlier release kept in the login Keychain move into the encrypted ledger,
/// and the Keychain copy is deleted.
@MainActor private func checkBankCredentialMove(url: URL, key: Data) throws {
    let address = "https://user:fixture-secret@bridge.example/simplefin"
    let keychain = Mutex<String?>(address)
    let legacy = LegacyBankAccess(read: { keychain.withLock { $0 } }, delete: { keychain.withLock { $0 = nil } })
    let store = try LedgerStore(url: url, key: key)
    let moved = try AppState.bankConnection(in: store, legacy: legacy)
    try check(moved, "Moved bank credentials did not connect")
    let saved = try store.bankAccessURL()
    try check(saved == address, "Bank credentials did not move into the ledger")
    try check(keychain.withLock { $0 } == nil, "The Keychain copy of the bank credentials was kept")
    let reconnected = try AppState.bankConnection(in: store, legacy: legacy)
    try check(reconnected, "The ledger's own bank credentials were not found")
    let withoutSync = try AppState.bankConnection(in: store, legacy: nil)
    try check(!withoutSync, "Tests without bank sync reported a connection")
    try store.setBankAccessURL(nil)
    store.close()
}

/// Edits, splits, transfers, rules, hand entry and undo, through the app state and back from the encrypted ledger.
@MainActor private func checkLedgerEditing(state: AppState, owner: OwnerCheck, account: FinancialAccount, folder: URL) async throws {
    owner.reply = .allow
    if !state.personalReady { await state.openPersonal() }
    try check(state.personalReady, "Could not open the personal workspace for editing")
    let before = state.snapshot.transactions
    let day = Date()
    let savings = FinancialAccount(id: "editing-savings", name: "Editing savings", institution: "Fixture bank",
                                   kind: .savings, currency: "USD", balance: 50, asOf: day)
    let rows = [
        LedgerTransaction(id: "edit-costco", accountID: account.id, date: day, merchant: "COSTCO WHSE", amount: -150, category: "Shopping"),
        LedgerTransaction(id: "edit-out", accountID: account.id, date: day, merchant: "Online transfer", amount: -50, category: "Other"),
        LedgerTransaction(id: "edit-in", accountID: savings.id, date: day, merchant: "Deposit", amount: 50, category: "Other"),
    ]
    let imported = await state.importData(origin: ImportSource(.statement, label: "editing.csv")) {
        LedgerSnapshot(accounts: [savings], transactions: rows)
    }
    try check(imported, "The editing fixture did not import")
    guard let batch = state.imports.first, batch.source.label == "editing.csv", batch.exclusiveCount == 3 else {
        throw Failure("The import was not recorded in the ledger's history")
    }
    func shown(_ id: String) -> [LedgerTransaction] { state.snapshot.transactions.filter { ($0.splitParentID ?? $0.id) == id } }
    try check(shown("edit-out").first?.category == "Transfer" && shown("edit-in").first?.transferPeer != nil,
              "A clear transfer between the person's accounts was not matched")

    let costco = try shown("edit-costco").first.unwrap("Missing the imported purchase")
    try check(state.setSplit([SplitLine(category: "Groceries", amount: -110), SplitLine(category: "Household", amount: -40)], for: costco),
              "Could not split the purchase")
    try check(!state.setSplit([SplitLine(category: "Groceries", amount: -1), SplitLine(category: "Household", amount: -1)], for: costco),
              "A split that doesn't add up was saved")
    state.errorMessage = nil
    let household = try shown("edit-costco").last.unwrap("Missing a split line")
    try check(state.setCategory("Home", for: household), "Could not recategorize one split line")
    try check(shown("edit-costco").map(\.category) == ["Groceries", "Home"], "Split lines did not show their categories")
    let outflow = try shown("edit-out").first.unwrap("Missing the outflow")
    try check(state.setHidden(true, for: outflow), "Could not hide a transaction")
    try check(state.hiddenTransactions.map(\.id) == ["edit-out"] && shown("edit-in").first?.category == "Other",
              "Hiding one side did not end the transfer")
    try check(state.saveRules([CategoryRule(pattern: "deposit", category: "Savings")]), "Could not save a rule")
    try check(shown("edit-in").first?.category == "Savings", "A rule did not apply to existing transactions")

    let added = await state.addTransaction(accountID: account.id, date: day, merchant: "Farmers market", amount: -12,
                                           category: "Groceries", note: "cash")
    try check(added, "Could not add a transaction by hand")
    let cash = try state.snapshot.transactions.first { $0.merchant == "Farmers market" }.unwrap("The hand-entered transaction is missing")
    try check(cash.note == "cash" && state.isHandEntered(cash) && !state.isHandEntered(household), "Hand entry was not recognized")
    let deleted = await state.deleteTransaction(cash)
    try check(deleted, "Could not delete the hand-entered transaction")
    try check(!state.snapshot.transactions.contains { $0.merchant == "Farmers market" }, "The deleted transaction is still shown")

    let export = folder.appendingPathComponent("export.csv")
    try state.exportCSV(state.snapshot.transactions, to: export)
    let exported = try Data(contentsOf: export)
    try check(exported.starts(with: [0xEF, 0xBB, 0xBF]) && String(decoding: exported, as: UTF8.self).contains("Groceries"),
              "The CSV export is missing rows")

    // Edits live in the encrypted ledger: locking clears them from memory, unlocking brings them back.
    state.lock()
    try assertLocked(state)
    owner.reply = .allow
    await state.openPersonal()
    try check(shown("edit-costco").map(\.category) == ["Groceries", "Home"] && state.hiddenTransactions.map(\.id) == ["edit-out"] &&
              state.overlay.rules.count == 1, "Edits did not survive locking")

    let summary = try await state.undoImport(batch.id).unwrap("Could not undo the import")
    try check(summary.removedTransactions == 3 && summary.removedAccounts == 1, "Undo removed the wrong rows")
    try check(state.snapshot.transactions == before && state.overlay.splits.isEmpty &&
              !state.overlay.edits.keys.contains { $0.transactionID.hasPrefix("edit-") }, "Undo left rows or edits behind")
    try check(state.saveRules([]), "Could not clear the rules")
}

private extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw Failure(message) }
        return self
    }
}
