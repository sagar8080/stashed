import AppKit
import FinanceCore
import FinanceIntegrations
import FinanceIntelligence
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
    private(set) var count = 0
    private(set) var held: CheckedContinuation<Bool, Never>?

    func evaluate(_ context: LAContext) async throws -> Bool {
        count += 1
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
    try check(state.unlockedAuthentication == nil, "Unlock authority survived lock")
    try check(state.isLocked && !state.isReady && !state.isSample, "Personal workspace became visible")
    try check(state.isBusy == authenticating && !state.hasConnection && !state.showingAddData, "Unexpected operation in locked state")
    try check(state.plaid == nil && !state.canSync && state.sandboxPreview == nil && state.plaidReviews.isEmpty && state.plaidProblems.isEmpty && state.plaidRecovery.isEmpty, "Locked state allowed a Plaid connection")
    try check(state.plaidAccountIDs.isEmpty && state.plaidFirstPosting.isEmpty && state.bankHistoryStart.isEmpty,
              "Locked state retained linked account history")
    try check(state.plaidCatchUpTask == nil && !state.plaidCatchUpPending, "Bank completion timer survived lock")
    try check(state.snapshot == LedgerSnapshot(), "Locked state exposed ledger data")
    try check(state.health.accounts.isEmpty && state.health.unconfirmedTransfers == 0,
              "Locked state retained health details from a previous workspace")
    try check(state.journal == nil && state.deferredDocuments.isEmpty && state.failedStatements.isEmpty &&
              !state.readingStatements && state.lastStatementGroup == nil, "Locked state retained statement evidence")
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
        try await checkLedgerPreparation(defaults: defaults, vault: vault)
        try check(opens.withLock { $0 } == 0, "Preparing the synthetic ledger touched the encrypted store")
        let bank = SyntheticBankConnection()
        let state = AppState(defaults: defaults, vault: vault, bankHelper: bank,
                             models: ModelLibrary(directory: nil), ownerCheck: owner.evaluate)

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
        try check(state.isReady && state.rawSnapshot == original && state.snapshot == EconomicLedger(snapshot: original).presented.snapshot, "A fresh unlock failed to restore the fixture ledger")
        try check(state.pendingRecoveryKey != nil && !state.recoveryConfirmed,
                  "Migrating the earlier ledger did not present a new recovery key")
        try check(FileManager.default.fileExists(atPath: vault.location.keyring.path), "Migration did not write the keyring")
        try check(state.preferences.showMenuBalance == nil, "An older ledger exposed the balance by default")
        try check(state.updatePreferences { $0.showMenuBalance = true }, "Could not opt in to the menu balance")
        try check(state.mayShowMenuBalance, "An explicit menu balance opt-in was ignored")
        state.workspaceHidden = true
        try check(!state.mayShowMenuBalance, "Screen sharing exposed the menu balance")
        state.workspaceHidden = false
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
        try check(state.isReady && !state.isLocked && state.rawSnapshot == original && state.snapshot == EconomicLedger(snapshot: original).presented.snapshot, "Reopen included obsolete statement data")
        try check(state.preferences.showMenuBalance == true, "Unlock did not restore the encrypted menu preference")
        try check(opens.withLock { $0 } == 2, "Fresh unlock did not reopen the encrypted ledger")
        let unlocks = owner.count
        try check(state.unlockedAuthentication?.context.interactionNotAllowed == true, "Unlock context can prompt a second time")
        owner.reply = .deny
        await state.openPersonal()
        await state.replaceRecoveryKey()
        try check(state.pendingRecoveryKey != nil && owner.count == unlocks, "Recovery rotation requested another authentication")
        let openStore = state.store
        state.lock()
        try check(openStore != nil && (try? openStore?.snapshot()) == nil, "Locking left the old store readable")
        try checkBankCredentialMove(url: url, key: key)
        owner.reply = .allow
        let workspace = NSWorkspace.shared
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification,
                      NSWorkspace.sessionDidResignActiveNotification] {
            await state.openPersonal()
            try check(state.isReady && state.rawSnapshot == original && state.snapshot == EconomicLedger(snapshot: original).presented.snapshot, "Could not open the fixture before " + event.rawValue)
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
        try check(!state.cloudModelsAllowed, "Cloud models enabled for sample data")
        let lifetime = OverviewReport(snapshot: state.snapshot, currency: state.currency, ending: state.throughToday,
                                      calendar: .current, allTime: true)
        try check(lifetime.allEntries.count == state.ledgerEntries(allTime: true).count &&
                  lifetime.allEntries.count > state.periodTransactions.count, "Ledger restricted all-time activity to one month")
        try check(lifetime.balanceHistory.last?.amount == state.currentWorth && lifetime.balanceHistory.count > 6,
                  "Overview omitted earlier reports or changed the current balance")
        try check(lifetime.comparisons.values.first?.closing == state.currentWorth &&
                  lifetime.lifetime?.netActivity == lifetime.allEntries.filter { !$0.isPending }.reduce(Decimal.zero) { $0 + $1.amount },
                  "All-time cash flow or balance check disagrees with the ledger")
        let monthly = OverviewReport(snapshot: state.snapshot, currency: state.currency, ending: state.throughToday, calendar: .current)
        for month in monthly.months {
            let transferRows = OverviewLedgerScope.flow(.netTransfers, nil).entries(in: monthly, month: month)
            let entries = (monthly.entries[month.date] ?? []).filter { !$0.isPending }
            try check(monthly.comparisons[month.date]?.closing == month.closing &&
                      monthly.cashFlows[month.date]?.netActivity == entries.reduce(Decimal.zero) { $0 + $1.amount } &&
                      transferRows == entries.filter { SpendingCategory.isTransfer($0.category) },
                      "Monthly balance or transfer drill-down crossed a period boundary")
            guard let detail = monthly.transferDetails[month.date] else { throw Failure("Missing transfer breakdown") }
            let grouped = (detail.linked + detail.unpaired).flatMap {
                OverviewLedgerScope.transfer($0.id).entries(in: monthly, month: month)
            }
            try check(detail.net == monthly.cashFlows[month.date]?.netTransfers &&
                      grouped.map { TransactionKey($0).rowKey }.sorted() == transferRows.map { TransactionKey($0).rowKey }.sorted(),
                      "Transfer groups omitted or repeated a ledger entry")
        }
        state.destination = .overview
        try check(!state.overviewMonthly, "Overview defaulted to a month")
        state.showOverview(month: state.reference)
        try check(state.overviewMonthly, "Month drill-down lost its period")
        state.openLedger(flow: .spending, allTime: true)
        try check(state.transactionsAllTime && !state.overviewMonthly, "Transaction drill-down lost its scope")
        state.destination = .today
        state.ledgerRequest = nil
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
        try check(state.isReady && !state.isSample && state.rawSnapshot == original && state.snapshot == EconomicLedger(snapshot: original).presented.snapshot, "Fresh personal switch failed")
        try check(state.destination != .shopping && state.purchaseAmount.isEmpty && state.purchaseMerchant.isEmpty,
                  "A purchase queued during the denied switch was replayed")
        try await checkAutomaticIntake(state: state, folder: folder)
        try await checkStatementBatch(state: state, folder: folder)
        try await checkLedgerEditing(state: state, owner: owner, account: account, folder: folder)
        try await checkReview(state: state) {
            state.lock()
            owner.reply = .allow
            await state.openPersonal()
        }
        state.lock()
        owner.reply = .allow
        await state.openPersonal()
        try await checkForesight(state: state) {
            owner.reply = .allow
            await state.openPersonal()
        }
        try await checkPlaidLock(state: state, owner: owner, defaults: defaults)
        try await checkManagedBank(state, owner: owner, bank: bank, defaults: defaults)
        state.lock()
        print("Passed Plaid browser callbacks and pending sign-in recovery, bank link isolation and lock, denial, late completion, encrypted menu preference, store wipe on lock, bank credential move, denied import and handoff, reopen, workspace lock, statement batch, ledger editing, review, and foresight checks.")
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

/// No network or real Keychain. Sandbox entries must never reach the
/// personal store, even after an account is connected and the app reopens.
@MainActor private func checkPlaidLock(state: AppState, owner: OwnerCheck, defaults: UserDefaults) async throws {
    owner.reply = .allow
    if !state.personalReady { await state.openPersonal() }
    let store = try state.store.unwrap("The personal ledger is not open")
    let before = try store.snapshot()
    let history = try store.imports().count
    let origin = URL(string: "https://server.example")!
    let password = String(repeating: "Z", count: 43)
    let service = try PlaidClient(server: origin, bearer: password, environment: .sandbox)
    let production = try PlaidClient(server: origin, bearer: password, environment: .production)
    let handle = String(repeating: "X", count: 43)
    try check((try? PlaidSandbox(client: production, handle: handle)) == nil, "Accepted a live client in Sandbox")
    var preview = try PlaidSandbox(client: service, handle: handle)
    let account = FinancialAccount(id: "test", name: "Simulated", institution: "Fixture",
        kind: .checking, currency: "USD", balance: 8, asOf: .now)
    let row = LedgerTransaction(id: "test-row", accountID: account.id, date: .now, merchant: "Demo",
                                amount: -2, category: "Other")
    let update = PlaidDelta(snapshot: LedgerSnapshot(accounts: [account], transactions: [row]),
                            suffixes: [:], removed: [], nextCursor: "one", isSandbox: true)
    try preview.apply(update)
    try preview.apply(update)
    try check(preview.postings.count == 1 && preview.accounts.count == 1, "Sandbox replay doubled test activity")
    state.sandboxPreview = preview
    let unchanged = try store.snapshot()
    let imports = try store.imports().count
    try check(unchanged.accounts == before.accounts && unchanged.transactions == before.transactions &&
              unchanged.balances == before.balances && imports == history && !state.canSync,
              "Sandbox changed the personal workspace")
    let banks = [PlaidDirectory.Bank(id: UUID(), handle: handle, connected: true),
                 PlaidDirectory.Bank(id: UUID(), handle: String(repeating: "Y", count: 43), connected: true)]
    let directory = PlaidDirectory(id: UUID(), server: origin, banks: banks)
    let data = try JSONEncoder().encode(directory)
    try check(!String(decoding: data, as: UTF8.self).contains(password), "Server password in portable metadata")
    try store.setSetting(data, for: PlaidDirectory.setting)
    state.lock()
    try assertLocked(state)
    try check(!String(describing: defaults.dictionaryRepresentation()).contains(password), "Stored a server password in defaults")
    await state.openPersonal()
    try check(state.canSync && state.plaid?.banks.map(\.source) == banks.map(\.source) &&
              state.sandboxPreview == nil, "Lost production links or restored Sandbox data")
    let current = try state.store.unwrap("Missing reopened store")
    let empty = PlaidDirectory(id: directory.id, server: origin, banks: [])
    try current.setSetting(JSONEncoder().encode(empty), for: PlaidDirectory.setting)
    try current.setSetting(Data("quarantined".utf8), for: "bank.plaid.connection.v1")
    state.lock()
    await state.openPersonal()
    try check(state.hasLegacyPlaid && !state.canSync, "Direct credentials were reactivated")
    state.removeLegacyPlaid()
    try check(!state.hasLegacyPlaid, "Legacy credentials were retained after explicit removal")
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
    let identity = try (state.overlay.splits[costco.ledgerKey]?.last?.identity).unwrap("Missing a stable split identity")
    try check(state.setCategory("Home", for: household), "Could not recategorize one split line")
    try check(shown("edit-costco").map(\.category) == ["Groceries", "Home"], "Split lines did not show their categories")
    let outflow = try shown("edit-out").first.unwrap("Missing the outflow")
    let revision = state.ledgerRevision
    let notes = [costco.ledgerKey: TransactionEdit(note: "  Supplies  "), outflow.ledgerKey: TransactionEdit(note: " Reserve ")]
    try check(state.setEdits(notes) && state.ledgerRevision == revision + 1, "A batch edit did not publish exactly once")
    let persisted = try state.store?.overlay()
    try check(state.overlay == persisted && state.overlay.splits[costco.ledgerKey]?.last?.identity == identity &&
              shown("edit-costco").allSatisfy { $0.note == "Supplies" } && shown("edit-out").first?.note == "Reserve",
              "A batch edit lost split identity or differed from committed values")
    try check(state.setEdits(notes) && state.ledgerRevision == revision + 1, "An unchanged edit rebuilt the ledger")
    try check(state.setEdits(notes.mapValues { _ in TransactionEdit() }), "Could not clear the batch edits")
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

private final class PurchaseCategoryFixture: MerchantCategorizing {
    let engine: Engine
    let batchSize = 8
    let requests = Mutex<[CategorizationRequest]>([])
    init(_ engine: Engine) { self.engine = engine }
    func answers(for request: CategorizationRequest) async throws -> [ModelAnswer] {
        requests.withLock { $0.append(request) }
        return request.items.map { ModelAnswer(key: $0.key, category: "Dining", confidence: .high) }
    }
}

private final class SyntheticBankConnection: BankConnection {
    enum Reply: Sendable { case normal, waiting, login, complete }
    let reply = Mutex(Reply.normal)
    let calls = Mutex<[String]>([])
    let silentReads = Mutex<[Bool]>([])
    let cancelBankPassword = Mutex(false)
    let invalidations = Mutex(0)
    let interruptNextProductionFinish = Mutex(false)
    let enrichHistory = Mutex(false)
    private let scripted = Mutex<[Int: Data]>([:])
    func respond(on step: Int, with json: String) {
        let index = calls.withLock { $0.count } + step
        scripted.withLock { $0[index] = Data(json.utf8) }
    }
    func invalidate() { invalidations.withLock { $0 += 1 } }

    func exchange(_ data: Data) async throws -> Data {
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        guard let action = fields["action"], let environment = fields["environment"] else { throw Failure("Missing action") }
        silentReads.withLock { $0.append(fields["interaction"] == "silent") }
        if action == "status" {
            if fields["interaction"] == "manualSync", cancelBankPassword.withLock({ $0 }) {
                return Data(#"{"error":"KEYCHAIN_CANCELLED"}"#.utf8)
            }
            return Data(#"{"needsAttention":false}"#.utf8)
        }
        let step = calls.withLock { $0.append(environment + "-" + action); return $0.count }
        if action != "start" && action != "rotate" && (fields["clientID"] != nil || fields["secret"] != nil) {
            throw Failure("Credentials sent again")
        }
        if let response = scripted.withLock({ $0.removeValue(forKey: step) }) { return response }
        let handle = String(repeating: "x", count: 43)
        switch action {
        case "upgrade", "confirmUpgrade":
            guard fields["interaction"] == "trialDetails", fields["handle"] == handle else { throw Failure("Missing consent") }
            return action == "upgrade" ? Data(#"{"url":"https://secure.plaid.com/hl/test"}"#.utf8) : Data(#"{"ready":true}"#.utf8)
        case "wealth":
            guard fields["interaction"] == "silent" else { throw Failure("Interactive detail sync") }
            return Data(#"{"incomplete":false,"terms":[]}"#.utf8)
        case "start":
            guard fields["clientID"] != nil, fields["secret"] != nil else { throw Failure("Missing credentials") }
            return try JSONEncoder().encode(["link_id": handle, "url": "https://secure.plaid.com/hl/test"])
        case "finish":
            guard fields["handle"] == handle else { throw Failure("Sign-in handle changed") }
            if environment == "production", interruptNextProductionFinish.withLock({ pending in
                defer { pending = false }
                return pending
            }) {
                return Data(#"{"error":"KEYCHAIN_INTERACTION"}"#.utf8)
            }
            return Data(#"{"ready":true}"#.utf8)
        case "accounts":
            return Data(#"""
                {"item":{"item_id":"\#(handle)","institution_name":"Simulated Credit Union"},
                 "accounts":[{"account_id":"fake","name":"Checking","mask":"9286","type":"depository","subtype":"checking",
                              "balances":{"current":29.25,"iso_currency_code":"USD"}}]}
                """#.utf8)
        case "sync":
            switch reply.withLock({ $0 }) {
            case .waiting: return Data(#"{"error":"PRODUCT_NOT_READY"}"#.utf8)
            case .login: return Data(#"{"error":"ITEM_LOGIN_REQUIRED"}"#.utf8)
            case .complete:
                return Data(#"{"added":[],"removed":[],"modified":[],"next_cursor":"saved","has_more":false,"transactions_update_status":"HISTORICAL_UPDATE_COMPLETE"}"#.utf8)
            case .normal: break
            }
            if fields["cursor"] == "saved" {
                return Data(#"{"added":[],"removed":[],"modified":[],"next_cursor":"saved","has_more":false}"#.utf8)
            }
            if enrichHistory.withLock({ $0 }) {
                return Data(#"""
                    {"added":[{"account_id":"fake","name":"Synthetic Test","amount":10.75,"transaction_id":"one",
                               "iso_currency_code":"USD","date":"2026-01-05","pending":false,
                               "personal_finance_category":{"primary":"FOOD_AND_DRINK","detailed":"FOOD_AND_DRINK_GROCERIES","confidence_level":"HIGH"}}],
                     "removed":[],"modified":[],"next_cursor":"historical","has_more":false,
                     "transactions_update_status":"HISTORICAL_UPDATE_COMPLETE"}
                    """#.utf8)
            }
            return Data(#"""
                {"added":[{"account_id":"fake","name":"Synthetic Test","amount":10.75,"transaction_id":"one",
                           "iso_currency_code":"USD","date":"2026-01-05","pending":false,"transaction_code":"purchase"}],
                 "removed":[],"modified":[],"next_cursor":"saved","has_more":false,
                 "transactions_update_status":"HISTORICAL_UPDATE_COMPLETE"}
                """#.utf8)
        case "rotate", "remove": return Data("{}".utf8)
        default: throw Failure("Unexpected operation")
        }
    }
}

// Launch Services may report success or failure on a worker queue. Exercise the
// exact callback passed to SwiftUI without opening a browser or making a request.
private func browserReply(_ accepted: Bool, to completion: @escaping @Sendable (Bool) -> Void) async {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .userInitiated).async {
            dispatchPrecondition(condition: .notOnQueue(.main))
            completion(accepted)
            DispatchQueue.main.async { done.resume() }
        }
    }
}

@MainActor private func checkManagedBank(_ state: AppState, owner: OwnerCheck, bank: SyntheticBankConnection,
                                          defaults: UserDefaults) async throws {
    let id = UUID().uuidString, secret = UUID().uuidString
    let prior = state.rawSnapshot
    let preview = await state.startPlaid(clientID: id, secret: secret, environment: .sandbox)
    try check(preview != nil && state.plaid == nil, "No isolated preview")
    state.errorMessage = nil
    let previewReply = state.plaidBrowserCompletion(for: .sandbox)
    await browserReply(false, to: previewReply)
    try await wait(for: "Sandbox browser failure") { state.errorMessage?.contains("End test") == true }
    state.errorMessage = nil
    await state.sandboxAction()
    try check(state.sandboxPreview?.postings.count == 1 && state.rawSnapshot == prior, "Sandbox leaked into the ledger")
    await state.sandboxAction(remove: true)
    let setupUnlocks = owner.count
    owner.reply = .deny
    state.errorMessage = nil
    let link = await state.startPlaid(clientID: id, secret: secret, environment: .production)
    try check(owner.count == setupUnlocks, "Linking asked for a second authentication")
    owner.reply = .allow
    let pending = try state.plaid?.banks.first.unwrap("No pending sign-in")
    guard let pending else { throw Failure("No link") }
    try check(link != nil && !pending.connected && state.plaid?.server == nil, "Setup did not select local service")
    let metadata = try JSONEncoder().encode(state.plaid)
    for value in [id, secret] {
        try check(metadata.range(of: Data(value.utf8)) == nil && !String(describing: defaults.dictionaryRepresentation()).contains(value),
                  "Stashed kept a developer credential")
    }
    let requests = bank.calls.withLock { $0 }
    try check(requests.filter { $0 == "production-start" }.count == 1, "Production sign-in started more than once")
    let browser = state.plaidBrowserCompletion(for: .production)
    await browserReply(true, to: browser)
    try check(state.errorMessage == nil && state.plaid?.banks.first?.connected == false,
              "Opening the browser failed or counted as a completed sign-in")
    await browserReply(false, to: previewReply)
    try check(state.errorMessage == nil, "Expired preview interfered with Production")
    await browserReply(false, to: browser)
    try await wait(for: "Production browser failure") { state.errorMessage?.contains("Cancel link") == true }
    state.lock()
    try assertLocked(state)
    await state.openPersonal()
    await browserReply(false, to: browser)
    try check(state.errorMessage == nil && state.plaid?.banks.count == 1 &&
              state.plaid?.banks.first?.id == pending.id && state.plaid?.banks.first?.handle == pending.handle &&
              state.plaid?.banks.first?.connected == false && bank.calls.withLock { $0 } == requests,
              "Reopening lost the pending sign-in, contacted Plaid, or accepted a stale browser callback")
    let lateReply = state.plaidBrowserCompletion(for: .production)
    let beforeFinish = state.rawSnapshot
    bank.interruptNextProductionFinish.withLock { $0 = true }
    await state.refreshPlaid(pending.id)
    let message = try state.errorMessage.unwrap("Keychain interruption was hidden")
    try check(message.contains("macOS") && message.contains("Keychain") &&
              !message.localizedCaseInsensitiveContains("login Keychain is locked") &&
              !message.localizedCaseInsensitiveContains("unlock your login Keychain"),
              "Keychain interaction failure was misdiagnosed")
    try check(state.plaid?.banks.count == 1 && state.plaid?.banks.first?.id == pending.id &&
              state.plaid?.banks.first?.handle == pending.handle && state.plaid?.banks.first?.connected == false &&
              state.plaidRecovery.isEmpty && state.rawSnapshot == beforeFinish &&
              bank.calls.withLock { $0 } == requests + ["production-finish"],
              "Keychain interruption changed the pending link, offered forgetting, or imported data")
    state.errorMessage = nil
    let cloud = PurchaseCategoryFixture(.claude)
    state.testEngine = cloud
    defer { state.testEngine = nil }
    bank.reply.withLock { $0 = .waiting }
    await state.refreshPlaid(pending.id)
    try check(state.plaidCatchUpTask != nil && state.plaidCatchUpPending && state.plaidProblems.isEmpty &&
              state.plaid?.banks.first?.lastSync == nil && state.rawSnapshot == beforeFinish,
              "Bank not ready was treated as an error or a finished import")
    state.cancelPlaidCatchUp()
    bank.reply.withLock { $0 = .normal }
    await state.checkPendingPlaid([pending.id])
    await browserReply(false, to: lateReply)
    try check(state.errorMessage == nil && state.plaidRecovery.isEmpty && state.plaid?.banks.count == 1 &&
              state.plaid?.banks.first?.id == pending.id && state.plaid?.banks.first?.handle == pending.handle &&
              state.plaid?.banks.first?.connected == true && bank.calls.withLock { $0 } == requests +
              ["production-finish", "production-finish", "production-accounts", "production-sync", "production-accounts", "production-sync"],
              "Retry restarted the sign-in, lost the original link or accepted a late browser callback")
    try check(state.plaid?.banks.first?.historyComplete == true && state.rawSnapshot.transactions.count == prior.transactions.count + 1,
              "Bank sync did not commit exactly one row")
    await state.localPurchaseTask?.value
    let unidentified = try state.rawSnapshot.transactions.first { $0.merchant == "Synthetic Test" }.unwrap("Missing synthetic charge")
    try check(state.plaidCoverage.linked == [unidentified.accountID] && state.bankHistoryStart == [unidentified.accountID: unidentified.date],
              "Synced history included an unrelated account or missed the bank's first posting")
    try check(unidentified.category == "Unclassified purchases" && cloud.requests.withLock { $0.isEmpty },
              "Missing category sent to a cloud engine or silently classified")
    let device = PurchaseCategoryFixture(.appleOnDevice)
    state.testEngine = device
    try check(state.setPrivateMerchant(true, for: unidentified), "Could not mark merchant private")
    await state.categorizePlaidPurchases()
    try check(device.requests.withLock { $0.isEmpty }, "Private merchant reached an automatic model")
    try check(state.setPrivateMerchant(false, for: unidentified), "Could not restore fixture merchant")
    state.scheduleLocalPurchaseCategories()
    await state.localPurchaseTask?.value
    let local = try state.snapshot.transactions.first { $0.ledgerKey == unidentified.ledgerKey }.unwrap("Missing local purchase")
    try check(local.category == "Dining" && local.economicKind == .expense && state.localCategory(for: local) != nil &&
              state.rawSnapshot.transactions.contains(unidentified) && device.requests.withLock { $0.count == 1 },
              "Local categorization failed or changed a source posting")
    try check(state.setCategory("Coffee", for: local), "Manual preference failed")
    try check(state.snapshot.transactions.first { $0.ledgerKey == local.ledgerKey }?.category == "Coffee",
              "Local estimate overrode a user choice")
    try check(state.setCategory(nil, for: local), "Could not clear fixture override")
    // An older directory has a live cursor and a previous category version. An idle
    // incremental response may omit the history status. Refresh without replacing the cursor.
    var legacy = try state.plaid.unwrap("Missing directory")
    let store = try state.store.unwrap("Missing test store")
    guard var unavailable = legacy.banks.first else { throw Failure("Missing linked bank") }
    unavailable.syncedAccounts = []
    let inactive = try PlaidWorkspace.accounts(for: unavailable, in: store)
    try check(inactive.ids.isEmpty && inactive.first.isEmpty, "A formerly linked account still appeared in the latest bank read")
    state.plaid?.banks[0].historyComplete = false
    try check(state.plaidCoverage.collecting == [unidentified.accountID] && state.bankHistoryStart.isEmpty,
              "An incomplete Plaid sync established estimated history")
    legacy.banks[0].categoryVersion = PlaidDirectory.categoryVersion - 1
    legacy.banks[0].syncedAccounts = nil
    try store.setSetting(JSONEncoder().encode(legacy), for: PlaidDirectory.setting)
    state.loadPlaid(try PlaidWorkspace.load(store))
    try check(state.bankHistoryStart == [unidentified.accountID: unidentified.date], "Existing database mapping was lost on directory upgrade")
    bank.enrichHistory.withLock { $0 = true }
    let beforeRefresh = bank.calls.withLock { $0.count }
    try check(state.plaidCatchUpPending, "An older category version was not eligible for completion")
    await state.checkPendingPlaid([pending.id])
    let liveCursor = try store.plaidCursor(linkID: pending.source)
    await state.localPurchaseTask?.value
    try check(state.snapshot.transactions.first { $0.ledgerKey == unidentified.ledgerKey }?.category == "Groceries" &&
              device.requests.withLock { $0.count == 1 }, "A local estimate replaced a newly supplied bank category")
    try check(liveCursor == "saved" && state.plaid?.banks.first?.needsCategoryRefresh == false &&
              state.plaid?.banks.first?.historyComplete == true &&
              state.rawSnapshot.transactions.first(where: { $0.merchant == "Synthetic Test" })?.category == "Groceries" &&
              state.rawSnapshot.transactions.count == prior.transactions.count + 1 &&
              bank.calls.withLock { $0.count } == beforeRefresh + 4,
              "Older bank's category refresh changed the live cursor, missed history or duplicated activity")
    try await checkPendingHistory(state, bank: bank, id: pending.id)
    try await checkSharedBankKeychain(state, bank: bank)
    let count = bank.calls.withLock { $0.count }
    let closes = bank.invalidations.withLock { $0 }
    state.lock()
    try assertLocked(state)
    try check(bank.invalidations.withLock { $0 } > closes, "Bank channel survived lock")
    await state.openPersonal()
    try check(state.plaid?.banks.first?.connected == true && state.bankHistoryStart == [unidentified.accountID: unidentified.date] &&
              bank.calls.withLock { $0.count } == count,
              "Losing the bank or reading without opt-in")
    defaults.removeObject(forKey: "lastAutoAttempt")
    state.setPlaidAutomaticReads(true)
    await state.synchronize(automatic: true)
    try check(bank.calls.withLock { $0.count } == count, "A fresh link inherited an unrelated provider's schedule")
    state.plaid?.banks[0].lastSync = .distantPast
    defaults.set(Date(), forKey: "lastAutoAttempt")
    await state.synchronize(automatic: true)
    try check(state.plaid?.banks.first?.historyComplete == true &&
              bank.calls.withLock { $0.count } == count + 2 && state.rawSnapshot.transactions.count == prior.transactions.count + 1,
              "Unexpected refresh or duplicate posting")
    let receipt = try state.plaidReceipts[pending.id].unwrap("Missing commit receipt")
    try check(receipt.bankSuccess == nil && !receipt.statusKnown, "A local sync invented an upstream timestamp")
    let beforeTrial = bank.calls.withLock { $0.count }
    await state.trialRefresh(pending.id, confirmed: false)
    try check(bank.calls.withLock { $0.count } == beforeTrial, "Unconfirmed refresh reached the helper")
    bank.respond(on: 1, with: "{}")
    await state.trialRefresh(pending.id, confirmed: true)
    await state.trialRefresh(pending.id, confirmed: true)
    try check(bank.calls.withLock { $0.filter { $0 == "production-trialRefresh" }.count } == 1 &&
              state.plaid?.banks.first?.refreshCooldown != nil, "Trial cooldown failed")
    try check(state.plaid?.banks.first?.checkAfterRefresh != nil, "Refresh lost its delayed feed check")
    state.plaid?.banks[0].checkAfterRefresh = .distantPast
    let beforeFollowUp = bank.calls.withLock { $0.count }
    await state.checkPendingPlaid([pending.id])
    await state.checkPendingPlaid([pending.id])
    try check(state.plaid?.banks.first?.checkAfterRefresh == nil &&
              bank.calls.withLock { Array($0.dropFirst(beforeFollowUp)) } == ["production-accounts", "production-sync"] &&
              bank.silentReads.withLock { $0.suffix(2).allSatisfy { $0 } }, "Follow-up failed or repeated a refresh")
    let clock = Date()
    var delayed = pending
    for seconds in [60, 300, 900, 3600, 21600] {
        delayed.retry(.offline, now: clock)
        let wait = delayed.periodicCheck.timeIntervalSince(clock)
        try check(wait >= Double(seconds) && wait <= Double(seconds) * 1.11, "Transient retry exceeded budget")
    }
    delayed.retry(.throttled, now: clock)
    try check(delayed.periodicCheck >= clock.addingTimeInterval(3600), "Throttling was ignored")
    let originalCount = state.rawSnapshot.transactions.count
    let beforeCancel = bank.invalidations.withLock { $0 }
    let upgrade = await state.changeDetails(pending.id, action: .begin)
    try check(upgrade?.host == "secure.plaid.com" && state.plaid?.banks.first?.trialDetails != true, "Upgrade enabled details before consent")
    _ = await state.changeDetails(pending.id, action: .cancel)
    try check(state.plaid?.banks.first?.pendingDetails == nil, "Cancelled upgrade retained app authorization")
    _ = await state.changeDetails(pending.id, action: .begin)
    try check(bank.invalidations.withLock { $0 } > beforeCancel, "Cancel retained the helper authorization")
    bank.cancelBankPassword.withLock { $0 = true }
    _ = await state.changeDetails(pending.id, action: .finish)
    bank.cancelBankPassword.withLock { $0 = false }
    try check(state.plaid?.banks.first?.trialDetails == true && state.plaid?.banks.count == 1 &&
              state.plaid?.banks.first?.handle == pending.handle && state.rawSnapshot.transactions.count == originalCount &&
              bank.calls.withLock { $0.last } == "production-wealth", "Upgrade changed link, duplicated entries or skipped the details request")
    bank.respond(on: 1, with: #"{"ready":true}"#)
    bank.cancelBankPassword.withLock { $0 = true }
    let noBrowser = await state.changeDetails(pending.id, action: .begin)
    bank.cancelBankPassword.withLock { $0 = false }
    try check(noBrowser == nil && state.plaid?.banks.first?.pendingDetails == nil &&
              state.plaid?.banks.first?.trialDetails == true && state.plaid?.banks.count == 1 &&
              state.rawSnapshot.transactions.count == originalCount && bank.calls.withLock { $0.last } == "production-wealth",
              "Ready details opened another sign-in or skipped a silent refresh")
    let holdingsAccounts = #"""
        {"item":{"item_id":"\#(pending.handle)","institution_name":"Simulated Credit Union"},
         "accounts":[{"account_id":"fake","name":"Checking","mask":"9286","type":"depository","subtype":"checking",
                      "balances":{"current":29.25,"iso_currency_code":"USD"}},
                     {"account_id":"trial-fund","name":"Trial Fund","mask":"7623","type":"investment","subtype":"brokerage",
                      "balances":{"current":80,"iso_currency_code":"USD"}}]}
        """#
    let details = #"""
        {"incomplete":false,"portfolio":{"securities":[{"security_id":"fund","ticker_symbol":"FIXTURE"}],
          "holdings":[{"account_id":"trial-fund","security_id":"fund","iso_currency_code":"USD","institution_price_as_of":"2025-01-31","quantity":4,"institution_price":20,"institution_value":80,"cost_basis":65}]},
          "trades":[{"account_id":"trial-fund","investment_transaction_id":"fixture-dividend","date":"2025-01-10",
            "type":"cash","subtype":"dividend","iso_currency_code":"USD","amount":-2.50,"security_id":"fund"}]}
        """#
    for _ in 0..<2 {
        bank.respond(on: 1, with: holdingsAccounts)
        bank.respond(on: 3, with: details)
        await state.refreshPlaid(pending.id)
        let funds = state.records.positions.filter { $0.symbol == "FIXTURE" }
        try check(funds.count == 1 && funds.first?.gain == 15 && state.rawSnapshot.transactions.count == originalCount,
                  "A repeated bank read duplicated a holding, lost its cost or posted a trade to the cash ledger")
        let events = state.records.investmentActivity[funds[0].accountID]
        try check(events?.count == 1 && events?.first?.cash == 2.50, "A mapped dividend was lost or counted twice")
    }
    let changeUnlocks = owner.count
    owner.reply = .deny
    let rotated = await state.updatePlaidCredentials(clientID: id, secret: UUID().uuidString)
    try check(rotated, "Could not rotate credentials")
    await state.disconnectPlaid(pending.id)
    try check(owner.count == changeUnlocks, "Rotation or disconnect requested a second authentication")
    owner.reply = .allow
    try check(state.plaid == nil && bank.calls.withLock { $0.last } == "production-remove", "Bank remained connected")
    try check(state.plaidAccountIDs.isEmpty && state.bankHistoryStart.isEmpty, "Disconnected bank was still treated as synced")
    try check(state.rawSnapshot.transactions.count == prior.transactions.count + 1, "Disconnect discarded history")
}

@MainActor private func checkSharedBankKeychain(_ state: AppState, bank: SyntheticBankConnection) async throws {
    var links = try state.plaid.unwrap("Missing linked profile")
    let primary = links.banks[0]
    let second = PlaidDirectory.Bank(id: UUID(), handle: String(repeating: "z", count: 43), connected: true)
    links.banks[0].historyComplete = false
    links.banks[0].categoryVersion = PlaidDirectory.categoryVersion - 1
    links.banks.append(second)
    links.automaticReads = true
    let store = try state.store.unwrap("Missing check store")
    try store.setSetting(JSONEncoder().encode(links), for: PlaidDirectory.setting)
    state.loadPlaid(try PlaidWorkspace.load(store))
    state.cancelPlaidCatchUp()
    let ids: Set<UUID> = [primary.id, second.id]
    let original = state.rawSnapshot
    let start = bank.calls.withLock { $0.count }
    bank.respond(on: 1, with: #"{"error":"KEYCHAIN_DENIED"}"#)
    await state.checkPendingPlaid(ids)
    try check(state.bankPaused && bank.silentReads.withLock { $0.last == true }, "Automatic Keychain access allowed UI")
    try check(!state.plaidCatchUpPending && state.plaidProblems.count == 2 &&
              state.plaidRecovery.isEmpty && state.rawSnapshot == original &&
              bank.calls.withLock { $0.count } == start + 1, "A declined Keychain read prompted again on a sibling link")
    state.lock()
    try assertLocked(state)
    await state.openPersonal()
    await state.checkPendingPlaid(ids)
    try await state.syncPlaid(automatic: true)
    try check(state.plaid?.automaticReads == true && !state.plaidCatchUpPending &&
              state.plaidProblems[second.id]?.contains("Sync") == true && bank.calls.withLock { $0.count } == start + 1,
              "Unlock reset a shared Keychain refusal or changed the automatic sync preference")

    let beforePrompt = bank.silentReads.withLock { $0.count }
    bank.cancelBankPassword.withLock { $0 = true }
    await state.synchronize()
    bank.cancelBankPassword.withLock { $0 = false }
    try check(state.bankPaused && state.errorMessage == nil && state.notice?.contains("cancelled") == true &&
              bank.silentReads.withLock { Array($0.dropFirst(beforePrompt)) == [false] } &&
              state.rawSnapshot == original && bank.calls.withLock { $0.count } == start + 1,
              "A cancelled password led to a second bank request, modal alert or ledger change")
    state.notice = nil

    // Failure on page two must stop a whole manual batch, without acknowledging
    // the first page, requesting earlier history or opening the second bank.
    let activeStore = try state.store.unwrap("Missing reopened check store")
    bank.respond(on: 2, with: #"{"added":[],"modified":[],"removed":[],"next_cursor":"partial","has_more":true}"#)
    bank.respond(on: 3, with: #"{"error":"KEYCHAIN_CANCELLED"}"#)
    await state.synchronize()
    try check(state.bankPaused && state.errorMessage == nil && state.notice?.contains("cancelled") == true,
              "A cancelled manual sync showed a second dialog or lost the pause")
    try check(bank.silentReads.withLock { Array($0.suffix(4)) == [false, true, true, true] }, "Only the opening bank read can prompt")
    let originalCursor = try activeStore.plaidCursor(linkID: primary.source)
    try check(originalCursor == "saved" && state.rawSnapshot == original && bank.calls.withLock { $0.count } == start + 4,
              "A partial sync moved the cursor or repeated a cancelled prompt")

    // A separate, optional historical replay can fail after the live delta.
    // Commit that delta exactly once and keep the replay pending.
    bank.respond(on: 2, with: #"{"added":[],"modified":[],"removed":[],"next_cursor":"advanced","has_more":false}"#)
    bank.respond(on: 3, with: #"{"error":"KEYCHAIN_UNAVAILABLE"}"#)
    await state.resumePlaid()
    try check(state.bankPaused && state.errorMessage == nil && state.notice?.contains("unavailable") == true &&
              bank.silentReads.withLock { Array($0.suffix(4)) == [false, true, true, true] },
              "Resuming bank sync repeated a password request or lost the pause")
    let advanced = try activeStore.plaidCursor(linkID: primary.source)
    try await state.syncPlaid(automatic: true)
    try check(advanced == "advanced" && state.plaid?.banks.first?.needsCategoryRefresh == true &&
              !state.plaidCatchUpPending && bank.calls.withLock { $0.count } == start + 7,
              "A declined replay lost a live delta or permitted a background retry")

    bank.respond(on: 2, with: #"{"added":[],"modified":[],"removed":[],"next_cursor":"saved","has_more":false,"transactions_update_status":"HISTORICAL_UPDATE_COMPLETE"}"#)
    await state.refreshPlaid(primary.id)
    state.cancelPlaidCatchUp()
    try check(state.plaidProblems.isEmpty && state.plaidCatchUpPending &&
              state.plaid?.banks.first?.needsCategoryRefresh == false &&
              state.rawSnapshot.transactions.count == original.transactions.count,
              "An explicit successful retry did not resume the other bank or duplicated history")
    // A bank-specific error still allows the next bank to update independently.
    state.plaid?.banks.swapAt(0, 1)
    state.plaid?.banks[1].lastSync = .distantPast
    let beforeLogin = bank.calls.withLock { $0.count }
    bank.respond(on: 1, with: #"{"error":"ITEM_LOGIN_REQUIRED"}"#)
    do { try await state.syncPlaid(automatic: true); throw Failure("A bank sign-in error was hidden") }
    catch is ProviderError {}
    try check(state.plaidProblems[second.id] != nil && state.plaidProblems[primary.id] == nil &&
              bank.calls.withLock { $0.count } == beforeLogin + 3, "An individual bank's failure blocked a healthy link")
    // A new user-initiated batch can open Keychain once. A failed
    // institution must never give the next one another prompt.
    let beforeBatch = bank.silentReads.withLock { $0.count }
    bank.respond(on: 1, with: #"{"error":"ITEM_LOGIN_REQUIRED"}"#)
    do { try await state.syncPlaid(); throw Failure("A bank sign-in error was hidden during manual sync") }
    catch is ProviderError {}
    let attempts = bank.silentReads.withLock { Array($0.dropFirst(beforeBatch)) }
    try check(attempts.count >= 5 && attempts.first == false && attempts.dropFirst().allSatisfy { $0 },
              "A manual multi-bank sync allowed another Keychain prompt after the first status check")
    await state.disconnectPlaid(second.id)
    state.setPlaidAutomaticReads(nil)
    try check(state.plaid?.banks.map(\.id) == [primary.id], "Could not remove the synthetic secondary link")
}

@MainActor private func checkPendingHistory(_ state: AppState, bank: SyntheticBankConnection, id: UUID) async throws {
    let baseline = bank.calls.withLock { $0.count }
    state.plaid?.banks[0].historyComplete = false
    state.setPlaidAutomaticReads(false)
    state.lock()
    try assertLocked(state)
    await state.openPersonal()
    await state.checkPendingPlaid([id])
    try check(!state.plaidCatchUpPending && state.plaidCatchUpTask == nil && bank.calls.withLock { $0.count } == baseline,
              "Opening a workspace bypassed a previous opt-out")
    state.setPlaidAutomaticReads(nil)
    try check(state.plaidCatchUpTask != nil, "Completion mode did not schedule a check")
    state.lock()
    try assertLocked(state)
    await state.openPersonal()
    try check(state.plaidCatchUpTask != nil, "Unlock did not resume an incomplete bank")
    // Exercise the timer's work directly, without timing-based assertions.
    state.cancelPlaidCatchUp()
    await state.localPurchaseTask?.value
    let revision = state.ledgerRevision, receipts = state.imports.count
    let budget = PlaidDirectory.Bank.HistoryCheck.delays.count
    for _ in 0...budget { await state.checkPendingPlaid([id]) }
    let reads = bank.calls.withLock { $0.count }
    try check(reads == baseline + 2 * budget && !state.plaidCatchUpPending &&
              state.ledgerRevision == revision && state.imports.count == receipts && state.bankHistoryStart.isEmpty,
              "Idle history checks republished the ledger, invented coverage, or exceeded the retry budget")
    state.lock()
    await state.openPersonal()
    try check(!state.plaidCatchUpPending && state.plaidCatchUpTask == nil && bank.calls.withLock { $0.count } == reads,
              "Retry budget reset on unlock")
    bank.reply.withLock { $0 = .login }
    await state.refreshPlaid(id)
    try check(state.plaidProblems[id] != nil && !state.plaidCatchUpPending, "Sign-in failure was retried automatically")
    state.errorMessage = nil
    state.lock()
    await state.openPersonal()
    await state.checkPendingPlaid([id])
    try check(state.plaid?.banks.first?.manualSyncRequired == true && bank.calls.withLock { $0.count } == reads + 2,
              "An unresolved bank problem was forgotten on unlock")
    bank.reply.withLock { $0 = .complete }
    await state.refreshPlaid(id)
    try check(!state.plaidCatchUpPending && !state.bankHistoryStart.isEmpty && state.plaidProblems.isEmpty,
              "Explicit retry did not restore confirmed bank history")
    bank.reply.withLock { $0 = .normal }
}
