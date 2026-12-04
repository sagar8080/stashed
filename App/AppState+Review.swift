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

    static let setting = "review.decisions.v1"

    init() {}

    // Decisions saved before a field existed still load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dismissed = try container.decodeIfPresent(Set<String>.self, forKey: .dismissed) ?? []
        notProblems = try container.decodeIfPresent(Set<String>.self, forKey: .notProblems) ?? []
        bills = try container.decodeIfPresent(Set<String>.self, forKey: .bills) ?? []
        notBills = try container.decodeIfPresent(Set<String>.self, forKey: .notBills) ?? []
    }

    static func load(from store: LedgerStore) throws -> ReviewDecisions {
        guard let data = try store.setting(setting) else { return ReviewDecisions() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? ReviewDecisions()
    }
}

/// What Stashed learned from one revision of the ledger, and the review it produced.
struct LearnedCategorizer {
    let revision: UInt64
    let model: PersonalCategorizer
    let groups: [ReviewGroup]
}

/// Uncategorized transactions from one merchant, in one direction and currency.
struct ReviewGroup: Identifiable, Equatable {
    /// The cleaned merchant key, the direction and the currency. Stable across imports.
    let id: String
    let merchant: String
    let currency: String
    /// Newest first.
    let rows: [LedgerTransaction]
    /// The raw bank text of each row, by row key, so the person can see why they're grouped.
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
struct ReviewUndo: Sendable {
    enum Step: Sendable {
        case rules([CategoryRule])
        case edits([TransactionKey: TransactionEdit])
        case transfer(TransferPair)
        case dismissed(String)
        case notProblem(String)
        case confirmedRecurring(Set<String>)
        case notRecurring(String)
    }

    let summary: String
    let steps: [Step]
}

extension AppState {
    // MARK: Learning

    /// The categorizer learned from the ledger as it is now. Built on first use after each change.
    var categorizer: PersonalCategorizer { learnedState.model }

    /// Merchant groups still waiting for a category, most transactions first.
    var reviewGroups: [ReviewGroup] {
        learnedState.groups.compactMap { group in
            guard !reviewDecisions.dismissed.contains(group.id) else { return nil }
            var group = group
            group.model = modelSuggestions.answers[group.merchantKey]
            return group
        }
    }

    /// What the Review screen holds: merchant groups, suggested transfers, possible problems and
    /// recurring charges waiting for a decision.
    var reviewCount: Int {
        isReady ? reviewGroups.count + suggestedTransfers.count + possibleProblems.count + recurringToReview.count : 0
    }

    private var learnedState: LearnedCategorizer {
        if let learned, learned.revision == ledgerRevision { return learned }
        let raw = Dictionary(rawSnapshot.transactions.map { (TransactionKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let model = PersonalCategorizer(snapshot.transactions.compactMap { row in
            guard row.transferPeer == nil, let original = raw[row.ledgerKey] else { return nil }
            // The person chose this category if they edited or split the row, or a rule of theirs changed it.
            let personal = row.splitParentID != nil || overlay.edits[row.ledgerKey]?.category != nil ||
                SpendingCategory.key(overlay.category(original.category)) != SpendingCategory.key(row.category)
            return .init(merchant: original.merchant, amount: row.amount, category: row.category, isPersonal: personal)
        })
        let state = LearnedCategorizer(revision: ledgerRevision, model: model, groups: groups(raw: raw, model: model))
        learned = state
        return state
    }

    private func groups(raw: [TransactionKey: LedgerTransaction], model: PersonalCategorizer) -> [ReviewGroup] {
        let currencies = Dictionary(snapshot.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        var buckets: [String: (merchant: String, key: String, currency: String, rows: [LedgerTransaction])] = [:]
        var keys: [String: String] = [:]
        for row in snapshot.transactions where Self.needsCategory(row) {
            let merchant = raw[row.ledgerKey]?.merchant ?? row.merchant
            let key = keys[merchant] ?? MerchantName.key(merchant)
            keys[merchant] = key
            let currency = currencies[row.accountID] ?? currency
            let id = [key, row.amount < 0 ? "out" : "in", currency].joined(separator: "|")
            buckets[id, default: (merchant, key, currency, [])].rows.append(row)
        }
        return buckets.map { id, bucket in
            let rows = bucket.rows.sorted { $0.date > $1.date }
            let descriptors = Dictionary(rows.map { (Self.rowKey($0), raw[$0.ledgerKey]?.merchant ?? $0.merchant) }, uniquingKeysWith: { first, _ in first })
            return ReviewGroup(id: id, merchant: MerchantName.display(bucket.merchant), currency: bucket.currency, rows: rows,
                               descriptors: descriptors, merchantKey: bucket.key,
                               history: model.guesses(merchant: bucket.merchant, amount: rows[0].amount))
        }.sorted { ($0.rows.count, $0.rows[0].date, $1.id) > ($1.rows.count, $1.rows[0].date, $0.id) }
    }

    /// A visible, whole row with no category that isn't part of a transfer.
    static func needsCategory(_ row: LedgerTransaction) -> Bool {
        row.splitParentID == nil && row.transferPeer == nil &&
            ["uncategorized", "unassigned", ""].contains(SpendingCategory.key(row.category))
    }

    // MARK: Rules learned from one correction

    /// After the person moves a row to a category by hand, the rule that would do the same for
    /// every transaction from that merchant, if one can be written that catches no other merchant.
    func ruleOffer(for row: LedgerTransaction, category: String) -> RuleOffer? {
        let key = SpendingCategory.key(category)
        guard row.splitParentID == nil, !SpendingCategory.isTransfer(category), !["uncategorized", "unassigned", ""].contains(key),
              let raw = rawSnapshot.transactions.first(where: { TransactionKey($0) == row.ledgerKey }) else { return nil }
        // A rule already does this.
        if let first = overlay.rules.first(where: { $0.matches(raw) }), SpendingCategory.key(first.category) == key { return nil }
        guard let rule = proposedRule(for: raw, category: category) else { return nil }
        let changes = changedRows(rules: rules(inserting: rule, before: raw)).count
        return RuleOffer(rule: rule, merchant: MerchantName.display(raw.merchant), changes: changes, anchor: row.ledgerKey)
    }

    @discardableResult
    func acceptRuleOffer(_ offer: RuleOffer) -> Bool {
        guard let raw = rawSnapshot.transactions.first(where: { TransactionKey($0) == offer.anchor }) else { return false }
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
        guard rule.matches(raw) else { return nil }
        let key = MerchantName.key(raw.merchant)
        var checked: [String: Bool] = [:]
        for row in rawSnapshot.transactions where rule.matches(row) {
            let same = checked[row.merchant] ?? (MerchantName.key(row.merchant) == key)
            checked[row.merchant] = same
            if !same { return nil }
        }
        return rule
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
        guard !category.isEmpty else { return nil }
        let keys = Set(group.rows.map(\.ledgerKey))
        var steps: [ReviewUndo.Step] = []
        var learnedRule = false
        if let raw = rawSnapshot.transactions.first(where: { keys.contains(TransactionKey($0)) }),
           let rule = proposedRule(for: raw, category: category) {
            let next = rules(inserting: rule, before: raw)
            let previous = overlay.rules
            if changedRows(rules: next).isSubset(of: Set(group.rows.map(Self.rowKey))), saveRules(next) {
                steps.append(.rules(previous))
                learnedRule = true
            }
        }
        let remaining = snapshot.transactions.filter { keys.contains($0.ledgerKey) && Self.needsCategory($0) }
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
        guard updateDecisions({ $0.dismissed.insert(group.id) }) else { return nil }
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
        return ReviewUndo(summary: "Removed the rule for “\(rule.pattern)”.", steps: [.rules(previous)])
    }

    func undo(_ action: ReviewUndo) {
        for step in action.steps.reversed() {
            switch step {
            case .rules(let rules): saveRules(rules)
            case .edits(let edits): setEdits(edits)
            case .transfer(let pair): forgetTransfer(pair)
            case .dismissed(let id): updateDecisions { $0.dismissed.remove(id) }
            case .notProblem(let id): updateDecisions { $0.notProblems.remove(id) }
            case .confirmedRecurring(let ids): updateDecisions { $0.bills.subtract(ids) }
            case .notRecurring(let id):
                updateDecisions { $0.notBills.remove(id) }
                Task { await refreshReminders() }
            }
        }
    }

    /// The two sides of a suggested transfer, as the ledger shows them.
    func rows(of pair: TransferPair) -> (outflow: LedgerTransaction, inflow: LedgerTransaction)? {
        var outflow: LedgerTransaction?
        var inflow: LedgerTransaction?
        for row in snapshot.transactions {
            if row.ledgerKey == pair.outflow { outflow = row } else if row.ledgerKey == pair.inflow { inflow = row }
        }
        guard let outflow, let inflow else { return nil }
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
