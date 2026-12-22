import Foundation
import Observation
import LocalAuthentication
import FinanceCloud
import FinanceCore
import FinanceStorage
import FinanceIntegrations
import FinanceServices
import FinanceIntelligence

extension CardPreference {
    func rule(_ placements: [String: String]) -> RewardCard {
        let terms = earning
        // Saved in percent, or in points worth so many cents each. Used as a fraction.
        let scale = (terms.pointValue ?? 1) / 100
        return RewardCard(id: id.uuidString, name: name, baseRate: baseRate * scale, rules: terms.rules.map { rule in
            var rule = rule
            rule.rate *= scale
            return rule
        }, caps: terms.caps, annualFee: annualFee, placements: placements, pointValue: terms.pointValue, creditsUsed: terms.creditsUsed ?? 0)
    }
}

#if DEBUG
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

#endif

enum DataSource: String, CaseIterable, Identifiable {
    case bank = "SimpleFIN", plaid = "Plaid", file = "Statement", manual = "Manual"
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

/// The SimpleFIN credentials as releases before the encrypted-ledger move kept them, in the
/// login Keychain. The first unlock moves them into the ledger and deletes the Keychain copy.
struct LegacyBankAccess: Sendable {
    let read: @Sendable () throws -> String?
    let delete: @Sendable () throws -> Void

    static let keychain = LegacyBankAccess(read: {
        guard try KeychainVault.hasAccessURL() else { return nil }
        return try KeychainVault.accessURL()
    }, delete: {
        if try KeychainVault.hasAccessURL() { try KeychainVault.setAccessURL(nil) }
    })
}

enum CashFlowFilter: String {
    case income = "Posted income"
    case spending = "Net spending"
    case all = "Posted cash flow"

    func includes(_ entry: LedgerTransaction) -> Bool {
        guard !entry.isPending, entry.contributesToEarningsOrSpending else { return false }
        switch self {
        case .all: return true
        case .income: return CashTotals.isIncome(entry)
        case .spending: return !CashTotals.isIncome(entry)
        }
    }
}

/// Preserve the displayed entries when moving from an Overview breakdown to
/// Transactions. Split lines share a parent but have distinct presented IDs.
struct LedgerSelection: Equatable {
    let label: String
    private let keys: Set<TransactionKey>

    init(label: String, rows: [LedgerTransaction]) {
        self.label = label
        keys = Set(rows.map(TransactionKey.init))
    }

    func includes(_ row: LedgerTransaction) -> Bool { keys.contains(TransactionKey(row)) }
}

struct LedgerRequest: Identifiable, Equatable {
    let id = UUID()
    let accountID: String?
    let category: String?
    let merchant: String?
    let rowKey: String?
    var day: Date?
    var budget: String?
    var flow: CashFlowFilter?
    var selection: LedgerSelection?
    var allTime = false
}

@MainActor @Observable
final class AppState {
    #if DEBUG
    static let sampleDate = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 59))!
    #endif
    var destination = Destination.today {
        didSet {
            if destination != .overview { overviewMonthly = false }
            if destination != .transactions { transactionsAllTime = false }
        }
    }
    var overviewMonthly = false
    var transactionsAllTime = false
    /// Set by File > Export Transactions, cleared once the Transactions screen has its rows.
    var exportRequested = false

    func showOverview(month: Date) {
        selectionDate = month
        overviewMonthly = true
        destination = .overview
    }

    var ledgerRequest: LedgerRequest?
    /// The Property section on Accounts: kept here because the screen reloads after each change.
    var addingProperty = false
    var openedProperty: String?
    var propertyRequest: String?
    var insightRequest: String?
    var budgetRequest: UUID?
    var selectionDate = Date()
    var currency = "USD" {
        didSet { if oldValue != currency { endAssistantChats(); scheduleDesk() } }
    }
    #if DEBUG
    var isSample = true
    #else
    private(set) var isSample = false
    #endif
    private(set) var isBusy = false
    // A presentation preference for screen sharing. Only lock() closes the store.
    var workspaceHidden = false { didSet { if workspaceHidden { clearDesk() } else if oldValue { scheduleDesk() } } }
    var mayShowMenuBalance: Bool {
        personalReady && !workspaceHidden && preferences.showMenuBalance == true
    }
    var isLocked = false
    var isReady = false
    var hasConnection = false
    @ObservationIgnored let bankHelper: (any BankConnection)?
    var plaid: PlaidDirectory?
    var payChecks = [ExpectedPay]()
    var bankGaps = [LedgerReconciliation.Mismatch]()
    @ObservationIgnored var payEvidenceDay: Date?
    @ObservationIgnored var payCheckTask: Task<Void, Never>?
    var plaidReceipts = [UUID: PlaidReceipt]()
    @ObservationIgnored var plaidCatchUpTask: Task<Void, Never>?
    @ObservationIgnored var plaidCatchUpGeneration: UInt64 = 0
    var plaidAccountIDs: [UUID: Set<String>] = [:]
    var plaidFirstPosting: [UUID: [String: Date]] = [:]
    var plaidRecovery = [UUID: PlaidHelperError]()
    var hasLegacyPlaid = false
    var plaidUnavailable = false
    var plaidProblems = [UUID: String]()
    var plaidReviews = [UUID: PlaidMatchReview]()
    var sandboxPreview: PlaidSandbox?
    /// Bumped to put the cursor in the workbook's question field.
    var askRequest = 0
    var pulseQuestion: String?
    var showingAddData = false {
        didSet { if !showingAddData { statementBatch.cancelPendingActions() } }
    }
    var source = DataSource.file {
        didSet { if source != .file { statementBatch.cancelPendingActions() } }
    }
    var statementBatch = StatementBatch()
    var reviewBeforeImport = false
    var readingStatements = false
    var committingStatements = false
    var lastStatementGroup: UUID?
    var failedStatements = [URL]()
    var statementDrafts = [StatementDraft]()
    var showingStatementReview = false
    @ObservationIgnored var deferredDocuments = [StatementEvidence]()
    @ObservationIgnored private(set) var journal: EconomicLedger?
    func cancelStatementRead() {
        guard readingStatements, !committingStatements else { return }
        currentOperation?.cancel()
    }
    var statementSelection: StatementSelection? { statementBatch.current }
    var statementAccountID: String?
    var errorMessage: String?
    var notice: String? {
        didSet { statementNotice = false }
    }
    var statementNotice = false
    var unlockIssue: UnlockIssue?
    /// This Mac has no workspace yet, so there is nothing to unlock.
    private(set) var isNewWorkspace = false
    /// The month whose review is open.
    var monthReview: ReviewedMonth?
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
    @ObservationIgnored private var authenticationContext: LAContext?
    @ObservationIgnored private(set) var unlockedAuthentication: OwnerAuthentication?
    @ObservationIgnored let ownerCheck: @MainActor (LAContext) async throws -> Bool
    @ObservationIgnored private let idleInterval: TimeInterval
    nonisolated private static let lockDelaySetting = "privacy.lockMinutes"
    static let lockDelays = [5, 15, 30]
    private(set) var lockMinutes = 5

    func setLockMinutes(_ minutes: Int) {
        guard personalReady, let store, Self.lockDelays.contains(minutes), minutes != lockMinutes else { return }
        do {
            try store.setSetting(Data([UInt8(minutes)]), for: Self.lockDelaySetting)
            lockMinutes = minutes
            privacyMonitor.arm(after: minutes == 5 ? nil : TimeInterval(minutes * 60))
        } catch { errorMessage = "Stashed couldn’t save the lock delay." }
    }
    @ObservationIgnored private(set) lazy var privacyMonitor = WorkspacePrivacyMonitor(idleInterval: idleInterval) { [weak self] in self?.lock() }
    var preferences = WorkspacePreferences() { didSet { scheduleDesk() } }
    /// The person's edits, rules, splits and transfer decisions over the imported ledger.
    private(set) var overlay = LedgerOverlay() {
        didSet { categoryIndex = nil }
    }
    @ObservationIgnored var categoryIndex: CategoryIndex?
    private(set) var hiddenTransactions: [LedgerTransaction] = []
    private(set) var suggestedTransfers: [TransferPair] = []
    /// What the ledger cannot vouch for yet: unexplained balances, missing months, loose rows and likely duplicates.
    private(set) var health = LedgerHealth(accounts: [], unconfirmedTransfers: 0)
    /// What the last statement import found already in the ledger, for the notice that follows it.
    @ObservationIgnored var lastOverlap: ImportOverlap?
    /// Stored rows the current merchant dictionary would categorize differently, before the person's edits are considered.
    private(set) var staleCategories: [CategoryRefresh.Change] = []
    /// What the person decided on the Review screen. Saved in the encrypted ledger; in memory for the sample.
    var reviewDecisions = ReviewDecisions() { didSet { scheduleDesk() } }
    /// The last decision made outside Review, offered back with Undo for a few seconds.
    var recentDecision: ReviewUndo?
    /// The latest decision that can still be undone, after its message has gone.
    var lastDecision: ReviewUndo?
    @ObservationIgnored var tagCache: TagCache?
    @ObservationIgnored var privateNames: PrivateNames?
    /// Counts decisions, so a second one restarts the timer.
    var decisionCount = 0
    @ObservationIgnored var sampleReviewDecisions = ReviewDecisions()
    /// What Stashed learned from this ledger. Rebuilt when the ledger changes, never saved, dropped on lock.
    @ObservationIgnored var learned: LearnedCategorizer?
    /// Recurring charges and possible problems found in this ledger today. Never saved, dropped on lock.
    @ObservationIgnored var watched: WatchedLedger? {
        didSet { if watched == nil { preparedReview = nil } }
    }
    /// Publish only the identity of the prepared caches. A lock drops it with the caches.
    var preparedReview: ReviewPreparation?
    /// How Stashed may use models, and what they answered. Saved in the encrypted ledger; in memory for the sample.
    var intelligence = IntelligenceSettings()
    // Main actor serializes interactive access. Identical plan reads still
    // coalesce in ChatGPTAccessCache. A lock invalidates the owning session.
    var planReaders = 0
    private(set) var interactiveOperation = false
    var chatGPTBusy = false
    var chatGPTMessage: String?
    var welcomeChatGPT = false
    @ObservationIgnored var chatGPTTask: Task<Void, Never>?
    @ObservationIgnored let chatGPTAccess = ChatGPTAccessCache()
    var modelSuggestions = ModelSuggestionCache()
    var cloudLog = CloudLog()
    @ObservationIgnored var sampleIntelligence = IntelligenceSettings()
    @ObservationIgnored var sampleModelSuggestions = ModelSuggestionCache()
    @ObservationIgnored var sampleCloudLog = CloudLog()
    /// Ask Stashed's pages. Saved in the encrypted ledger; in memory for the sample; dropped on lock.
    var workbook = Workbook()
    @ObservationIgnored var sampleWorkbook = Workbook()
    /// Debt terms, expected refunds, receipts and charge explanations. Saved in the encrypted ledger; in memory for the sample.
    var records = PlanningRecords() { didSet { scheduleDesk() } }
    @ObservationIgnored var sampleRecords = PlanningRecords()
    /// The search-by-meaning index for this ledger. Never saved, dropped on lock.
    @ObservationIgnored var foresight: ForesightCache?
    /// Each page's conversation with Claude while the ledger is open. Never saved.
    var assistantChats: [UUID: AssistantChat] = [:]
    /// The merchants a model is being asked about right now, and the engine asked.
    var suggesting: (engine: Engine, count: Int)?
    @ObservationIgnored var reviewTask: Task<[String: ModelSuggestion], Error>?
    @ObservationIgnored var localPurchaseTask: Task<Void, Never>?
    /// Open models on this Mac and the sealed helper that runs them. Holds nothing from the ledger.
    @ObservationIgnored let models: ModelLibrary
    #if DEBUG
    /// Replaces the engine in checks, so they don't depend on which models this Mac has.
    @ObservationIgnored var testEngine: (any MerchantCategorizing)?
    @ObservationIgnored var testAssistant: (any AssistantEngine)?
    @ObservationIgnored var testProposalReader: (any ProposalWordingReader)?
    @ObservationIgnored var testChargeExplainer: (any ChargeExplaining)?
    #endif
    /// Answers other apps on this Mac while the workspace is open. Nil whenever it isn't listening.
    var connector: LedgerConnector?
    var connectorProblem: String?
    @ObservationIgnored var connectorRecords: ConnectorRecords?
    private(set) var imports: [ImportRecord] = []
    var query = LedgerQuery()
    private(set) var answerSnapshot = UUID()
    private(set) var ledgerRevision: UInt64 = 0 {
        didSet { answerSnapshot = UUID(); screenReports.removeAll(); endAssistantChats() }
    }
    // Keep one result per screen model, scoped to this workspace. The key
    // includes every view input, including the period and currency.
    @ObservationIgnored private var screenReports: [ObjectIdentifier: Any] = [:]

    func screenReport<Key: Equatable, Value: Sendable>(for key: Key,
            build: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard isReady, !isLocked else { throw CancellationError() }
        let type = ObjectIdentifier(Value.self)
        if let cached = screenReports[type] as? (Key, Value), cached.0 == key { return cached.1 }
        let generation = session, revision = ledgerRevision
        let value = try await Self.background(build)
        guard generation == session, revision == ledgerRevision, isReady, !isLocked else { throw CancellationError() }
        screenReports[type] = (key, value)
        return value
    }
    var snapshot = LedgerSnapshot()
    private var historyMonths: [String: Set<Date>] = [:]
    @ObservationIgnored private(set) var store: LedgerStore?
    @ObservationIgnored private(set) var rawSnapshot = LedgerSnapshot()
    @ObservationIgnored let synchronizer = LedgerSynchronizer()
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let vault: LedgerVault
    /// Set in the shipping app, where bank sync is offered; tests leave it nil.
    @ObservationIgnored let bankAccess: LegacyBankAccess?
    #if DEBUG
    @ObservationIgnored private var samplePreferences = WorkspacePreferences.sample
    #endif
    @ObservationIgnored var sampleOverlay = LedgerOverlay()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var preparedReminders = false
    @ObservationIgnored var alertTask: Task<Void, Never>?
    @ObservationIgnored var deskTask: Task<Void, Never>?
    /// The desktop widget's figures. Checks point this at a folder of their own.
    @ObservationIgnored lazy var desk: DeskShelf = bankAccess == nil ? .none : .shared
    /// Sends alerts. Only the shipping app reaches Notification Center; checks replace this to read them.
    @ObservationIgnored lazy var deliverAlerts: @MainActor ([AlertNotifications.Notice]) async -> Void = { [weak self] notices in
        guard self?.bankAccess != nil else { return }
        await AlertNotifications.post(notices)
    }

    convenience init() {
        self.init(defaults: .standard, vault: .standard(), bankAccess: .keychain, bankHelper: BankHelperClient())
    }

    init(defaults: UserDefaults, vault: LedgerVault,
         bankAccess: LegacyBankAccess? = nil,
         bankHelper: (any BankConnection)? = nil,
         models: ModelLibrary? = nil,
         idleInterval: TimeInterval = 5 * 60,
         ownerCheck: @escaping @MainActor (LAContext) async throws -> Bool = { context in
             try await AppState.authenticateUnlock(context)
         }) {
        self.idleInterval = idleInterval
        self.ownerCheck = ownerCheck
        self.defaults = defaults
        self.vault = vault
        self.bankAccess = bankAccess
        self.bankHelper = bankHelper
        self.models = models ?? ModelLibrary()
    }

    func openLedger(accountID: String? = nil, category: String? = nil, merchant: String? = nil,
                    month: Date? = nil, day: Date? = nil, budget: String? = nil, flow: CashFlowFilter? = nil,
                    transaction: LedgerTransaction? = nil, selection: LedgerSelection? = nil, allTime: Bool = false) {
        guard isReady, !isLocked else { return }
        let id = transaction?.accountID ?? accountID
        if let id, let account = snapshot.accounts.first(where: { $0.id == id }) {
            currency = account.currency.uppercased()
            // Property has no transactions, so it opens where its values are.
            if account.isEnteredByHand, transaction == nil, category == nil, merchant == nil, selection == nil {
                propertyRequest = account.isProperty ? id : feature(PropertyBook.self).items.first { $0.value.loan == id }?.key
                destination = .accounts
                return
            }
        }
        if let date = transaction?.date ?? day ?? month { selectionDate = date }
        ledgerRequest = LedgerRequest(accountID: id, category: category, merchant: merchant, rowKey: transaction.map(Self.rowKey),
                                      day: day, budget: budget, flow: flow, selection: selection, allTime: allTime)
        transactionsAllTime = allTime
        destination = .transactions
    }

    var reference: Date {
        #if DEBUG
        if isSample { return Self.sampleDate }
        #endif
        return Date()
    }

    var cloudModelsAllowed: Bool { personalReady && !intelligence.privacySettingsUnavailable }
    @ObservationIgnored var subscriptionCache: (saved: Data?, book: SubscriptionBook)?
    @ObservationIgnored private var worthCache: (revision: UInt64, currency: String, limit: Date, value: Decimal?)?
    var currentWorth: Decimal? {
        let limit = throughToday
        if let cached = worthCache, cached.revision == ledgerRevision, cached.currency == currency, cached.limit == limit {
            return cached.value
        }
        let worth = analytics.netWorthHistory(ending: limit, months: 1).last?.amount
        worthCache = (ledgerRevision, currency, limit, worth)
        return worth
    }
    var personalReady: Bool { isReady && !isSample && !isLocked }
    var currencies: [String] { Array(Set(snapshot.accounts.map { $0.currency.uppercased() } + [currency])).sorted() }
    /// Built once for each change to the ledger, the currency or the category groups: every screen asks for it many times.
    var analytics: LedgerAnalytics {
        if let cached = analyticsCache, cached.revision == ledgerRevision, cached.currency == currency,
           cached.value.placements == overlay.categoryGroups { return cached.value }
        var analytics = LedgerAnalytics(snapshot: snapshot, currency: currency)
        analytics.placements = overlay.categoryGroups
        analyticsCache = (ledgerRevision, currency, analytics)
        return analytics
    }
    @ObservationIgnored private var analyticsCache: (revision: UInt64, currency: String, value: LedgerAnalytics)?
    /// The last moment of today. Statement rows are dated at noon, so a cutoff of "now" would leave out
    /// today's rows all morning.
    var throughToday: Date {
        let calendar = Calendar.current
        return (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: reference)) ?? reference).previousLedgerInstant
    }
    /// The end of the last day the ledger has a posted entry for in this currency, never after today.
    /// "So far this month" means so far as the records go: with a statement that ends on the 5th, ten
    /// days of nothing are not ten days of spending nothing.
    @ObservationIgnored private var recordsCache: (revision: UInt64, currency: String, limit: Date, value: Date)?
    var recordsThrough: Date {
        let limit = throughToday
        if let cached = recordsCache, cached.revision == ledgerRevision, cached.currency == currency, cached.limit == limit {
            return cached.value
        }
        let value = latestPostedDay(through: limit)
        recordsCache = (ledgerRevision, currency, limit, value)
        return value
    }

    private func latestPostedDay(through limit: Date) -> Date {
        let calendar = Calendar.current
        let ids = Set(snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }.map(\.id))
        guard let latest = snapshot.transactions.lazy.filter({ !$0.isPending && $0.date <= limit && ids.contains($0.accountID) }).map(\.date).max(),
              let next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: latest)) else { return limit }
        return min(limit, next.previousLedgerInstant)
    }
    var periodEnd: Date {
        let end = Calendar.current.dateInterval(of: .month, for: selectionDate)?.end.previousLedgerInstant ?? selectionDate
        return min(end, throughToday)
    }
    var periodTransactions: [LedgerTransaction] { ledgerEntries(allTime: false) }
    func ledgerEntries(allTime: Bool, selection: LedgerSelection? = nil) -> [LedgerTransaction] {
        Self.entries(in: snapshot, currency: currency, month: selectionDate, through: throughToday,
                     allTime: allTime, selection: selection)
            .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    nonisolated static func entries(in snapshot: LedgerSnapshot, currency: String, month: Date, through: Date,
                                    allTime: Bool, selection: LedgerSelection?) -> [LedgerTransaction] {
        let ids = Set(snapshot.accounts.filter { $0.currency.uppercased() == currency }.map(\.id))
        // Selected evidence may span multiple months. Resolve the month boundaries only once per query.
        let interval = allTime || selection != nil ? nil : Calendar.current.dateInterval(of: .month, for: month)
        return snapshot.transactions.filter { row in
            guard row.date <= through, ids.contains(row.accountID) else { return false }
            if let selection { return selection.includes(row) }
            guard let interval else { return allTime }
            return row.date >= interval.start && row.date < interval.end
        }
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
        #if DEBUG
        if defaults.bool(forKey: "personalWorkspace") {
            isSample = false
            snapshot = LedgerSnapshot()
            preferences = WorkspacePreferences()
            isLocked = true
        } else { openSample(restoringHandoff: true) }
        // Lets a design check open the sample workspace on a given screen: `-stashedDestination Budgets`.
        if isSample, let screen = defaults.string(forKey: "stashedDestination").flatMap(Destination.init(rawValue:)) { destination = screen }
        // Puts worked answers on a sample workbook page, so its layout can be checked: `-stashedAsk 2`.
        let seeded = defaults.integer(forKey: "stashedAsk")
        if isSample, seeded > 0, let page = addWorkbookPage() {
            let calendar = Calendar.current
            let month = calendar.dateInterval(of: .month, for: reference)?.start ?? reference
            let half = calendar.date(byAdding: .month, value: -5, to: month)
            let samples: [(String, LedgerQuestion)] = [
                ("How much did I spend each month since June?", LedgerQuestion(intent: .spending, start: half, grouping: .month)),
                ("Where did my money go this month?", LedgerQuestion(intent: .spending, start: month, grouping: .category)),
                ("What were my largest purchases this month?", LedgerQuestion(intent: .largest, start: month)),
            ]
            for (text, question) in samples.prefix(seeded) {
                addWorkbookEntry(Workbook.Entry(question: text, asked: reference, answer: .search(question, engine: nil)), to: page)
            }
        }
        #else
        isLocked = true
        #endif
        if !isSample { isNewWorkspace = (try? vault.status()) == .empty }
        await prepareReminders()
        periodicSync = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
                guard let self else { return }
                await self.synchronize(automatic: true)
            }
        }
    }

    /// Deletes everything in the personal workspace, on the owner's request from an unlocked workspace,
    /// and closes it. Opening the personal workspace afterwards starts an empty one with a new recovery key.
    func erasePersonalWorkspace() async {
        guard personalReady, !isBusy, currentOperation == nil else { return }
        guard plaid == nil, !plaidUnavailable, !hasLegacyPlaid else {
            errorMessage = "Disconnect Plaid in Add Data before erasing. This keeps the credentials available until access has been revoked."
            return
        }
        guard !chatGPTBusy else {
            errorMessage = "Finish connecting or disconnecting ChatGPT before erasing this workspace."
            return
        }
        let connections = chatGPTProfiles
        let references = intelligence.keyReferences
        store?.close()
        store = nil
        do {
            try vault.erase()
        } catch {
            lock()
            errorMessage = "The workspace could not be erased: " + error.localizedDescription
            return
        }
        await PaymentNotifications.clear()
        if bankAccess != nil { await AlertNotifications.clear() }
        defaults.removeObject(forKey: "lastAutoAttempt")
        lock()
        #if DEBUG
        isLocked = false
        openSample()
        #endif
        notice = "Personal workspace erased. Open it again to start a new, empty one."
        let opened = session
        for connection in connections {
            guard let reference = connection.credential else { continue }
            let revoked = try? await ChatGPTVault.signOut(reference: reference, registration: connection.registration)
            if session == opened && revoked != true {
                errorMessage = "The workspace was erased. Sign-out couldn’t be confirmed. Disconnect Stashed in ChatGPT settings."
            }
        }
        for (name, reference) in references {
            guard let service = KeychainVault.ModelService(rawValue: name) else { continue }
            do { try await Self.background { try KeychainVault.deleteModelKey(service, reference: reference) } }
            catch {
                if session == opened { errorMessage = "The workspace was erased. Keychain couldn’t remove all model keys. Revoke them with your providers." }
            }
        }
    }

    #if DEBUG
    func openSample(restoringHandoff: Bool = false) {
        guard !isBusy else { return }
        if !restoringHandoff { queuedPurchase = nil }
        clearWorkspaceDetails()
        privacyMonitor.disarm()
        store?.close()
        store = nil
        hasConnection = false
        isSample = true
        isLocked = false
        isReady = true
        if !restoringHandoff { defaults.set(false, forKey: "personalWorkspace") }
        selectionDate = Self.sampleDate
        preferences = samplePreferences
        overlay = sampleOverlay
        reviewDecisions = sampleReviewDecisions
        intelligence = sampleIntelligence
        modelSuggestions = sampleModelSuggestions
        cloudLog = sampleCloudLog
        workbook = sampleWorkbook
        records = sampleRecords
        imports = []
        currency = "USD"
        apply(SampleLedger.make(reference: Self.sampleDate))
        applyQueuedPurchase()
    }

    #endif

    /// The only interactive local authentication in Stashed. Never escalate a
    /// biometric failure into a request for the Mac account password.
    static func authenticateUnlock(_ context: LAContext) async throws -> Bool {
        context.localizedFallbackTitle = ""
        return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                localizedReason: "Unlock your Stashed personal workspace.")
    }

    func openPersonal() async {
        let opened = await performOperation(protectedAccess: true) { try await self.activatePersonal() }
        if opened, canSync, !showingAddData { await synchronize(automatic: true) }
    }

    func performOperation(automatic: Bool = false, protectedAccess: Bool = false, _ action: @escaping @MainActor () async throws -> Void) async -> Bool {
        guard currentOperation == nil else { return false }
        if protectedAccess && (chatGPTBusy || planReaders > 0) {
            errorMessage = "Finish the ChatGPT access request first."
            return false
        }
        let generation = session
        interactiveOperation = protectedAccess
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
                if automatic || (error is PlaidKeychainError && self.bankPaused) { self.notice = error.localizedDescription }
                else { self.errorMessage = error.localizedDescription }
                return false
            }
        }
        currentOperation = job
        let result = await job.value
        if generation == session {
            currentOperation = nil
            interactiveOperation = false
            isBusy = false
        }
        return result
    }

    nonisolated static func background<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try await work()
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
            if unlockedAuthentication?.context !== context { context.invalidate() }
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
            guard generation == session, authenticationContext === context else { throw CancellationError() }
            context.interactionNotAllowed = true
            let authentication = OwnerAuthentication(context)
            try await openWorkspace { try vault.open(authentication: authentication) }
            try Task.checkCancellation()
            guard generation == session, personalReady else { throw CancellationError() }
            unlockedAuthentication = authentication
        }
        openingPersonal = false
        applyQueuedPurchase()
    }

    /// Opens the ledger in the background, then replaces whatever the window was showing.
    func openWorkspace(_ open: @escaping @Sendable () throws -> LedgerVault.Opening) async throws {
        let bankAccess = self.bankAccess
        let (opening, ledger, settings, connected, delay) = try await Self.background {
            let opening = try open()
            let settings = try opening.store.workspace()
            let delay = try? opening.store.setting(Self.lockDelaySetting)
            return (opening, try opening.store.snapshot(), settings,
                    try? Self.bankConnection(in: opening.store, legacy: bankAccess), delay)
        }
        let (edits, history, decisions, drafts) = try await Self.background {
            (try opening.store.overlay(), try opening.store.imports(), try ReviewDecisions.load(from: opening.store),
             try opening.store.statementDrafts())
        }
        let (modelSettings, suggestions, sentLog) = try await Self.background {
            (try IntelligenceSettings.load(from: opening.store), try ModelSuggestionCache.load(from: opening.store),
             try CloudLog.load(from: opening.store))
        }
        // Opening a real workspace from the demo must use the real clock.
        let cutoff = Calendar.current.dateInterval(of: .day, for: .now)?.end.previousLedgerInstant ?? .now
        let linked = try await Self.background { try? PlaidWorkspace.load(opening.store) }
        let projection = try await preparedLedger(ledger, overlay: edits, through: cutoff)
        let (pages, planning) = try await Self.background {
            (try Workbook.load(from: opening.store), try PlanningRecords.load(from: opening.store))
        }
        try Task.checkCancellation()
        await prepareReminders()
        try Task.checkCancellation()
        clearWorkspaceDetails()
        self.store = opening.store
        statementDrafts = drafts
        self.isLocked = false
        isNewWorkspace = false
        unlockIssue = nil
        pendingRecoveryKey = opening.newRecoveryKey
        recoveryConfirmed = opening.recoveryConfirmed
        keyProtection = opening.protection
        preferences = settings
        overlay = edits
        reviewDecisions = decisions
        intelligence = modelSettings
        modelSuggestions = suggestions
        cloudLog = sentLog
        workbook = pages
        records = planning
        imports = history
        isSample = false
        hasConnection = connected ?? false
        loadPlaid(linked)
        if let delay, delay.count == 1, let value = delay.first, Self.lockDelays.contains(Int(value)) {
            lockMinutes = Int(value)
        }
        privacyMonitor.arm(after: lockMinutes == 5 ? nil : TimeInterval(lockMinutes * 60))
        isReady = true
        selectionDate = .now
        notice = connected == nil ? "Your bank connection is unavailable. You can review your saved records." : nil
        currency = ledger.accounts.contains { $0.currency == "USD" } ? "USD" : (ledger.accounts.first?.currency.uppercased() ?? "USD")
        present(ledger, preparation: projection)
        schedulePlaidCatchUp()
        scheduleLocalPurchaseCategories()
        startConnector()
        defaults.set(true, forKey: "personalWorkspace")
    }

    /// Whether the ledger holds bank credentials, after moving any that an earlier release
    /// left in the login Keychain into the encrypted ledger.
    nonisolated static func bankConnection(in store: LedgerStore, legacy: LegacyBankAccess?) throws -> Bool {
        guard let legacy else { return false }
        if try store.bankAccessURL() == nil, let address = try legacy.read() {
            try store.setBankAccessURL(address)
        }
        let connected = try store.bankAccessURL() != nil
        // Best effort: a copy left behind is removed on the next unlock.
        if connected { try? legacy.delete() }
        return connected
    }

    private func clearWorkspaceDetails() {
        stopConnector()
        monthReview = nil
        workspaceHidden = false
        pulseQuestion = nil
        insightRequest = nil
        budgetRequest = nil
        addingProperty = false
        openedProperty = nil
        propertyRequest = nil
        unlockedAuthentication?.context.invalidate()
        unlockedAuthentication = nil
        lockMinutes = 5
        chatGPTAccess.clear()
        chatGPTTask?.cancel()
        chatGPTTask = nil
        chatGPTBusy = false
        planReaders = 0
        interactiveOperation = false
        chatGPTMessage = nil
        welcomeChatGPT = false
        cancelPlaidCatchUp()
        reviewTask?.cancel()
        reviewTask = nil
        localPurchaseTask?.cancel()
        localPurchaseTask = nil
        bankHelper?.invalidate()
        plaidRecovery = [:]
        plaid = nil
        plaidReceipts = [:]
        alertTask?.cancel()
        alertTask = nil
        clearDesk()
        payCheckTask?.cancel()
        payCheckTask = nil
        payChecks = []
        bankGaps = []
        plaidAccountIDs = [:]
        plaidFirstPosting = [:]
        hasLegacyPlaid = false
        plaidUnavailable = false
        plaidProblems = [:]
        plaidReviews = [:]
        sandboxPreview = nil
        journal = nil
        screenReports.removeAll()
        analyticsCache = nil
        categoryIndex = nil
        recordsCache = nil
        tagCache = nil
        privateNames = nil
        lastDecision = nil
        worthCache = nil
        subscriptionCache = nil
        lastStatementGroup = nil
        failedStatements = []
        statementDrafts = []
        showingStatementReview = false
        deferredDocuments = []
        readingStatements = false
        committingStatements = false
        reviewBeforeImport = false
        ledgerRequest = nil
        purchaseAmount = ""
        purchaseCategory = "Shopping"
        purchaseMerchant = ""
        notice = nil
        errorMessage = nil
        learned = nil
        watched = nil
        foresight = nil
        suggesting = nil
        endAssistantChats()
        // A helper that saw this ledger's merchants ends with it.
        models.ledgerLocked()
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
        destination = .cards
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
        SensitivePasteboard.clearIfStillOurs()
        guard protectLedger else { return }
        isSample = false
        store?.close()
        store = nil
        rawSnapshot = LedgerSnapshot()
        staleCategories = []
        snapshot = LedgerSnapshot()
        historyMonths = [:]
        preferences = WorkspacePreferences()
        overlay = LedgerOverlay()
        hiddenTransactions = []
        health = LedgerHealth(accounts: [], unconfirmedTransfers: 0)
        insightRequest = nil
        budgetRequest = nil
        suggestedTransfers = []
        reviewDecisions = ReviewDecisions()
        recentDecision = nil
        intelligence = IntelligenceSettings()
        modelSuggestions = ModelSuggestionCache()
        cloudLog = CloudLog()
        workbook = Workbook()
        records = PlanningRecords()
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
        pulseQuestion = nil
        destination = .today
        ledgerRevision &+= 1
    }

    @discardableResult
    func updatePreferences(book: BudgetBook? = nil, _ change: (inout WorkspacePreferences) -> Void) -> Bool {
        guard isReady, !isLocked else { return false }
        var updated = preferences
        change(&updated)
        // A changed limit is noted, so a budget that carries over judges earlier months by the limit they had.
        let known = budgetBook
        var budgets = book ?? known
        if book == nil { budgets.follow(preferences.budgets, updated.budgets, in: budgetMonth) }
        if budgets != known, !updateFeature(BudgetBook.self, { $0 = budgets }) { return false }
        do {
            #if DEBUG
            if isSample { samplePreferences = updated }
            #endif
            if !isSample {
                guard let store else { throw AppIssue.workspaceUnavailable }
                try store.saveWorkspace(updated)
            }
            preferences = updated
            return true
        } catch {
            if budgets != known { updateFeature(BudgetBook.self) { $0 = known } }
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Immutable results of a single ledger read. The UI only publishes the finished snapshot.
    struct PreparedLedger: Sendable {
        let months: [String: Set<Date>]
        let changes: [CategoryRefresh.Change]
        let journal: EconomicLedger?
        let presented: PresentedLedger
        let health: LedgerHealth
        let categories: CategoryIndex

        nonisolated init(_ ledger: LedgerSnapshot, overlay: LedgerOverlay, through: Date,
                         months: [String: Set<Date>]? = nil, changes: [CategoryRefresh.Change]? = nil) {
            self.months = months ?? ledger.activeMonths()
            self.changes = changes ?? CategoryRefresh.changes(in: ledger.transactions)
            // The rollback switch applies to every screen, including background refreshes.
            let legacy = ProcessInfo.processInfo.arguments.contains("-legacyReports")
            journal = legacy ? nil : EconomicLedger(snapshot: ledger, overlay: overlay)
            presented = journal?.presented ?? ledger.presented(with: overlay)
            categories = CategoryIndex(snapshot: presented.snapshot, raw: ledger, edits: overlay)
            health = LedgerHealth.check(presented, stored: ledger, asOf: through)
        }
    }

    func preparedLedger(_ ledger: LedgerSnapshot, overlay: LedgerOverlay, through: Date? = nil) async throws -> PreparedLedger {
        let cutoff = through ?? throughToday
        let generation = session, revision = ledgerRevision
        let ready = try await Self.background { PreparedLedger(ledger, overlay: overlay, through: cutoff) }
        guard generation == session, revision == ledgerRevision else { throw CancellationError() }
        return ready
    }

    /// Use only for metadata with no effect on the presented transactions or balances.
    func updateOverlayMetadata(_ next: LedgerOverlay) { overlay = next }
    func updateImportHistory(_ history: [ImportRecord]) { imports = history }

    func present(_ ledger: LedgerSnapshot, overlay: LedgerOverlay? = nil, imports: [ImportRecord]? = nil,
                 preparation: PreparedLedger? = nil) {
        if let overlay { self.overlay = overlay }
        if let imports { self.imports = imports }
        if let preparation { publish(ledger, preparation) }
        else { apply(ledger) }
    }

    func apply(_ ledger: LedgerSnapshot) {
        let sameRows = ledger.transactions == rawSnapshot.transactions
        let sameHistory = sameRows && ledger.accounts == rawSnapshot.accounts && ledger.balances == rawSnapshot.balances
        publish(ledger, PreparedLedger(ledger, overlay: overlay, through: throughToday,
                                      months: sameHistory ? historyMonths : nil, changes: sameRows ? staleCategories : nil))
    }

    private func publish(_ ledger: LedgerSnapshot, _ ready: PreparedLedger) {
        categoryIndex = ready.categories
        historyMonths = ready.months
        staleCategories = ready.changes
        rawSnapshot = ledger
        journal = ready.journal
        snapshot = ready.presented.snapshot
        hiddenTransactions = ready.presented.hidden
        suggestedTransfers = ready.presented.suggestedTransfers
        health = ready.health
        ledgerRevision &+= 1
        schedulePayEvidence()
        scheduleAlerts()
        scheduleDesk()
    }

    nonisolated static func rowKey(_ row: LedgerTransaction) -> String { TransactionKey(row).rowKey }

    private func prepareReminders() async {
        guard !preparedReminders, bankAccess != nil else { return }
        preparedReminders = true
        await PaymentNotifications.prepare(enabled: defaults.bool(forKey: "paymentReminders"))
    }

    func refreshReminders() async {
        guard defaults.bool(forKey: "paymentReminders"), !isSample else { return }
        let generation = session
        let revision = ledgerRevision
        var bufferDates: [Date] = []
        if defaults.bool(forKey: "forecastReminders") {
            let context = ForecastContext(analytics: analytics, bills: activeBills, through: throughToday, records: records)
            bufferDates = (try? await Self.background { context.cashForecasts.compactMap(\.shortfallDate) }) ?? []
        }
        guard !Task.isCancelled, generation == session, revision == ledgerRevision, personalReady,
              defaults.bool(forKey: "paymentReminders") else { return }
        do { try await PaymentNotifications.refresh(snapshot, now: .now, excluding: notRecurring,
                                                    bufferDates: defaults.bool(forKey: "forecastReminders") ? bufferDates : []) }
        catch { if !Task.isCancelled && !isLocked { errorMessage = "The ledger was saved. Payment reminders could not be scheduled." } }
    }
}
