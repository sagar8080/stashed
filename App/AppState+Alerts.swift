import Foundation
import FinanceCore
import FinanceIntelligence
import FinanceServices

/// Which alerts leave the app, and what they have already covered. Saved inside the encrypted ledger.
struct AlertSettings: WorkspaceFeature {
    /// What a sent notification was about, so opening it goes to the right place. The notification itself
    /// holds only this record's ID.
    struct Sent: Codable, Equatable, Sendable {
        var id: UUID
        /// Nil when one notification covers different kinds.
        var kind: String?
        var currency: String
        var charge: TransactionKey?
        var category: String?
    }

    static let key = "alerts.v1"
    /// By currency, then by `LedgerAlertKind`, so a limit never applies to another currency's amounts.
    var rules: [String: [String: AlertRule]] = [:]
    var memory: [String: AlertMemory] = [:]
    /// Names and amounts in the notification. Off until the person chooses it.
    var showsDetails = false
    /// The latest, newest first.
    var sent: [Sent] = []

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rules = try values.decodeIfPresent([String: [String: AlertRule]].self, forKey: .rules) ?? [:]
        memory = try values.decodeIfPresent([String: AlertMemory].self, forKey: .memory) ?? [:]
        showsDetails = try values.decodeIfPresent(Bool.self, forKey: .showsDetails) ?? false
        sent = try values.decodeIfPresent([Sent].self, forKey: .sent) ?? []
    }

    func rules(in currency: String) -> [LedgerAlertKind: AlertRule] {
        Dictionary(uniqueKeysWithValues: (rules[currency] ?? [:]).compactMap { key, rule in LedgerAlertKind(rawValue: key).map { ($0, rule) } })
    }

    var activeCurrencies: [String] { rules.filter { $0.value.values.contains(where: \.isOn) }.keys.sorted() }
}

/// Everything one look needs, copied out of the workspace so it can run on a worker.
struct AlertContext: Sendable {
    let snapshot: LedgerSnapshot
    let placements: [String: String]
    let recurring: [RecurringPayment]
    let budgets: [BudgetLimit]
    let rollovers: [UUID: BudgetRollover]
    let through: Date
    let quietCharges: Set<TransactionKey>
    let quietCategories: Set<String>

    /// - Parameter carrying: off when trying a limit against past months, each of which is judged by the budget alone.
    func engine(in currency: String, carrying: Bool = true) -> LedgerAlerts {
        var analytics = LedgerAnalytics(snapshot: snapshot, currency: currency)
        analytics.placements = placements
        let outer = analytics.outerBudgets(budgets)
        let standings = carrying ? try? analytics.standings(of: outer, rollovers: rollovers, month: through, through: through, today: through) : nil
        return LedgerAlerts(analytics: analytics, recurring: recurring,
                            budgets: standings?.map { BudgetPlan(category: $0.budget.category, limit: $0.room) }
                                ?? outer.map { BudgetPlan(category: $0.category, limit: $0.limit) },
                            through: through, quietCharges: quietCharges, quietCategories: quietCategories)
    }

    /// The last 90 days of the currency's own figures, for trying a limit.
    func history(in currency: String) -> AlertHistory {
        let analytics = LedgerAnalytics(snapshot: snapshot, currency: currency)
        let balances = analytics.reportedAccounts(asOf: through).filter { $0.kind == .checking || $0.kind == .savings }.map {
            ForecastContext.pastBalances(of: $0, days: LedgerAlerts.historyDays, calendar: analytics.calendar, snapshot: snapshot)
        }
        return engine(in: currency, carrying: false).history(balances: balances)
    }
}

extension AppState {
    var alertRules: [LedgerAlertKind: AlertRule] { feature(AlertSettings.self).rules(in: currency) }

    var alertContext: AlertContext {
        let watched = watchedLedger, decisions = reviewDecisions
        let open = Set(watched.possibleProblems(decisions: decisions).map(\.id))
        let unusual = "unusualCharge|"
        return AlertContext(
            snapshot: snapshot, placements: overlay.categoryGroups, recurring: activeBills, budgets: preferences.budgets, rollovers: budgetBook.byBudget, through: throughToday,
            quietCharges: Set(watched.problems.filter { !open.contains($0.id) }.flatMap(\.evidence).map {
                TransactionKey(accountID: $0.accountID, transactionID: $0.splitParentID ?? $0.id)
            }),
            quietCategories: Set(decisions.muted.keys.filter { $0.hasPrefix(unusual) }.map { String($0.dropFirst(unusual.count)) }))
    }

    /// Switches an alert or moves its limit. Whatever is already past the new limit counts as seen, so nothing
    /// fires for the past.
    @discardableResult
    func setAlert(_ kind: LedgerAlertKind, to rule: AlertRule) -> Bool {
        let code = currency, context = alertContext
        let saved = updateFeature(AlertSettings.self) { settings in
            settings.rules[code, default: [:]][kind.rawValue] = rule
            if settings.activeCurrencies.contains(code) {
                settings.memory[code] = context.engine(in: code).settled(rules: settings.rules(in: code), memory: settings.memory[code] ?? AlertMemory())
            } else {
                settings.memory[code] = nil
            }
            if settings.activeCurrencies.isEmpty { settings.sent = [] }
        }
        if saved, feature(AlertSettings.self).activeCurrencies.isEmpty { withdrawAlerts() }
        return saved
    }

    /// Turning details off also takes back the ones already on screen.
    func setAlertDetails(_ shown: Bool) {
        guard updateFeature(AlertSettings.self, { $0.showsDetails = shown }), !shown else { return }
        withdrawAlerts()
    }

    private func withdrawAlerts() {
        guard bankAccess != nil else { return }
        Task { await AlertNotifications.clear() }
    }

    /// Looks shortly after the ledger settles: an unlock, a sync, an import or an edit each publish it, some several times.
    func scheduleAlerts() {
        alertTask?.cancel()
        alertTask = nil
        guard personalReady, !feature(AlertSettings.self).activeCurrencies.isEmpty else { return }
        alertTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.lookForAlerts()
        }
    }

    /// Saves what was seen before sending anything, so an interruption loses an alert rather than repeating it.
    func lookForAlerts() async {
        let settings = feature(AlertSettings.self), currencies = settings.activeCurrencies
        guard personalReady, !currencies.isEmpty else { return }
        let generation = session, revision = ledgerRevision, context = alertContext
        let results = try? await Self.background {
            currencies.map { ($0, context.engine(in: $0).look(rules: settings.rules(in: $0), memory: settings.memory[$0] ?? AlertMemory())) }
        }
        guard let results, !Task.isCancelled, generation == session, revision == ledgerRevision, personalReady,
              feature(AlertSettings.self) == settings else { return }
        let found = results.flatMap(\.1.alerts)
        var sent: [AlertSettings.Sent] = []
        let notices = AlertWording.lines(for: found, details: settings.showsDetails).map { line in
            let kinds = Set(found.map(\.kind)), alert = line.alert
            let record = AlertSettings.Sent(id: UUID(), kind: (alert?.kind ?? (kinds.count == 1 ? kinds.first : nil))?.rawValue,
                                            currency: alert?.currency ?? found[0].currency, charge: alert?.kind == .largeCharge ? alert?.charge : nil,
                                            category: alert?.kind == .budget ? alert?.subject : nil)
            sent.append(record)
            return AlertNotifications.Notice(id: record.id, title: line.title, body: line.body)
        }
        let saved = updateFeature(AlertSettings.self) { settings in
            for (currency, result) in results { settings.memory[currency] = result.memory }
            settings.sent = Array((sent + settings.sent).prefix(20))
        }
        guard saved, !notices.isEmpty else { return }
        await deliverAlerts(notices)
    }

    /// Goes to what a notification was about. One this workspace doesn't know opens Home.
    func openAlert(_ id: UUID) {
        guard isReady, !isLocked, !workspaceHidden else { return }
        guard let sent = feature(AlertSettings.self).sent.first(where: { $0.id == id }) else { destination = .today; return }
        currency = sent.currency
        switch sent.kind.flatMap(LedgerAlertKind.init(rawValue:)) {
        case .largeCharge:
            if let charge = sent.charge, let row = snapshot.transactions.first(where: {
                $0.accountID == charge.accountID && ($0.splitParentID ?? $0.id) == charge.transactionID
            }) { openLedger(transaction: row) } else { destination = .transactions }
        case .lowBalance: destination = .accounts
        case .budget:
            budgetRequest = sent.category.flatMap { category in
                preferences.budgets.first { $0.isInCurrency(sent.currency) && SpendingCategory.key($0.category) == SpendingCategory.key(category) }?.id
            }
            destination = .budgets
        case .newRecurring, .priceRise: destination = .recurring
        case nil: destination = .today
        }
    }
}
