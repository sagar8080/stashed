import Foundation
import Observation
import LocalAuthentication
import FinanceCore
import FinanceStorage
import FinanceIntegrations
import FinanceServices
import FinanceIntelligence

extension CardPreference {
    var rule: RewardCard {
        RewardCard(id: id.uuidString, name: name, baseRate: baseRate / 100,
                   categoryRates: [category: bonusRate / 100], annualFee: annualFee)
    }
}

extension WorkspacePreferences {
    static var sample: Self {
        Self(budgets: [BudgetLimit(category: "Groceries", limit: 700, currency: "USD"),
                       BudgetLimit(category: "Dining", limit: 550, currency: "USD"),
                       BudgetLimit(category: "Shopping", limit: 400, currency: "USD")],
             goals: [SavingsPlan(name: "Emergency fund", target: 15000, saved: 10800, monthly: 450, currency: "USD"),
                     SavingsPlan(name: "Summer travel", target: 3200, saved: 1750, monthly: 250, currency: "USD")],
             cards: [CardPreference(name: "Everyday Cash", baseRate: 2, category: "Other", bonusRate: 2, accountID: "sample.credit"),
                     CardPreference(name: "Market Rewards", baseRate: 1, category: "Groceries", bonusRate: 3)])
    }
}

enum DataSource: String, CaseIterable, Identifiable {
    case bank = "SimpleFIN", file = "Statement", manual = "Manual"
    var id: Self { self }
}

enum AppIssue: Error, LocalizedError {
    case workspaceUnavailable
    var errorDescription: String? { "Your encrypted workspace could not be opened. Try opening it again." }
}

/// Why the locked workspace can't open with this Mac's own key.
enum UnlockIssue: Equatable {
    /// This Mac can't use the ledger's device key, for example after moving to a new Mac.
    case recoveryRequired
    /// A ledger exists without any key. Only a backup and its recovery key can replace it.
    case missingKey

    init?(_ error: Error) {
        switch error as? KeyringError {
        case .recoveryRequired: self = .recoveryRequired
        case .missingLedgerKey: self = .missingKey
        default: return nil
        }
    }
}

struct LedgerRequest: Identifiable, Equatable {
    let id = UUID()
    let accountID: String?
    let category: String?
    let merchant: String?
    let rowKey: String?
}

@MainActor @Observable
final class AppState {
    static let sampleDate = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 59))!
    var destination = Destination.overview
    var ledgerRequest: LedgerRequest?
    var selectionDate = AppState.sampleDate
    var currency = "USD"
    var isSample = true
    private(set) var isBusy = false
    var isLocked = false
    var isReady = false
    var hasConnection = false
    var showingAddData = false {
        didSet { if !showingAddData { statementBatch.cancelPendingActions() } }
    }
    var source = DataSource.file {
        didSet { if source != .file { statementBatch.cancelPendingActions() } }
    }
    var statementBatch = StatementBatch()
    var statementSelection: StatementSelection? { statementBatch.current }
    var statementAccountID: String?
    var errorMessage: String?
    var notice: String?
    var unlockIssue: UnlockIssue?
    var showingRestore = false
    /// Shown once after Stashed creates a recovery key. Locking clears it.
    var pendingRecoveryKey: RecoveryKey?
    var recoveryConfirmed = true
    var keyProtection: DeviceWrap.Protection?
    var purchaseAmount = ""
    var purchaseCategory = "Shopping"
    var purchaseMerchant = ""
    @ObservationIgnored private var queuedPurchase: ShoppingHandoff?
    @ObservationIgnored private var openingPersonal = false
    @ObservationIgnored private var periodicSync: Task<Void, Never>?

    @ObservationIgnored private var currentOperation: Task<Bool, Never>?
    @ObservationIgnored private(set) var session: UInt64 = 0
    @ObservationIgnored var authenticationContext: LAContext?
    @ObservationIgnored let ownerCheck: @MainActor (LAContext) async throws -> Bool
    @ObservationIgnored private let idleInterval: TimeInterval
    @ObservationIgnored private(set) lazy var privacyMonitor = WorkspacePrivacyMonitor(idleInterval: idleInterval) { [weak self] in self?.lock() }
    var preferences = WorkspacePreferences()
    /// The person's edits, rules, splits and transfer decisions over the imported ledger.
    private(set) var overlay = LedgerOverlay()
    private(set) var hiddenTransactions: [LedgerTransaction] = []
    private(set) var suggestedTransfers: [TransferPair] = []
    private(set) var imports: [ImportRecord] = []
    var query = LedgerQuery()
    private(set) var ledgerRevision: UInt64 = 0
    var snapshot = LedgerSnapshot()
    private var historyMonths: [String: Set<Date>] = [:]
    @ObservationIgnored private(set) var store: LedgerStore?
    @ObservationIgnored private(set) var rawSnapshot = LedgerSnapshot()
    @ObservationIgnored let synchronizer = LedgerSynchronizer()
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let vault: LedgerVault
    @ObservationIgnored let hasBankAccess: (@Sendable () throws -> Bool)?
    @ObservationIgnored private var samplePreferences = WorkspacePreferences.sample
    @ObservationIgnored var sampleOverlay = LedgerOverlay()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var preparedReminders = false

    convenience init() {
        self.init(defaults: .standard, vault: .standard(), hasBankAccess: KeychainVault.hasAccessURL)
    }

    init(defaults: UserDefaults, vault: LedgerVault,
         hasBankAccess: (@Sendable () throws -> Bool)? = nil,
         idleInterval: TimeInterval = 5 * 60,
         ownerCheck: @escaping @MainActor (LAContext) async throws -> Bool = { context in
             try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your Stashed personal workspace.")
         }) {
        self.idleInterval = idleInterval
        self.ownerCheck = ownerCheck
        self.defaults = defaults
        self.vault = vault
        self.hasBankAccess = hasBankAccess
    }

    func openLedger(accountID: String? = nil, category: String? = nil, merchant: String? = nil,
                    month: Date? = nil, transaction: LedgerTransaction? = nil) {
        guard isReady, !isLocked else { return }
        let id = transaction?.accountID ?? accountID
        if let id, let account = snapshot.accounts.first(where: { $0.id == id }) {
            currency = account.currency.uppercased()
        }
        if let date = transaction?.date ?? month { selectionDate = date }
        ledgerRequest = LedgerRequest(accountID: id, category: category, merchant: merchant, rowKey: transaction.map(Self.rowKey))
        destination = .transactions
    }

    var reference: Date { isSample ? Self.sampleDate : Date() }
    var personalReady: Bool { isReady && !isSample && !isLocked }
    var currencies: [String] { Array(Set(snapshot.accounts.map { $0.currency.uppercased() } + [currency])).sorted() }
    var analytics: LedgerAnalytics { LedgerAnalytics(snapshot: snapshot, currency: currency) }
    var periodEnd: Date {
        let end = Calendar.current.dateInterval(of: .month, for: selectionDate)?.end.addingTimeInterval(-0.001) ?? selectionDate
        return min(end, reference)
    }
    var periodTransactions: [LedgerTransaction] {
        let ids = Set(snapshot.accounts.filter { $0.currency.uppercased() == currency }.map(\.id))
        return snapshot.transactions.filter {
            ids.contains($0.accountID) && Calendar.current.isDate($0.date, equalTo: selectionDate, toGranularity: .month)
        }.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }
    var months: [Date] {
        let cal = Calendar.current
        var periods = historyMonths[currency] ?? []
        for day in [reference, selectionDate] {
            if let start = cal.dateInterval(of: .month, for: day)?.start { periods.insert(start) }
        }
        return periods.sorted(by: >)
    }

    func start() async {
        guard !started else { return }
        started = true
        privacyMonitor.start()
        if defaults.bool(forKey: "personalWorkspace") {
            isSample = false
            snapshot = LedgerSnapshot()
            preferences = WorkspacePreferences()
            isLocked = true
        } else { openSample(restoringHandoff: true) }
        await prepareReminders()
        periodicSync = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
                guard let self else { return }
                await self.synchronize(automatic: true)
            }
        }
    }

    func openSample(restoringHandoff: Bool = false) {
        guard !isBusy else { return }
        if !restoringHandoff { queuedPurchase = nil }
        clearWorkspaceDetails()
        privacyMonitor.disarm()
        store = nil
        hasConnection = false
        isSample = true
        isLocked = false
        isReady = true
        if !restoringHandoff { defaults.set(false, forKey: "personalWorkspace") }
        selectionDate = Self.sampleDate
        preferences = samplePreferences
        overlay = sampleOverlay
        imports = []
        currency = "USD"
        apply(SampleLedger.make(reference: Self.sampleDate))
        applyQueuedPurchase()
    }

    func openPersonal() async {
        let opened = await performOperation { try await self.activatePersonal() }
        if opened, hasConnection, !showingAddData { await synchronize(automatic: true) }
    }

    func performOperation(automatic: Bool = false, _ action: @escaping @MainActor () async throws -> Void) async -> Bool {
        guard currentOperation == nil else { return false }
        let generation = session
        isBusy = true
        let job = Task { @MainActor in
            do {
                try Task.checkCancellation()
                try await action()
                try Task.checkCancellation()
                return true
            } catch {
                guard !Task.isCancelled, generation == self.session else { return false }
                if let issue = UnlockIssue(error) {
                    self.unlockIssue = issue
                    return false
                }
                if automatic { self.notice = error.localizedDescription }
                else { self.errorMessage = error.localizedDescription }
                return false
            }
        }
        currentOperation = job
        let result = await job.value
        if generation == session {
            currentOperation = nil
            isBusy = false
        }
        return result
    }

    nonisolated static func background<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try work()
        }
        let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        return value
    }

    /// Opens the personal ledger with the owner's authentication, or with a recovery key when
    /// this Mac can't use the ledger's device key.
    func activatePersonal(recoveryKey: RecoveryKey? = nil) async throws {
        try Task.checkCancellation()
        if !isSample, store != nil { return }
        openingPersonal = true
        let generation = session
        let context = LAContext()
        authenticationContext = context
        defer {
            context.invalidate()
            if generation == session {
                if openingPersonal { queuedPurchase = nil }
                openingPersonal = false
                authenticationContext = nil
            }
        }
        let vault = self.vault
        if let recoveryKey {
            try await openWorkspace { try vault.open(recoveryKey: recoveryKey) }
        } else {
            guard try await ownerCheck(context) else { throw LAError(.authenticationFailed) }
            try Task.checkCancellation()
            let authentication = OwnerAuthentication(context)
            try await openWorkspace { try vault.open(authentication: authentication) }
        }
        openingPersonal = false
        applyQueuedPurchase()
    }

    /// Opens the ledger in the background, then replaces whatever the window was showing.
    func openWorkspace(_ open: @escaping @Sendable () throws -> LedgerVault.Opening) async throws {
        let hasBankAccess = self.hasBankAccess
        let (opening, ledger, settings, connected) = try await Self.background {
            let opening = try open()
            let settings = try opening.store.workspace()
            return (opening, try opening.store.snapshot(), settings, try? (hasBankAccess?() ?? false))
        }
        let (edits, history) = try await Self.background { (try opening.store.overlay(), try opening.store.imports()) }
        try Task.checkCancellation()
        await prepareReminders()
        try Task.checkCancellation()
        clearWorkspaceDetails()
        self.store = opening.store
        self.isLocked = false
        unlockIssue = nil
        pendingRecoveryKey = opening.newRecoveryKey
        recoveryConfirmed = opening.recoveryConfirmed
        keyProtection = opening.protection
        preferences = settings
        overlay = edits
        imports = history
        isSample = false
        hasConnection = connected ?? false
        privacyMonitor.arm()
        isReady = true
        selectionDate = .now
        notice = connected == nil ? "Your bank connection is unavailable. You can review your saved records." : nil
        currency = ledger.accounts.contains { $0.currency == "USD" } ? "USD" : (ledger.accounts.first?.currency.uppercased() ?? "USD")
        apply(ledger)
        defaults.set(true, forKey: "personalWorkspace")
    }

    private func clearWorkspaceDetails() {
        ledgerRequest = nil
        purchaseAmount = ""
        purchaseCategory = "Shopping"
        purchaseMerchant = ""
        notice = nil
        errorMessage = nil
    }

    func openPurchase(_ url: URL) {
        guard let request = ShoppingHandoff(url: url) else { return }
        guard isReady, !openingPersonal else { queuedPurchase = request; return }
        showPurchase(request)
    }

    private func showPurchase(_ request: ShoppingHandoff) {
        purchaseAmount = request.amount
        purchaseCategory = request.category
        purchaseMerchant = request.merchant
        currency = "USD"
        destination = .shopping
        if isSample { privacyMonitor.arm() }
    }
    private func applyQueuedPurchase() {
        if let request = queuedPurchase {
            queuedPurchase = nil
            showPurchase(request)
        }
    }

    func lock() {
        guard !isSample || openingPersonal || showingAddData || isBusy ||
                !purchaseMerchant.isEmpty || !purchaseAmount.isEmpty else { return }
        let protectLedger = !isSample || openingPersonal
        session &+= 1
        currentOperation?.cancel()
        currentOperation = nil
        authenticationContext?.invalidate()
        authenticationContext = nil
        openingPersonal = false
        isBusy = false
        privacyMonitor.disarm()
        clearWorkspaceDetails()
        queuedPurchase = nil
        statementBatch = StatementBatch()
        statementAccountID = nil
        showingAddData = false
        guard protectLedger else { return }
        isSample = false
        store = nil
        rawSnapshot = LedgerSnapshot()
        snapshot = LedgerSnapshot()
        historyMonths = [:]
        preferences = WorkspacePreferences()
        overlay = LedgerOverlay()
        hiddenTransactions = []
        suggestedTransfers = []
        imports = []
        query = LedgerQuery()
        pendingRecoveryKey = nil
        recoveryConfirmed = true
        keyProtection = nil
        isReady = false
        isLocked = true
        hasConnection = false
        selectionDate = .now
        currency = "USD"
        destination = .overview
        ledgerRevision &+= 1
    }

    @discardableResult
    func updatePreferences(_ change: (inout WorkspacePreferences) -> Void) -> Bool {
        guard isReady, !isLocked else { return false }
        var updated = preferences
        change(&updated)
        do {
            if isSample { samplePreferences = updated }
            else {
                guard let store else { throw AppIssue.workspaceUnavailable }
                try store.saveWorkspace(updated)
            }
            preferences = updated
            apply(rawSnapshot)
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    /// Shows a ledger with the overlay and import history read alongside it.
    func present(_ ledger: LedgerSnapshot, overlay: LedgerOverlay? = nil, imports: [ImportRecord]? = nil) {
        if let overlay { self.overlay = overlay }
        if let imports { self.imports = imports }
        apply(ledger)
    }

    func apply(_ ledger: LedgerSnapshot) {
        if ledger.accounts != rawSnapshot.accounts || ledger.transactions != rawSnapshot.transactions || ledger.balances != rawSnapshot.balances {
            historyMonths = ledger.activeMonths()
        }
        rawSnapshot = ledger
        let presented = ledger.presented(with: overlay)
        snapshot = presented.snapshot
        hiddenTransactions = presented.hidden
        suggestedTransfers = presented.suggestedTransfers
        ledgerRevision &+= 1
    }

    nonisolated static func rowKey(_ row: LedgerTransaction) -> String { TransactionKey(row).rowKey }

    private func prepareReminders() async {
        guard !preparedReminders, hasBankAccess != nil else { return }
        preparedReminders = true
        await PaymentNotifications.prepare(enabled: defaults.bool(forKey: "paymentReminders"))
    }

    func refreshReminders() async {
        guard defaults.bool(forKey: "paymentReminders"), !isSample else { return }
        do { try await PaymentNotifications.refresh(snapshot, now: .now) }
        catch { if !Task.isCancelled && !isLocked { errorMessage = "The ledger was saved. Payment reminders could not be scheduled." } }
    }
}
