import Foundation
import FinanceCloud
import FinanceCore
import FinanceIntegrations
import FinanceIntelligence
import FinanceStorage
import FoundationModels

/// What the person entered for planning, and what Stashed worked out about their merchants.
/// Saved inside the encrypted ledger; in memory for the sample; dropped on lock.
struct PlanningRecords: Codable, Equatable, Sendable {
    /// Rates and minimum payments for cards and loans, one per account.
    var markets: [String:MarketHistory] = [:]
    var saleBasis: [String:Decimal] = [:]
    var detailsAsOf: [String:Date] = [:]
    var incompleteDetails = Set<String>()
    var investmentActivity: [String: [InvestmentEvent]] = [:]
    var linkedDebt: Set<String> = []
    var positions: [Position] = []
    var scenarios: [String: RetirementScenario] = [:]
    var taxTags: [String: String] = [:]
    var debts: [DebtTerms] = []
    var refunds: [ExpectedRefund] = []
    /// What was read from a receipt, by the row key of the transaction it belongs to. The image isn't kept.
    var receipts: [String: Receipt] = [:]
    /// A model's answer about who a charge is from, by `MerchantName.key`, so each merchant is asked about once.
    var explanations: [String: ChargeExplanation] = [:]
    /// Merchants a model was asked about and couldn't name.
    var unexplained: Set<String> = []
    /// Keep the original shared default for existing workspaces. New edits belong to one account.
    var cushion: Decimal = 0
    var cushions: [String: Decimal] = [:]

    func cushion(for account: String) -> Decimal { cushions[account] ?? cushion }

    /// The account savings contributions come out of. Nil means the first account with a forecast.
    var setAsideAccountID: String?

    /// Each `WorkspaceFeature`'s document, by its key. One this version doesn't know is kept as it is.
    var features: [String: Data] = [:]

    static let setting = "planning.records.v1"

    /// Moves what was saved about one account to the account it was merged into. `moves` gives, for each of its
    /// transactions, the one that stands for it now. Where both have something, the kept account's stays.
    /// Doing it twice changes nothing.
    mutating func follow(_ moves: [TransactionKey: TransactionKey], from source: String, into target: String) {
        for (old, receipt) in receipts {
            guard let key = TransactionKey(rowKey: old), let new = moves[key]?.rowKey, new != old else { continue }
            receipts[old] = nil
            if receipts[new] == nil { receipts[new] = receipt }
        }
        let known = Set(refunds.map(\.purchase))
        refunds = refunds.compactMap { refund in
            guard let new = moves[refund.purchase], new != refund.purchase else { return refund }
            var moved = refund
            moved.purchase = new
            return known.contains(new) ? nil : moved
        }
        if let kept = cushions.removeValue(forKey: source), cushions[target] == nil { cushions[target] = kept }
        if setAsideAccountID == source { setAsideAccountID = target }
        if let index = debts.firstIndex(where: { $0.accountID == source }) {
            if debts.contains(where: { $0.accountID == target }) { debts.remove(at: index) } else { debts[index].accountID = target }
        }
        var book = feature(SubscriptionBook.self)
        book.follow(from: source, into: target)
        // Settings that can't be written stay as they were.
        try? setFeature(book)
    }

    init() {}

    // Records saved before a field existed still load.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        markets = try values.decodeIfPresent([String:MarketHistory].self, forKey: .markets) ?? [:]
        saleBasis = try values.decodeIfPresent([String:Decimal].self, forKey: .saleBasis) ?? [:]
        detailsAsOf = try values.decodeIfPresent([String:Date].self, forKey: .detailsAsOf) ?? [:]
        incompleteDetails = try values.decodeIfPresent(Set<String>.self, forKey: .incompleteDetails) ?? []
        investmentActivity = try values.decodeIfPresent([String: [InvestmentEvent]].self, forKey: .investmentActivity) ?? [:]
        linkedDebt = try values.decodeIfPresent(Set<String>.self, forKey: .linkedDebt) ?? []
        positions = try values.decodeIfPresent([Position].self, forKey: .positions) ?? []
        scenarios = try values.decodeIfPresent([String: RetirementScenario].self, forKey: .scenarios) ?? [:]
        taxTags = try values.decodeIfPresent([String: String].self, forKey: .taxTags) ?? [:]
        debts = try values.decodeIfPresent([DebtTerms].self, forKey: .debts) ?? []
        refunds = try values.decodeIfPresent([ExpectedRefund].self, forKey: .refunds) ?? []
        receipts = try values.decodeIfPresent([String: Receipt].self, forKey: .receipts) ?? [:]
        explanations = try values.decodeIfPresent([String: ChargeExplanation].self, forKey: .explanations) ?? [:]
        unexplained = try values.decodeIfPresent(Set<String>.self, forKey: .unexplained) ?? []
        cushion = try values.decodeIfPresent(Decimal.self, forKey: .cushion) ?? 0
        cushions = try values.decodeIfPresent([String: Decimal].self, forKey: .cushions) ?? [:]
        setAsideAccountID = try values.decodeIfPresent(String.self, forKey: .setAsideAccountID)
        features = try values.decodeIfPresent([String: Data].self, forKey: .features) ?? [:]
    }

    static func load(from store: LedgerStore) throws -> PlanningRecords {
        guard let data = try store.setting(setting) else { return PlanningRecords() }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

/// The merchant index for search by meaning, built from one revision of the ledger.
/// Never saved, dropped on lock.
struct ForesightCache {
    let revision: UInt64
    let search: MeaningSearch
}

/// One currency, cutoff and set of reported balances for all the forecasts in a report.
/// This value has no connection to the live workspace and can be built on a worker.
struct ForecastContext: Sendable {
    let ledger: LedgerSnapshot
    private let calendar: Calendar
    private let currency: String
    private let bills: [RecurringPayment]
    private let through: Date
    private let cushion: Decimal
    private let cushions: [String: Decimal]
    private let setAsideAccountID: String?

    init(analytics: LedgerAnalytics, bills: [RecurringPayment], through: Date, records: PlanningRecords = PlanningRecords()) {
        var snapshot = analytics.snapshot
        snapshot.accounts = analytics.reportedAccounts(asOf: through)
        ledger = snapshot
        calendar = analytics.calendar
        currency = analytics.currency
        self.bills = bills
        self.through = through
        cushion = records.cushion
        cushions = records.cushions
        setAsideAccountID = records.setAsideAccountID
    }

    var paydayForecasts: [PaydayForecast] {
        PaydayForecaster.forecasts(snapshot: ledger, bills: bills, asOf: through, calendar: calendar)
    }

    var cashForecasts: [CashForecast] {
        CashForecaster.forecasts(snapshot: ledger, bills: bills, asOf: through, floor: cushion, floors: cushions, calendar: calendar)
    }

    func cashForecast(accountID: String, days: Int = 90, whatIfs: [WhatIf] = []) -> CashForecast? {
        CashForecaster.forecast(accountID: accountID, snapshot: ledger, bills: bills, asOf: through, days: days,
                                whatIfs: whatIfs, floor: cushions[accountID] ?? 0, calendar: calendar)
    }

    func safeToSpend(goals: [SavingsPlan]) -> [SafeToSpend] {
        func compute(_ setAside: [String: Decimal]) -> [SafeToSpend] {
            CashForecaster.safeToSpend(snapshot: ledger, bills: bills, asOf: through, monthlySetAside: setAside,
                                       cushion: cushion, cushions: cushions, calendar: calendar)
        }
        let plain = compute([:])
        let monthly = goals.filter { $0.currency.uppercased() == currency && $0.saved < $0.target }
            .reduce(Decimal.zero) { $0 + max(0, min($1.monthly, $1.target - $1.saved)) }
        guard monthly > 0, let account = plain.first(where: { $0.accountID == setAsideAccountID }) ?? plain.first else { return plain }
        return compute([account.accountID: monthly])
    }

    func pastBalances(of account: FinancialAccount, days: Int) -> [BalancePoint] {
        Self.pastBalances(of: account, days: days, calendar: calendar, snapshot: ledger)
    }

    /// Count back from the reported balance using only visible, posted rows.
    static func pastBalances(of account: FinancialAccount, days: Int, calendar: Calendar, snapshot: LedgerSnapshot) -> [BalancePoint] {
        var day = calendar.startOfDay(for: account.asOf)
        let count = max(0, days)
        let first = calendar.date(byAdding: .day, value: -count, to: day) ?? .distantPast
        var moved = [Date: Decimal]()
        for row in snapshot.transactions where row.accountID == account.id && !row.isPending && row.date >= first {
            moved[calendar.startOfDay(for: row.date), default: 0] += row.amount
        }
        var balance = account.balance
        var points = [BalancePoint(date: day, amount: balance)]
        for _ in 0..<count {
            balance -= moved[day] ?? 0
            guard let earlier = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = earlier
            points.append(BalancePoint(date: day, amount: balance))
        }
        return points.reversed()
    }
}

extension AppState {
    @discardableResult
    func updateRecords(_ change: (inout PlanningRecords) -> Void) -> Bool {
        guard isReady, !isLocked else { return false }
        var next = records
        change(&next)
        guard next != records else { return true }
        if isSample {
            sampleRecords = next
            records = next
            return true
        }
        guard let store else { errorMessage = AppIssue.workspaceUnavailable.localizedDescription; return false }
        do {
            try store.setSetting(JSONEncoder().encode(next), for: PlanningRecords.setting)
            records = next
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private var currencyAccountIDs: Set<String> {
        Set(snapshot.accounts.filter { $0.currency.uppercased() == currency }.map(\.id))
    }

    /// Resolve only current, unmasked names. A previously selected row may predate a privacy change.
    private func descriptor(_ row: LedgerTransaction) -> String? {
        guard isReady, !isLocked, row.merchant != LedgerOverlay.privateLabel,
              let original = rawSnapshot.transactions.first(where: { TransactionKey($0) == row.ledgerKey }),
              original.merchant == row.merchant, !overlay.isPrivate(original) else { return nil }
        return original.merchant
    }

    // MARK: Forecast and safe to spend

    /// The account's balance at the end of each of the last `days` days, oldest first, counted
    /// back from its reported balance through the visible posted rows.
    func pastBalances(of account: FinancialAccount, days: Int, calendar: Calendar) -> [BalancePoint] {
        ForecastContext.pastBalances(of: account, days: days, calendar: calendar, snapshot: snapshot)
    }

    /// Anchor every forecast to the same balance reports as Accounts and Net Worth.
    var forecastLedger: LedgerSnapshot {
        ForecastContext(analytics: analytics, bills: [], through: throughToday).ledger
    }

    private var forecastContext: ForecastContext {
        ForecastContext(analytics: analytics, bills: activeBills, through: throughToday, records: records)
    }

    /// A 90-day forecast for each cash account in the current currency that has a recent
    /// balance and 13 weeks of history.
    var cashForecasts: [CashForecast] {
        guard isReady else { return [] }
        return forecastContext.cashForecasts
    }

    /// One account's forecast with what-ifs tried on it. The ledger doesn't change.
    func cashForecast(accountID: String, days: Int = 90, whatIfs: [WhatIf] = []) -> CashForecast? {
        guard isReady else { return nil }
        return forecastContext.cashForecast(accountID: accountID, days: days, whatIfs: whatIfs)
    }

    /// Unfinished savings goals come out of the chosen cash account or the first eligible account.
    var safeToSpend: [SafeToSpend] {
        guard isReady else { return [] }
        return forecastContext.safeToSpend(goals: preferences.goals)
    }

    @discardableResult
    func setCushion(_ amount: Decimal, for accountID: String) -> Bool {
        guard currencyAccountIDs.contains(accountID), amount >= 0, CurrencyPrecision.rounded(amount, currency: currency) == amount else { return false }
        let saved = updateRecords { $0.cushions[accountID] = amount }
        if saved { Task { await refreshReminders() } }
        return saved
    }

    func setSetAsideAccount(_ accountID: String?) { updateRecords { $0.setAsideAccountID = accountID } }

    // MARK: Recurring

    /// Yearly and quarterly charges due in the next 30 days, in the current currency.
    var upcomingRenewals: [RecurringPayment] {
        guard isReady else { return [] }
        return analytics.renewals(asOf: throughToday).filter { !notRecurring.contains($0.id) }
    }

    // MARK: Why spending changed

    /// The selected month so far against the same days of the month before.
    var monthChange: SpendingChange? {
        guard isReady else { return nil }
        return analytics.monthChange(containing: selectionDate, through: periodEnd)
    }

    /// A month in figures and fixed sentences. Nil for a month with no activity.
    func recap(of month: Date) -> MonthlyRecap? {
        guard isReady else { return nil }
        return MonthlyRecap.make(snapshot: snapshot, month: month, currency: currency)
    }

    // MARK: Suggested budgets

    var budgetSuggestions: [BudgetSuggestion] {
        guard isReady else { return [] }
        let budgets = preferences.budgets.filter { $0.isInCurrency(currency) }.map { BudgetPlan(category: $0.category, limit: $0.limit) }
        // A budget that carries over is meant to run over in some months and under in others, so its limit isn't questioned.
        let book = budgetBook
        let carrying = Set(preferences.budgets.filter { $0.isInCurrency(currency) && book[$0.id]?.isOn == true }.map { SpendingCategory.key($0.category) })
        return analytics.suggestedBudgets(asOf: throughToday, budgets: budgets).filter { $0.current == nil || !carrying.contains($0.id) }
    }

    /// Saves a suggested limit as the category's budget in the current currency.
    @discardableResult
    func accept(_ suggestion: BudgetSuggestion) -> Bool {
        let code = currency
        return updatePreferences { preferences in
            if let index = preferences.budgets.firstIndex(where: {
                $0.isInCurrency(code) && SpendingCategory.key($0.category) == SpendingCategory.key(suggestion.category)
            }) {
                preferences.budgets[index].limit = suggestion.suggested
            } else {
                preferences.budgets.append(BudgetLimit(category: suggestion.category, limit: suggestion.suggested, currency: code))
            }
        }
    }

    // MARK: Debt

    /// Cards and loans in the current currency that owe something and have terms.
    var debts: [Debt] {
        guard isReady else { return [] }
        let ids = currencyAccountIDs
        return DebtPlanner.debts(in: LedgerSnapshot(accounts: snapshot.accounts.filter { ids.contains($0.id) }), terms: records.debts)
    }

    /// Saves one account's terms. False when the account isn't a card or loan, or the figures can't be right.
    @discardableResult
    func setDebtTerms(_ terms: DebtTerms) -> Bool {
        guard let account = snapshot.accounts.first(where: { $0.id == terms.accountID }), [.credit, .loan].contains(account.kind),
              (0...100).contains(terms.apr), terms.minimumPayment >= 0, (terms.creditLimit ?? 1) > 0,
              terms.dueDay.map((1...31).contains) ?? true else { return false }
        return updateRecords { records in
            records.linkedDebt.remove(terms.accountID)
            records.debts.removeAll { $0.accountID == terms.accountID }
            records.debts.append(terms)
        }
    }

    func removeDebtTerms(accountID: String) {
        updateRecords { records in
            records.linkedDebt.remove(accountID)
            records.debts.removeAll { $0.accountID == accountID }
        }
    }

    /// Interest charged to an account in the last 12 months, with the rows behind it.
    func interestCharged(accountID: String) -> (total: Decimal, rows: [LedgerTransaction]) {
        guard isReady, let account = snapshot.accounts.first(where: { $0.id == accountID }),
              let start = Calendar.current.date(byAdding: .year, value: -1, to: reference) else { return (0, []) }
        return LedgerAnalytics(snapshot: snapshot, currency: account.currency).interestCharged(accountID: accountID, from: start, to: reference)
    }

    // MARK: Refunds

    /// Every refund the person is waiting for, in the order they marked them.
    var refundStatuses: [RefundStatus] {
        guard isReady, !records.refunds.isEmpty else { return [] }
        return RefundTracker.status(of: records.refunds, in: snapshot, asOf: throughToday)
    }

    /// Marks a purchase as one that should come back, in full unless `amount` says otherwise.
    @discardableResult
    func expectRefund(for row: LedgerTransaction, amount: Decimal? = nil, days: Int = 14) -> Bool {
        guard row.amount < 0, row.splitParentID == nil, amount.map({ $0 > 0 && $0 <= -row.amount }) ?? true, (1...365).contains(days) else { return false }
        let expected = ExpectedRefund(purchase: row.ledgerKey, amount: amount, markedOn: reference, days: days)
        return updateRecords { records in
            records.refunds.removeAll { $0.id == expected.id }
            records.refunds.append(expected)
        }
    }

    func forgetRefund(_ id: String) { updateRecords { $0.refunds.removeAll { $0.id == id } } }

    // MARK: Search by meaning

    /// Merchants that fit what the text means, best first. Uses Apple's on-device embedding once
    /// `prepareMeaningSearch()` has indexed this revision of the ledger, and words and everyday
    /// ideas until then.
    func merchants(meaning text: String) -> [MeaningSearch.Match] {
        guard isReady, !isLocked else { return [] }
        return meaningIndex.merchants(matching: text)
    }

    /// The transactions of every merchant that fits, narrowed by the ledger's own filters.
    func transactions(meaning text: String, query: LedgerQuery = LedgerQuery()) -> [LedgerTransaction] {
        guard isReady, !isLocked else { return [] }
        return meaningIndex.transactions(matching: text, in: snapshot, query: query)
    }

    private var meaningIndex: MeaningSearch {
        if let foresight, foresight.revision == ledgerRevision { return foresight.search }
        return MeaningSearch(snapshot: searchableLedger, embedding: nil)
    }

    /// Hidden merchants have no searchable identity. Do not embed a shared placeholder and
    /// incorrectly associate every private transaction with the latest one's category.
    private var searchableLedger: LedgerSnapshot {
        guard !overlay.privateMerchants.isEmpty else { return snapshot }
        var ledger = snapshot
        ledger.transactions.removeAll { $0.merchant == LedgerOverlay.privateLabel || overlay.isPrivate($0) }
        return ledger
    }

    /// Embeds each merchant's name off the main thread. The index is dropped when the ledger
    /// changes or locks.
    func prepareMeaningSearch() async {
        guard isReady, !isLocked, foresight?.revision != ledgerRevision else { return }
        let revision = ledgerRevision, opened = session, ledger = searchableLedger
        guard let search = try? await Self.background({ MeaningSearch(snapshot: ledger) }),
              session == opened, ledgerRevision == revision, isReady, !isLocked else { return }
        foresight = ForesightCache(revision: revision, search: search)
    }

    // MARK: What is this charge?

    /// What Stashed can say about who a charge is from: its own tables first, then a model's
    /// saved answer for the merchant.
    func explanation(for row: LedgerTransaction) -> ChargeExplanation? {
        guard let raw = descriptor(row) else { return nil }
        let known = ChargeExplainer.knownExplanation(for: raw)
        if let known, known.kind != .unknown { return known }
        return records.explanations[MerchantName.key(raw)] ?? known
    }

    /// The engine that would name a business now, or nil when only the tables are available.
    /// Open models in the sealed helper don't do this yet, so Macs with 24 GB or more use
    /// Apple's on-device model.
    var chargeExplainer: (any ChargeExplaining)? {
        #if DEBUG
        if let testChargeExplainer { return testChargeExplainer }
        #endif
        if cloudModelsAllowed, let provider = intelligence.cloudProvider {
            switch provider {
            case .chatGPT: break // Plan consent covers only explicit Ask and Review requests.
            case .privateCloudCompute: if let engine = CloudEngines.privateCloudComputeCharges() { return engine }
            case .claude: if let engine = CloudEngines.claudeCharges(clientID: Self.claudeClientID) { return engine }
            }
        }
        if intelligence.useOnDeviceModel, SystemLanguageModel.default.isAvailable {
            return FoundationModelsChargeExplainer(model: SystemLanguageModel.default, engine: .appleOnDevice, batchSize: 10)
        }
        return nil
    }

    /// Runs the privacy gate over the charges neither the tables nor an earlier answer explain.
    func prepareExplanations(for rows: [LedgerTransaction]) -> PendingCloudRequest? {
        guard isReady, !isLocked, let engine = chargeExplainer else { return nil }
        let candidates: [PrivacyGate.Candidate] = rows.compactMap { row in
            guard let raw = descriptor(row) else { return nil }
            let key = MerchantName.key(raw)
            guard records.explanations[key] == nil, !records.unexplained.contains(key) else { return nil }
            return PrivacyGate.Candidate(merchant: raw, amount: row.amount)
        }
        let prepared = ChargeExplainer.prepare(candidates, neverSend: Set(intelligence.neverSend.keys),
                                               destination: engine.engine.isCloud ? .cloud : .mac)
        return preview(prepared, engine: engine.engine)
    }

    /// Asks the engine on this Mac straight away. A cloud engine goes through
    /// `sendExplanations(_:)` after the person has seen the request.
    func explainCharges(_ rows: [LedgerTransaction]) async {
        guard let pending = prepareExplanations(for: rows), !pending.engine.isCloud else { return }
        await sendExplanations(pending)
    }

    /// Sends a prepared request. For a cloud engine each batch is written to the "Sent to the
    /// cloud" log first; if the log can't be saved, nothing is sent. Answers are labelled guesses.
    func sendExplanations(_ pending: PendingCloudRequest, keepingOnMac excluded: Set<String> = []) async {
        guard isReady, !isLocked, suggesting == nil, let engine = chargeExplainer, engine.engine == pending.engine,
              overlay.privateMerchants.isDisjoint(with: pending.prepared.merchantKeys.values) else { return }
        if !excluded.isEmpty {
            updateIntelligence { settings in
                for item in pending.prepared.request.items where excluded.contains(item.key) {
                    if let key = pending.prepared.merchantKeys[item.key] { settings.neverSend[key] = item.merchant }
                }
            }
        }
        let prepared = pending.prepared.excluding(excluded)
        guard !prepared.request.items.isEmpty else { return }
        let opened = session
        suggesting = (engine.engine, prepared.request.items.count)
        defer { if session == opened { suggesting = nil } }
        do {
            let answers = try await ChargeExplainer.run(prepared, with: engine) { [weak self] batch in
                guard let self else { throw CancellationError() }
                try await MainActor.run {
                    guard self.session == opened, self.isReady, !self.isLocked,
                          self.overlay.privateMerchants.isDisjoint(with: prepared.merchantKeys.values) else { throw CancellationError() }
                    if engine.engine.isCloud {
                        try self.recordCloud(CloudLog.Entry(sentAt: .now, engine: engine.engine, request: batch), session: opened)
                    }
                }
            }
            // The ledger locked or changed workspace while the model worked: drop the answers.
            guard session == opened, isReady, !isLocked,
                  overlay.privateMerchants.isDisjoint(with: prepared.merchantKeys.values) else { return }
            updateRecords { records in
                records.explanations.merge(answers) { _, new in new }
                records.unexplained.formUnion(Set(prepared.merchantKeys.values).subtracting(answers.keys))
            }
            notice = answers.isEmpty ? "\(engine.engine.name) couldn’t name these charges." :
                "\(engine.engine.name) named \(Self.count(answers.count, "charge")). Each is a guess."
        } catch is CancellationError {
        } catch {
            guard session == opened else { return }
            errorMessage = "Charge explanations are unavailable right now. " + error.localizedDescription
        }
    }

    // MARK: Receipts

    /// Reads a receipt image on this Mac and finds the charges it could belong to, best first.
    func readReceipt(_ image: Data) async throws -> (receipt: Receipt, matches: [ReceiptMatch]) {
        guard isReady, !isLocked else { throw AppIssue.workspaceUnavailable }
        let opened = session
        var receipt = try await ReceiptReader.read(image: image)
        guard session == opened, isReady, !isLocked else { throw CancellationError() }
        let matches = ReceiptMatcher.matches(for: receipt, in: snapshot, asOf: throughToday)
        if let name = receipt.merchant, overlay.privateMerchants.contains(MerchantName.key(name)) {
            receipt.merchant = nil
            receipt.items = nil
        }
        return (receipt, matches)
    }

    /// Keeps what was read from a receipt with a transaction. The image isn't kept.
    @discardableResult
    func attach(_ receipt: Receipt, to row: LedgerTransaction) -> Bool {
        updateRecords { $0.receipts[row.ledgerKey.rowKey] = receipt }
    }

    func receipt(for row: LedgerTransaction) -> Receipt? {
        guard !isPrivateMerchant(row), row.merchant != LedgerOverlay.privateLabel,
              let receipt = records.receipts[row.ledgerKey.rowKey] else { return nil }
        if let merchant = receipt.merchant, overlay.privateMerchants.contains(MerchantName.key(merchant)) { return nil }
        return receipt
    }

    func removeReceipt(from row: LedgerTransaction) { updateRecords { $0.receipts[row.ledgerKey.rowKey] = nil } }
}
