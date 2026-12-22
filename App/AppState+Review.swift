import Foundation
import FinanceCore
import FinanceIntelligence
import FinanceStorage

/// Review decisions the overlay doesn't already record. Saved inside the encrypted ledger.
struct ReviewDecisions: Codable, Equatable, Sendable {
    /// Merchant groups the person chose to leave uncategorized, by `ReviewGroup.id`.
    var dismissed: Set<String> = []
    /// Possible problems the person said aren't, by `PossibleProblem.id`.
    var notProblems: Set<String> = []
    /// Recurring charges the person confirmed, and ones they said aren't recurring, by `RecurringPayment.id`.
    /// Set-aside charges leave Recurring, reminders and the payday forecast.
    var bills: Set<String> = []
    var notBills: Set<String> = []
    /// Alerts put off, by `PossibleProblem.id`, and the day each comes back.
    var snoozed: [String: Date] = [:]
    /// Kinds of alert turned off, by `PossibleProblem.mute` key, with the name to show for each.
    var muted: [String: String] = [:]

    static let setting = "review.decisions.v1"

    init() {}

    // Decisions saved before a field existed still load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dismissed = try container.decodeIfPresent(Set<String>.self, forKey: .dismissed) ?? []
        notProblems = try container.decodeIfPresent(Set<String>.self, forKey: .notProblems) ?? []
        bills = try container.decodeIfPresent(Set<String>.self, forKey: .bills) ?? []
        notBills = try container.decodeIfPresent(Set<String>.self, forKey: .notBills) ?? []
        snoozed = try container.decodeIfPresent([String: Date].self, forKey: .snoozed) ?? [:]
        muted = try container.decodeIfPresent([String: String].self, forKey: .muted) ?? [:]
    }

    static func load(from store: LedgerStore) throws -> ReviewDecisions {
        guard let data = try store.setting(setting) else { return ReviewDecisions() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? ReviewDecisions()
    }
}

/// Stable across navigation, but never across a lock, a change to the ledger or a new day.
struct ReviewPreparation: Equatable, Sendable {
    let session: UInt64
    let revision: UInt64
    let through: Date
}

/// What Stashed learned from one revision of the ledger, and the review it produced.
struct LearnedCategorizer: Sendable {
    let revision: UInt64
    let model: PersonalCategorizer
    let groups: [ReviewGroup]
    /// Presented rows, indexed only for the transfers awaiting a decision.
    let transferRows: [TransactionKey: LedgerTransaction]
    /// The middle size of a purchase or deposit in each currency.
    let typical: [String: Decimal]
    /// The categories used most for money out and money in, most used first.
    let common: (out: [String], in: [String])
}

/// Uncategorized transactions from one merchant, in one direction and currency.
struct ReviewGroup: Identifiable, Equatable, Sendable {
    /// The cleaned merchant key, the direction and the currency. Stable across imports.
    let id: String
    let merchant: String
    let currency: String
    /// Newest first.
    let rows: [LedgerTransaction]
    /// Original descriptors used by the privacy gate to recognize sensitive transactions.
    let descriptors: [String: String]
    /// `MerchantName.key`, which the model cache and the Never send list use.
    let merchantKey: String
    /// Guesses from the person's own ledger.
    let history: [PersonalCategorizer.Guess]
    /// A model's answer for this merchant, if one was asked.
    var model: ModelSuggestion?

    var total: Decimal { rows.reduce(0) { $0 + $1.amount } }
    var suggestion: PersonalCategorizer.Guess? { guesses.first }
    /// True when only a model could help: the person's history has no confident guess.
    var needsModel: Bool { history.first?.isConfident != true }

    /// At most two guesses, in order of precedence: the person's history of this merchant,
    /// then a model's suggestion, then merchants with similar names.
    var guesses: [PersonalCategorizer.Guess] {
        guard let model else { return history }
        let suggestion = PersonalCategorizer.Guess(model)
        let ordered = history.first?.basis == .sameMerchant ? history + [suggestion] : [suggestion] + history
        var seen = Set<String>()
        return Array(ordered.filter { seen.insert(SpendingCategory.key($0.category)).inserted }.prefix(2))
    }
}

/// A rule Stashed offers after the person recategorizes one transaction by hand.
struct RuleOffer: Equatable {
    let rule: CategoryRule
    let merchant: String
    /// Other visible transactions the rule would move to its category.
    let changes: Int
    let anchor: TransactionKey
}

/// What undoes one Review action, and the sentence that says what it did.
struct ReviewUndo: Identifiable, Sendable {
    enum Step: Sendable {
        case rules([CategoryRule])
        case edits([TransactionKey: TransactionEdit])
        /// Edits and whole splits put back in one write. An empty split makes its transaction whole.
        case entries([TransactionKey: TransactionEdit], splits: [TransactionKey: [SplitLine]])
        case tags([String: Set<String>])
        case tagRemoved(TagBook.Removed)
        case viewRemoved(SavedView, at: Int)
        case transfer(TransferPair)
        case dismissed(String)
        case notProblem(String)
        case snoozed(String, until: Date?)
        case muted(String)
        case confirmedRecurring(Set<String>)
        case notRecurring(String)
        case cancelled(String)
    }

    let id = UUID()
    let summary: String
    let steps: [Step]
}

extension AppState {
    // MARK: Learning

    var reviewPreparation: ReviewPreparation? {
        guard isReady, !isLocked else { return nil }
        return ReviewPreparation(session: session, revision: ledgerRevision, through: throughToday)
    }

    var reviewIsPrepared: Bool {
        guard let request = reviewPreparation else { return false }
        return preparedReview == request
    }

    /// Navigation must not build the personal model or scan for recurring charges in the
    /// sidebar's body. Both computations use the same immutable snapshot, off the main actor.
    func prepareReview() async {
        guard let request = reviewPreparation, request != preparedReview else { return }
        let ledger = snapshot, source = rawSnapshot, labels = overlay, unit = currency
        let refunds = records.refunds, transfers = suggestedTransfers
        let previous = learned?.revision == request.revision ? learned : nil
        let priorWatch = watched?.revision == request.revision && watched?.through == request.through ? watched : nil
        guard let (model, watch) = try? await Self.background({
            let model = previous ?? Self.makeLearnedState(revision: request.revision, snapshot: ledger, rawSnapshot: source,
                                                          overlay: labels, currency: unit, transfers: transfers)
            try Task.checkCancellation()
            var watch = priorWatch ?? WatchedLedger.make(snapshot: ledger, revision: request.revision, through: request.through)
            try Task.checkCancellation()
            watch.updateRefunds(refunds, in: ledger)
            return (model, watch)
        }), !Task.isCancelled, reviewPreparation == request else { return }
        learned = model
        watched = watch
        preparedReview = request
    }

    /// The categorizer learned from the ledger as it is now. Built on first use after each change.
    var categorizer: PersonalCategorizer { learnedState.model }

    /// Merchant groups still waiting for a category, most transactions first.
    var reviewGroups: [ReviewGroup] {
        let day = Calendar.current.startOfDay(for: throughToday)
        return learnedState.groups.compactMap { group in
            guard isWaiting(group, on: day) else { return nil }
            var group = group
            if let answer = modelSuggestions.answers[group.merchantKey], !LocalSpendingCategory.needsDetail(answer.category) {
                group.model = answer
            }
            return group
        }
    }

    /// Counting groups needs neither the model's answers nor a copy of each group.
    var reviewGroupCount: Int {
        if reviewDecisions.dismissed.isEmpty, reviewDecisions.snoozed.isEmpty { return learnedState.groups.count }
        let day = Calendar.current.startOfDay(for: throughToday)
        return learnedState.groups.count { isWaiting($0, on: day) }
    }

    private func isWaiting(_ group: ReviewGroup, on day: Date) -> Bool {
        !reviewDecisions.dismissed.contains(group.id) && !reviewDecisions.isPutOff(ReviewItem.id(of: group), on: day)
    }

    var typicalAmounts: [String: Decimal] { learnedState.typical }

    /// The categories this person uses most in one direction, once Review is prepared.
    func commonCategories(moneyIn: Bool) -> [String] {
        guard let learned else { return [] }
        return moneyIn ? learned.common.in : learned.common.out
    }

    /// Every category that says what a purchase or deposit was.
    var assignableCategories: [String] {
        visibleCategoryNames.filter { !SpendingCategory.isTransfer($0) && !LocalSpendingCategory.needsDetail($0) }
    }

    /// What the Review screen holds: merchant groups, suggested transfers, possible problems and
    /// recurring charges waiting for a decision.
    var reviewCount: Int {
        guard isReady, !isLocked else { return 0 }
        return reviewGroupCount + transfersToReview.count + watchedLedger.reviewCount(decisions: settledDecisions)
    }

    private var learnedState: LearnedCategorizer {
        if let learned, learned.revision == ledgerRevision { return learned }
        let state = Self.makeLearnedState(revision: ledgerRevision, snapshot: snapshot, rawSnapshot: rawSnapshot,
                                          overlay: overlay, currency: currency, transfers: suggestedTransfers)
        learned = state
        return state
    }

    nonisolated private static func makeLearnedState(revision: UInt64, snapshot: LedgerSnapshot, rawSnapshot: LedgerSnapshot,
                                                     overlay: LedgerOverlay, currency: String, transfers: [TransferPair]) -> LearnedCategorizer {
        let raw = Dictionary(rawSnapshot.transactions.map { (TransactionKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let model = PersonalCategorizer(snapshot.transactions.compactMap { row in
            guard row.transferPeer == nil, let original = raw[row.ledgerKey], overlay.localCategory(for: original) == nil,
                  !overlay.isPrivate(original), !overlay.isPrivate(row), row.merchant != LedgerOverlay.privateLabel,
                  !LocalSpendingCategory.isFallback(row.category) else { return nil }
            // The person chose this category if they edited or split the row, or a rule of theirs changed it.
            let personal = row.splitParentID != nil || overlay.edits[row.ledgerKey]?.category != nil ||
                SpendingCategory.key(overlay.category(original.category)) != SpendingCategory.key(row.category)
            return .init(merchant: row.merchant, amount: row.amount, category: row.category, isPersonal: personal)
        })
        var transferRows: [TransactionKey: LedgerTransaction] = [:]
        if !transfers.isEmpty {
            let keys = Set(transfers.flatMap { [$0.outflow, $0.inflow] })
            for row in snapshot.transactions where keys.contains(row.ledgerKey) { transferRows[row.ledgerKey] = row }
        }
        let groups = Self.groups(snapshot: snapshot, raw: raw, overlay: overlay, currency: currency, model: model)
        return LearnedCategorizer(revision: revision, model: model, groups: groups, transferRows: transferRows,
                                  typical: ReviewOrder.typical(in: snapshot),
                                  common: (commonCategories(snapshot, overlay) { $0.amount < 0 }, commonCategories(snapshot, overlay) { $0.amount > 0 }))
    }

    nonisolated private static func commonCategories(_ snapshot: LedgerSnapshot, _ overlay: LedgerOverlay,
                                                     _ included: (LedgerTransaction) -> Bool) -> [String] {
        var counts: [String: Int] = [:]
        for row in snapshot.transactions where !row.isMovement && row.contributesToEarningsOrSpending && included(row) { counts[row.category, default: 0] += 1 }
        return counts.filter { name, _ in
            !SpendingCategory.isTransfer(name) && !LocalSpendingCategory.needsDetail(name) && !LocalSpendingCategory.isFallback(name) &&
                overlay.hiddenCategories[SpendingCategory.key(name)] == nil
        }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(8).map(\.key)
    }

    nonisolated private static func groups(snapshot: LedgerSnapshot, raw: [TransactionKey: LedgerTransaction],
                                           overlay: LedgerOverlay, currency: String, model: PersonalCategorizer) -> [ReviewGroup] {
        let currencies = Dictionary(snapshot.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        var buckets: [String: (merchant: String, key: String, currency: String, rows: [LedgerTransaction])] = [:]
        var keys: [String: String] = [:]
        for row in snapshot.transactions where Self.needsCategory(row) {
            guard let original = raw[row.ledgerKey], canReview(original, overlay: overlay), !overlay.isPrivate(row) else { continue }
            let merchant = original.merchant
            let key = keys[merchant] ?? MerchantName.key(merchant)
            keys[merchant] = key
            let currency = currencies[row.accountID] ?? currency
            let id = [key, row.amount < 0 ? "out" : "in", currency].joined(separator: "|")
            buckets[id, default: (row.merchant, key, currency, [])].rows.append(row)
        }
        return buckets.map { id, bucket in
            let rows = bucket.rows.sorted { $0.date > $1.date }
            let descriptors = Dictionary(rows.map { (Self.rowKey($0), raw[$0.ledgerKey]?.merchant ?? $0.merchant) }, uniquingKeysWith: { first, _ in first })
            return ReviewGroup(id: id, merchant: MerchantName.display(bucket.merchant), currency: bucket.currency, rows: rows,
                               descriptors: descriptors, merchantKey: bucket.key,
                               history: model.guesses(merchant: bucket.merchant, amount: rows[0].amount))
        }.sorted { ($0.rows.count, $0.rows[0].date, $1.id) > ($1.rows.count, $1.rows[0].date, $0.id) }
    }

    /// Keep unresolved rows available for manual review. Imported catch-alls
    /// count only when the ledger has established an actual purchase.
    nonisolated static func needsCategory(_ row: LedgerTransaction) -> Bool {
        guard !row.isPending, row.splitParentID == nil, row.transferPeer == nil,
              row.merchant != LedgerOverlay.privateLabel, !row.isMovement else { return false }
        if LocalSpendingCategory.needsDetail(row.category) { return true }
        return row.amount < 0 && row.economicKind == .expense && !row.id.hasPrefix("manual-") &&
            LocalSpendingCategory.isFallback(row.category)
    }

    nonisolated private static func canReview(_ original: LedgerTransaction, overlay: LedgerOverlay) -> Bool {
        !overlay.isPrivate(original) && overlay.edits[original.ledgerKey]?.category == nil &&
            overlay.splits[original.ledgerKey] == nil && overlay.evidence.overrides[original.ledgerKey] == nil &&
            overlay.category(original.category) == original.category &&
            !overlay.rules.contains(where: { $0.matches(original) })
    }

    // MARK: Rules learned from one correction

    /// After the person moves a row to a category by hand, the rule that would do the same for
    /// every transaction from that merchant, if one can be written that catches no other merchant.
    func ruleOffer(for row: LedgerTransaction, category: String) -> RuleOffer? {
        let key = SpendingCategory.key(category)
        guard row.splitParentID == nil, !SpendingCategory.isTransfer(category),
              !LocalSpendingCategory.needsDetail(category),
              let raw = rawSnapshot.transactions.first(where: { TransactionKey($0) == row.ledgerKey }),
              raw.merchant == row.merchant, !overlay.isPrivate(raw) else { return nil }
        // A rule already does this.
        if let first = overlay.rules.first(where: { $0.matches(raw) }), SpendingCategory.key(first.category) == key { return nil }
        guard let rule = proposedRule(for: raw, category: category) else { return nil }
        let changes = changedRows(rules: rules(inserting: rule, before: raw)).count
        return RuleOffer(rule: rule, merchant: MerchantName.display(raw.merchant), changes: changes, anchor: row.ledgerKey)
    }

    @discardableResult
    func acceptRuleOffer(_ offer: RuleOffer) -> Bool {
        guard let raw = rawSnapshot.transactions.first(where: { TransactionKey($0) == offer.anchor }),
              !overlay.isPrivate(raw), visiblePattern(for: offer.rule) == offer.rule.pattern else { return false }
        let moved = changedRows(rules: rules(inserting: offer.rule, before: raw)).count
        guard saveRules(rules(inserting: offer.rule, before: raw)) else { return false }
        notice = moved == 0 ? "Rule saved. Future \(offer.merchant) transactions go to \(offer.rule.category)." :
            "Rule saved. \(Self.count(moved, "more transaction")) moved to \(offer.rule.category)."
        return true
    }

    /// A rule for one merchant's transactions in one direction, matched on the cleaned name.
    /// Nil when that name would also catch another merchant, which is a decision for the rule editor.
    private func proposedRule(for raw: LedgerTransaction, category: String) -> CategoryRule? {
        let name = MerchantName.display(raw.merchant)
        let rule = CategoryRule(pattern: name, match: .contains, direction: raw.amount < 0 ? .outflow : .inflow, category: category)
        guard !overlay.isPrivate(raw), rule.matches(raw), visiblePattern(for: rule) == rule.pattern else { return nil }
        let key = MerchantName.key(raw.merchant)
        var checked: [String: Bool] = [:]
        for row in rawSnapshot.transactions where rule.matches(row) {
            let same = checked[row.merchant] ?? (MerchantName.key(row.merchant) == key)
            checked[row.merchant] = same
            if !same { return nil }
        }
        return rule
    }

    struct RuleSummary: Identifiable, Sendable {
        let rule: CategoryRule
        let pattern: String
        let matches: Int
        var id: UUID { rule.id }
    }

    /// Only the Rules section needs these counts. Do not hold up the sidebar
    /// or Today's forecast by matching all the rules there.
    nonisolated static func ruleSummaries(overlay: LedgerOverlay, source: LedgerSnapshot) throws -> [RuleSummary] {
        guard !overlay.rules.isEmpty else { return [] }
        let hidden = overlay.privateMerchants
        let masked = hidden.isEmpty ? [] : source.transactions.filter(overlay.isPrivate)
        let counts = try overlay.ruleMatchCounts(in: source)
        return try zip(overlay.rules, counts).map { rule, count in
            try Task.checkCancellation()
            return RuleSummary(rule: rule, pattern: visiblePattern(for: rule, hidden: hidden, masked: masked),
                               matches: count)
        }
    }

    /// A saved pattern can name a merchant hidden after this rule was created.
    func visiblePattern(for rule: CategoryRule) -> String {
        guard !overlay.privateMerchantIDs.isEmpty else { return rule.pattern }
        return Self.visiblePattern(for: rule, hidden: overlay.privateMerchants,
                                   masked: rawSnapshot.transactions.lazy.filter(overlay.isPrivate))
    }

    private nonisolated static func visiblePattern(for rule: CategoryRule, hidden: Set<String>,
                                                   masked: some Sequence<LedgerTransaction>) -> String {
        guard !hidden.isEmpty else { return rule.pattern }
        let name = CategoryRule(pattern: rule.pattern, match: rule.match, category: rule.category)
        if hidden.contains(MerchantName.key(rule.pattern)) || masked.contains(where: name.matches) {
            return LedgerOverlay.privateLabel
        }
        return rule.pattern
    }

    /// The rule list with a new rule placed ahead of any rule that now decides the anchor row.
    private func rules(inserting rule: CategoryRule, before raw: LedgerTransaction) -> [CategoryRule] {
        var rules = overlay.rules
        rules.insert(rule, at: rules.firstIndex { $0.matches(raw) } ?? rules.endIndex)
        return rules
    }

    /// Row keys of visible rows whose category would differ under these rules.
    private func changedRows(rules: [CategoryRule]) -> Set<String> {
        var next = overlay
        next.rules = rules
        let now = Dictionary(snapshot.transactions.map { (Self.rowKey($0), SpendingCategory.key($0.category)) }, uniquingKeysWith: { first, _ in first })
        return Set(rawSnapshot.presented(with: next).snapshot.transactions.compactMap { row in
            let key = Self.rowKey(row)
            guard let before = now[key], before != SpendingCategory.key(row.category) else { return nil }
            return key
        })
    }

    // MARK: Review actions

    /// Puts every transaction in a group in a category. When a rule for the merchant would change
    /// nothing outside the group, Stashed saves the rule, so later imports follow it; otherwise,
    /// and for any row the rule doesn't reach, it edits the rows themselves.
    func categorize(_ group: ReviewGroup, as category: String) -> ReviewUndo? {
        let category = category.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !LocalSpendingCategory.needsDetail(category),
              !overlay.privateMerchants.contains(group.merchantKey) else { return nil }
        let keys = Set(group.rows.map(\.ledgerKey))
        let originals = rawSnapshot.transactions.filter { keys.contains(TransactionKey($0)) }
        guard originals.count == keys.count, originals.allSatisfy({ Self.canReview($0, overlay: overlay) }),
              snapshot.transactions.filter({ keys.contains($0.ledgerKey) && Self.needsCategory($0) && !overlay.isPrivate($0) }).count == keys.count else { return nil }
        var steps: [ReviewUndo.Step] = []
        var learnedRule = false
        if let raw = originals.first,
           let rule = proposedRule(for: raw, category: category) {
            let next = rules(inserting: rule, before: raw)
            let previous = overlay.rules
            if changedRows(rules: next).isSubset(of: Set(group.rows.map(Self.rowKey))), saveRules(next) {
                steps.append(.rules(previous))
                learnedRule = true
            }
        }
        let remainingKeys = Set(originals.filter { Self.canReview($0, overlay: overlay) }.map(\.ledgerKey))
        let remaining = snapshot.transactions.filter { remainingKeys.contains($0.ledgerKey) && Self.needsCategory($0) }
        if !remaining.isEmpty {
            var previous: [TransactionKey: TransactionEdit] = [:]
            var next: [TransactionKey: TransactionEdit] = [:]
            for row in remaining {
                var edit = edit(for: row)
                previous[row.ledgerKey] = edit
                edit.category = category
                next[row.ledgerKey] = edit
            }
            if setEdits(next) { steps.append(.edits(previous)) }
        }
        guard !steps.isEmpty else { return nil }
        let rows = Self.count(group.rows.count, "\(group.merchant) transaction")
        return ReviewUndo(summary: "Put \(rows) in \(category)." + (learnedRule ? " Later imports will follow." : ""), steps: steps)
    }

    /// Accepts the confident suggestion of every group that has one.
    func acceptConfident(_ groups: [ReviewGroup]) -> ReviewUndo? {
        var steps: [ReviewUndo.Step] = []
        var moved = 0
        for group in groups {
            guard let guess = group.suggestion, guess.isConfident, let done = categorize(group, as: guess.category) else { continue }
            steps += done.steps
            moved += group.rows.count
        }
        guard !steps.isEmpty else { return nil }
        return ReviewUndo(summary: "Categorized \(Self.count(moved, "transaction")) from suggestions.", steps: steps)
    }

    func dismiss(_ group: ReviewGroup) -> ReviewUndo? {
        guard !overlay.privateMerchants.contains(group.merchantKey),
              updateDecisions({ $0.dismissed.insert(group.id) }) else { return nil }
        return ReviewUndo(summary: "Left \(group.merchant) uncategorized.", steps: [.dismissed(group.id)])
    }

    func link(_ pair: TransferPair) -> ReviewUndo? {
        confirmTransfer(pair) ? ReviewUndo(summary: "Linked as a transfer.", steps: [.transfer(pair)]) : nil
    }

    func separate(_ pair: TransferPair) -> ReviewUndo? {
        rejectTransfer(pair) ? ReviewUndo(summary: "Marked as not a transfer.", steps: [.transfer(pair)]) : nil
    }

    func removeRule(_ rule: CategoryRule) -> ReviewUndo? {
        let previous = overlay.rules
        guard saveRules(previous.filter { $0.id != rule.id }) else { return nil }
        return ReviewUndo(summary: "Removed the rule for “\(visiblePattern(for: rule))”.", steps: [.rules(previous)])
    }

    func undo(_ action: ReviewUndo) {
        if lastDecision?.id == action.id { lastDecision = nil }
        if recentDecision?.id == action.id { recentDecision = nil }
        for step in action.steps.reversed() {
            switch step {
            case .rules(let rules): saveRules(rules)
            case .edits(let edits): setEdits(edits)
            case .entries(let edits, let splits): setEdits(edits, splits: splits)
            case .tags(let before): updateTags { $0.restore(before) }
            case .tagRemoved(let removed): updateTags { $0.restore(removed) }
            case .viewRemoved(let view, let position): updateFeature(SavedViews.self) { $0.restore(view, at: position) }
            case .transfer(let pair): forgetTransfer(pair)
            case .dismissed(let id): updateDecisions { $0.dismissed.remove(id) }
            case .notProblem(let id): updateDecisions { $0.notProblems.remove(id) }
            case .snoozed(let id, let until): updateDecisions { $0.snoozed[id] = until }
            case .muted(let key): updateDecisions { $0.muted[key] = nil }
            case .confirmedRecurring(let ids): updateDecisions { $0.bills.subtract(ids) }
            case .notRecurring(let id):
                updateDecisions { $0.notBills.remove(id) }
                Task { await refreshReminders() }
            case .cancelled(let id): restoreSubscription(id)
            }
        }
    }

    /// The two sides of a suggested transfer, as the ledger shows them.
    func rows(of pair: TransferPair) -> (outflow: LedgerTransaction, inflow: LedgerTransaction)? {
        let rows = learnedState.transferRows
        guard let outflow = rows[pair.outflow], let inflow = rows[pair.inflow] else { return nil }
        return (outflow, inflow)
    }

    @discardableResult
    func updateDecisions(_ change: (inout ReviewDecisions) -> Void) -> Bool {
        guard isReady, !isLocked, !isBusy else { return false }
        var next = reviewDecisions
        change(&next)
        if isSample {
            sampleReviewDecisions = next
            reviewDecisions = next
            return true
        }
        guard let store else { errorMessage = AppIssue.workspaceUnavailable.localizedDescription; return false }
        do {
            try store.setSetting(JSONEncoder().encode(next), for: ReviewDecisions.setting)
            reviewDecisions = next
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    static func count(_ value: Int, _ noun: String) -> String {
        value == 1 ? "1 " + noun : "\(value.formatted()) \(noun)s"
    }
}
