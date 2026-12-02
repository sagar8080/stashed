import Foundation
import Observation
import LocalAuthentication
import FinanceCore
import FinanceStorage
import FinanceIntegrations
import FinanceServices
import FinanceIntelligence

struct BudgetLimit: Identifiable, Codable, Equatable {
    var id = UUID()
    var category: String
    var limit: Decimal
    var currency: String
}

struct SavingsPlan: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var target: Decimal
    var saved: Decimal
    var monthly: Decimal
    var currency: String
}

struct CardPreference: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var baseRate: Decimal
    var category: String
    var bonusRate: Decimal
    var accountID: String?
    var annualFee: Decimal = 0
    var currency: String? = nil
    var rule: RewardCard {
        RewardCard(id: id.uuidString, name: name, baseRate: baseRate / 100,
                   categoryRates: [category: bonusRate / 100], annualFee: annualFee)
    }
}

struct WorkspacePreferences: Codable {
    var budgets: [BudgetLimit] = []
    var goals: [SavingsPlan] = []
    var cards: [CardPreference] = []
    var categories: [String: String] = [:]
    var lastSync: Date?
    // A missing value in an existing ledger keeps the menu balance private.
    var showMenuBalance: Bool?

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
    var purchaseAmount = ""
    var purchaseCategory = "Shopping"
    var purchaseMerchant = ""
    @ObservationIgnored private var queuedPurchase: ShoppingHandoff?
    @ObservationIgnored private var openingPersonal = false
    @ObservationIgnored private var periodicSync: Task<Void, Never>?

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
    @ObservationIgnored private var currentOperation: Task<Bool, Never>?
    @ObservationIgnored private var session: UInt64 = 0
    @ObservationIgnored private var authenticationContext: LAContext?
    @ObservationIgnored private let ownerCheck: @MainActor (LAContext) async throws -> Bool
    @ObservationIgnored private let idleInterval: TimeInterval
    @ObservationIgnored private lazy var privacyMonitor = WorkspacePrivacyMonitor(idleInterval: idleInterval) { [weak self] in self?.lock() }
    var preferences = WorkspacePreferences()
    private(set) var ledgerRevision: UInt64 = 0
    var snapshot = LedgerSnapshot()
    private var historyMonths: [String: Set<Date>] = [:]
    @ObservationIgnored private var store: LedgerStore?
    @ObservationIgnored private var rawSnapshot = LedgerSnapshot()
    @ObservationIgnored private let synchronizer = LedgerSynchronizer()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let openStore: @Sendable () throws -> LedgerStore
    @ObservationIgnored private let hasBankAccess: (@Sendable () throws -> Bool)?
    @ObservationIgnored private var samplePreferences = WorkspacePreferences.sample
    @ObservationIgnored private var started = false
    @ObservationIgnored private var preparedReminders = false

    convenience init() {
        self.init(defaults: .standard, openStore: PersonalLedger.open, hasBankAccess: KeychainVault.hasAccessURL)
    }

    init(defaults: UserDefaults, openStore: @escaping @Sendable () throws -> LedgerStore,
         hasBankAccess: (@Sendable () throws -> Bool)? = nil,
         idleInterval: TimeInterval = 5 * 60,
         ownerCheck: @escaping @MainActor (LAContext) async throws -> Bool = { context in
             try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your Stashed personal workspace.")
         }) {
        self.idleInterval = idleInterval
        self.ownerCheck = ownerCheck
        self.defaults = defaults
        self.openStore = openStore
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
        currency = "USD"
        apply(SampleLedger.make(reference: Self.sampleDate))
        applyQueuedPurchase()
    }

    func openPersonal() async {
        let opened = await performOperation { try await self.activatePersonal() }
        if opened, hasConnection, !showingAddData { await synchronize(automatic: true) }
    }

    private func performOperation(automatic: Bool = false, _ action: @escaping @MainActor () async throws -> Void) async -> Bool {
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

    private nonisolated static func background<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try work()
        }
        let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        return value
    }

    private func activatePersonal() async throws {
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
        guard try await ownerCheck(context) else { throw LAError(.authenticationFailed) }
        try Task.checkCancellation()
        let openStore = self.openStore, hasBankAccess = self.hasBankAccess
        let (store, ledger, settings, connected) = try await Self.background {
            let store = try openStore()
            let settings = try store.setting("workspace.v1").map { try JSONDecoder().decode(WorkspacePreferences.self, from: $0) } ?? WorkspacePreferences()
            return (store, try store.snapshot(), settings, try? (hasBankAccess?() ?? false))
        }
        try Task.checkCancellation()
        await prepareReminders()
        try Task.checkCancellation()
        clearWorkspaceDetails()
        self.store = store
        self.isLocked = false
        preferences = settings
        isSample = false
        hasConnection = connected ?? false
        privacyMonitor.arm()
        isReady = true
        selectionDate = .now
        notice = connected == nil ? "Your bank connection is unavailable. You can review your saved records." : nil
        currency = ledger.accounts.contains { $0.currency == "USD" } ? "USD" : (ledger.accounts.first?.currency.uppercased() ?? "USD")
        apply(ledger)
        defaults.set(true, forKey: "personalWorkspace")
        openingPersonal = false
        applyQueuedPurchase()
    }

    private func clearWorkspaceDetails() {
        ledgerRequest = nil
        purchaseAmount = ""
        purchaseCategory = "Shopping"
        purchaseMerchant = ""
        notice = nil
        errorMessage = nil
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
                try store.setSetting(JSONEncoder().encode(updated), for: "workspace.v1")
            }
            preferences = updated
            apply(rawSnapshot)
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    private func apply(_ ledger: LedgerSnapshot) {
        if ledger.accounts != rawSnapshot.accounts || ledger.transactions != rawSnapshot.transactions || ledger.balances != rawSnapshot.balances {
            let currencies = Dictionary(uniqueKeysWithValues: ledger.accounts.map { ($0.id, $0.currency.uppercased()) })
            let calendar = Calendar.current
            var periods: [String: Set<Date>] = [:]
            func record(_ date: Date, for account: String) {
                guard let code = currencies[account], let month = calendar.dateInterval(of: .month, for: date)?.start else { return }
                periods[code, default: []].insert(month)
            }
            for account in ledger.accounts { record(account.asOf, for: account.id) }
            for row in ledger.transactions { record(row.date, for: row.accountID) }
            for balance in ledger.balances { record(balance.date, for: balance.accountID) }
            historyMonths = periods
        }
        rawSnapshot = ledger
        var annotated = ledger
        annotated.transactions = ledger.transactions.map { original in
            var row = original
            if let category = preferences.categories[Self.rowKey(row)] { row.category = category }
            return row
        }
        snapshot = annotated
        ledgerRevision &+= 1
    }

    nonisolated static func rowKey(_ row: LedgerTransaction) -> String { "\(row.accountID.utf8.count):\(row.accountID)\(row.id)" }

    func addStatement(forAccountID id: String) {
        guard isReady, !isLocked, !isBusy else { return }
        add(.file)
        statementAccountID = id
    }

    func addStatement(_ url: URL) {
        addStatements([url])
    }

    func beginStatementPicker() -> UUID? {
        guard showingAddData, source == .file, isReady, !isLocked, !isBusy, statementBatch.automatic == nil else { return nil }
        let request = UUID()
        statementBatch.pickerRequest = request
        return request
    }

    func consumeStatementPicker(_ request: UUID) -> Bool {
        guard statementBatch.pickerRequest == request else { return false }
        statementBatch.pickerRequest = nil
        return showingAddData && source == .file && isReady && !isLocked && !isBusy && statementBatch.automatic == nil
    }

    func finishStatementPicker(_ request: UUID, result: Result<[URL], Error>) {
        guard consumeStatementPicker(request) else { return }
        switch result {
        case .success(let urls): addStatements(urls, appending: statementBatch.isBatch)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { errorMessage = error.localizedDescription }
        }
    }

    func addStatements(_ urls: [URL], appending: Bool = false) {
        guard isReady, !isLocked, !isBusy else { return }
        guard !urls.isEmpty, urls.allSatisfy(StatementDocument.supports) else { return }
        source = .file
        if !showingAddData { statementAccountID = nil }
        statementBatch.add(urls, appending: appending)
        if isSample { privacyMonitor.arm() }
        showingAddData = true
    }

    func add(_ type: DataSource = .file) {
        guard isReady, !isLocked, !isBusy else { return }
        statementAccountID = nil
        statementBatch = StatementBatch()
        source = type
        if isSample { privacyMonitor.arm() }
        showingAddData = true
    }

    func didDismissDataSheet() {
        if personalReady, statementBatch.isBatch, statementBatch.importedCount > 0 {
            let processed = statementBatch.importedCount
            let entries = statementBatch.files.reduce(0) { count, file in
                if case .imported(let added) = file.outcome { return count + added }
                return count
            }
            notice = "Processed \(processed) of \(statementBatch.files.count) files. " +
                (entries == 0 ? "No new transactions." : "Added \(entries) new transaction\(entries == 1 ? "" : "s").")
        }
        statementBatch = StatementBatch()
        statementAccountID = nil
        if isSample { privacyMonitor.disarm() }
    }

    func importData(_ read: @escaping @Sendable () throws -> LedgerSnapshot) async -> Bool {
        guard isReady, !isLocked else { return false }
        return await performOperation { [self] in
            try await activatePersonal()
            guard let store else { throw AppIssue.workspaceUnavailable }
            let file = try await Self.background(read)
            let combined = try await Self.background {
                try store.merge(file)
                return try store.snapshot()
            }
            let previousCount = rawSnapshot.transactions.count
            apply(combined)
            await refreshReminders()
            try Task.checkCancellation()
            if let account = file.accounts.first { currency = account.currency.uppercased() }
            selectionDate = min(file.transactions.map(\.date).max() ?? file.accounts.map(\.asOf).max() ?? .now, .now)
            let added = max(0, combined.transactions.count - previousCount)
            if showingAddData, source == .file, statementBatch.isBatch { return }
            if file.transactions.isEmpty { notice = "Account saved." }
            else if added == 0 { notice = "Statement reconciled. All postings were already in the ledger." }
            else { notice = "Imported \(added) new transaction\(added == 1 ? "" : "s")." }
            destination = .overview
        }
    }

    func connect(token: String) async -> Bool {
        guard hasBankAccess != nil, !isLocked else { return false }
        return await performOperation { [self] in
            try await activatePersonal()
            if let existing = try KeychainVault.accessURL() {
                hasConnection = true
                try await sync(address: existing)
                return
            }
            let address = try await SimpleFINProvider.claim(setupToken: token)
            try Task.checkCancellation()
            try KeychainVault.setAccessURL(address)
            hasConnection = true
            preferences.lastSync = nil
            try await sync(address: address)
        }
    }

    func synchronize(automatic: Bool = false) async {
        guard hasBankAccess != nil, !isSample, !isBusy, hasConnection, store != nil else { return }
        if automatic {
            guard defaults.object(forKey: "autoSync") as? Bool ?? true else { return }
            if let last = defaults.object(forKey: "lastAutoAttempt") as? Date, Date().timeIntervalSince(last) < 6 * 3600 { return }
        }
        _ = await performOperation(automatic: automatic) { [self] in
            defaults.set(Date(), forKey: "lastAutoAttempt")
            guard let address = try KeychainVault.accessURL() else { hasConnection = false; return }
            try await sync(address: address)
        }
    }

    private func sync(address: String) async throws {
        guard let store else { throw AppIssue.workspaceUnavailable }
        let now = Date()
        let window: TimeInterval = 89 * 86400
        let provider = try SimpleFINProvider(accessURL: address)
        var from = preferences.lastSync.map { min($0, now).addingTimeInterval(-5 * 86400) } ?? now.addingTimeInterval(-window)
        // Long absences are backfilled in order, within the provider's request quota.
        for _ in 0..<2 {
            let through = min(now, from.addingTimeInterval(window))
            let result = try await synchronizer.sync(provider: provider, store: store, from: from, to: through)
            try Task.checkCancellation()
            apply(result)
            var saved = preferences
            saved.lastSync = through
            try store.setSetting(JSONEncoder().encode(saved), for: "workspace.v1")
            preferences = saved
            if !result.accounts.contains(where: { $0.currency.uppercased() == currency }), let first = result.accounts.first {
                currency = first.currency.uppercased()
            }
            from = through
            if through == now { break }
        }
        defaults.set(now, forKey: "lastAutoAttempt")
        notice = from == now ? "Accounts synchronized." : "History synchronized through " + from.formatted(date: .abbreviated, time: .omitted) + ". Another sync will continue the import."
        await refreshReminders()
    }

    private func prepareReminders() async {
        guard !preparedReminders, hasBankAccess != nil else { return }
        preparedReminders = true
        await PaymentNotifications.prepare(enabled: defaults.bool(forKey: "paymentReminders"))
    }

    private func refreshReminders() async {
        guard defaults.bool(forKey: "paymentReminders"), !isSample else { return }
        do { try await PaymentNotifications.refresh(snapshot, now: .now) }
        catch { if !Task.isCancelled && !isLocked { errorMessage = "The ledger was saved. Payment reminders could not be scheduled." } }
    }

    func disconnect() {
        guard hasBankAccess != nil, isReady, !isLocked, !isSample, !isBusy else { return }
        do {
            try KeychainVault.setAccessURL(nil)
            hasConnection = false
            updatePreferences { $0.lastSync = nil }
            notice = "SimpleFIN disconnected. Imported records are available locally."
        } catch { errorMessage = error.localizedDescription }
    }
}
