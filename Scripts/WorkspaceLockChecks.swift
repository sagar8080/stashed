import AppKit
import FinanceCore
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
              state.preferences.categories.isEmpty && state.preferences.lastSync == nil &&
              state.preferences.showMenuBalance == nil, "Locked state exposed preferences")
    try check(state.notice == nil && state.ledgerRequest == nil && state.statementSelection == nil, "Locked state exposed activity")
    try check(state.statementBatch.files.isEmpty && state.statementBatch.automatic == nil &&
              state.statementBatch.reusedAccountID == nil, "Locked state retained the statement queue or destination account")
    try check(state.statementAccountID == nil && state.purchaseMerchant.isEmpty && state.purchaseAmount.isEmpty,
              "Locked state retained an account or purchase selection")
    if !allowsDenialMessage { try check(state.errorMessage == nil, "An obsolete operation published an error") }
}

@main private enum WorkspaceLockChecks {
    @MainActor static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("fixture.sqlite")
        let key = Data(repeating: 143, count: 32)
        let account = FinancialAccount(id: "fixture", name: "Fixture checking", institution: "Fixture bank",
                                       kind: .checking, currency: "USD", balance: 100, asOf: Date())
        let posted = LedgerTransaction(id: "posted", accountID: account.id, date: Date(), merchant: "Fixture merchant",
                                       amount: -7, category: "Shopping")
        let original = LedgerSnapshot(accounts: [account], transactions: [posted])
        do {
            let seed = try LedgerStore(url: url, key: key)
            try seed.merge(original)
            // An earlier preferences document has no menu-balance field.
            try seed.setSetting(Data(#"{"budgets":[],"goals":[],"cards":[],"categories":{}}"#.utf8), for: "workspace.v1")
        }
        let suite = "com.stashed.workspace-lock-check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.setVolatileDomain(["personalWorkspace": true, "autoSync": false, "paymentReminders": false],
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.removePersistentDomain(forName: suite) }
        let opens = Mutex(0)
        let owner = OwnerCheck()
        let state = AppState(defaults: defaults, openStore: {
            opens.withLock { $0 += 1 }
            return try LedgerStore(url: url, key: key)
        }, ownerCheck: owner.evaluate)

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
        try check(state.preferences.showMenuBalance == nil, "An older ledger exposed the balance by default")
        try check(state.updatePreferences { $0.showMenuBalance = true }, "Could not opt in to the menu balance")
        guard let saved = try LedgerStore(url: url, key: key).setting("workspace.v1") else {
            throw Failure("Missing encrypted menu preference")
        }
        let savedPreferences = try JSONDecoder().decode(WorkspacePreferences.self, from: saved)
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
        state.lock()
        owner.reply = .allow
        let workspace = NSWorkspace.shared
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            await state.openPersonal()
            try check(state.isReady && state.snapshot == original, "Could not open the fixture before " + event.rawValue)
            try check(state.updatePreferences { $0.categories[AppState.rowKey(posted)] = posted.category },
                      "Could not save the fixture preference")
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
        state.lock()
        print("Passed denial, late completion, encrypted menu preference, denied import and handoff, reopen, workspace lock, and statement batch checks.")
    }
}
