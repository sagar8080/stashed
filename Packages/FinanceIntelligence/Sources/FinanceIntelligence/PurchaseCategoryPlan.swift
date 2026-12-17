import FinanceCore
import Foundation

/// An automatic label is reversible metadata on an already established expense.
/// No model or category guess can decide whether money left the person's accounts.
public struct PurchaseCategoryPlan: Sendable {
    public let request: PrivacyGate.Prepared
    private let labels: [TransactionKey: LocalSpendingCategory]
    private let pending: [(target: Candidate, expected: String?)]
    public var needsModel: Bool { !pending.isEmpty }
    private static let historySource = "consistent merchant history"

    private struct Candidate: Sendable {
        let raw: LedgerTransaction
        let merchant: String
        let scope: String
    }

    private struct History {
        var categories: Set<String> = []
        var days: Set<Date> = []
    }

    public init(rawSnapshot: LedgerSnapshot, snapshot: LedgerSnapshot, overlay: LedgerOverlay,
                mapped: Set<TransactionKey>, dismissed: Set<String>, withheld: Set<String>,
                asked: Set<String>, through: Date, calendar: Calendar = .current) throws {
        let original = Dictionary(rawSnapshot.transactions.map { ($0.ledgerKey, $0) },
                                  uniquingKeysWith: { first, _ in first })
        let currencies = Dictionary(snapshot.accounts.map { ($0.id, $0.currency.uppercased()) },
                                    uniquingKeysWith: { first, _ in first })
        let allowed = LocalSpendingCategory.allowed.filter {
            overlay.category($0) == $0 && overlay.hiddenCategories[SpendingCategory.key($0)] == nil
        }
        let canonical = Dictionary(allowed.map { (SpendingCategory.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        // Masking a merchant must not change a previously assigned category.
        // Identity or source changes always invalidate an old estimate.
        var next = overlay.localCategories.filter { key, value in
            original[key].map(value.matches) == true
        }
        var targets: [Candidate] = []
        var known: [String: History] = [:]
        var eligibility: [String: Bool] = [:]
        func eligible(_ row: LedgerTransaction, merchant: String) -> Bool {
            if let result = eligibility[row.merchant] { return result }
            let result = !Self.mixedMerchant(merchant) &&
                PrivacyGate.holdBack(.init(merchant: row.merchant, amount: row.amount)) == nil &&
                PrivacyGate.clean(row.merchant).map { !PrivacyGate.readsLikeInstructions($0) } == true
            eligibility[row.merchant] = result
            return result
        }
        for row in snapshot.transactions where row.economicKind == .expense && row.amount < 0 &&
            !row.isPending && row.date <= through && row.transferPeer == nil && row.splitParentID == nil {
            try Task.checkCancellation()
            let key = row.ledgerKey
            guard let raw = original[key], !raw.id.hasPrefix("manual-"), !raw.isPending,
                  raw.merchant == row.merchant, row.merchant != LedgerOverlay.privateLabel,
                  !overlay.isPrivate(raw), overlay.edits[key]?.merchant == nil,
                  overlay.evidence.overrides[key] == nil, overlay.splits[key] == nil,
                  let currency = currencies[row.accountID], !currency.isEmpty else { continue }
            let merchant = MerchantName.key(raw.merchant)
            let scope = [merchant, "out", currency].joined(separator: "|")
            guard !merchant.isEmpty, !withheld.contains(merchant), !dismissed.contains(scope) else { continue }

            guard LocalSpendingCategory.isFallback(raw.category), overlay.edits[key]?.category == nil,
                  overlay.category(raw.category) == raw.category, overlay.hiddenCategories[SpendingCategory.key(raw.category)] == nil,
                  !overlay.rules.contains(where: { $0.matches(raw) }),
                  raw.category == row.category || overlay.localCategory(for: raw) != nil else { continue }
            next[key] = nil
            guard eligible(raw, merchant: merchant) else { continue }
            targets.append(.init(raw: raw, merchant: merchant, scope: scope))
            known[scope] = History()
        }
        if !targets.isEmpty {
            for row in snapshot.transactions where row.economicKind == .expense && row.amount < 0 &&
                !row.isPending && row.date <= through && row.transferPeer == nil && row.splitParentID == nil {
                try Task.checkCancellation()
                let key = row.ledgerKey
                guard !LocalSpendingCategory.isFallback(row.category), let raw = original[key],
                      !raw.id.hasPrefix("manual-"), raw.merchant == row.merchant,
                      row.merchant != LedgerOverlay.privateLabel, let currency = currencies[row.accountID] else { continue }
                let merchant = MerchantName.key(raw.merchant)
                let scope = [merchant, "out", currency].joined(separator: "|")
                guard known[scope] != nil, !overlay.isPrivate(raw), overlay.localCategory(for: raw) == nil,
                      eligible(raw, merchant: merchant) else { continue }
                known[scope]?.categories.insert(SpendingCategory.key(row.category))
                known[scope]?.days.insert(calendar.startOfDay(for: row.date))
            }
        }
        var model: [(target: Candidate, expected: String?)] = []
        for target in targets {
            try Task.checkCancellation()
            let row = target.raw, key = row.ledgerKey
            guard let history = known[target.scope], history.categories.count <= 1 else { continue }
            if let category = history.categories.first {
                // Even one conflicting or out-of-catalog label vetoes a model
                // estimate. Require distinct posting days for automatic reuse.
                guard let match = canonical[category] else { continue }
                if history.days.count >= 2 {
                    next[key] = .init(row: row, category: match, engine: Self.historySource)
                    continue
                }
            }
            guard mapped.contains(key) else { continue }
            if let prior = overlay.localCategory(for: row), prior.engine != Self.historySource,
               allowed.contains(prior.category),
               history.categories.isEmpty || history.categories.contains(SpendingCategory.key(prior.category)) {
                next[key] = prior
                continue
            }
            model.append((target, history.categories.first))
        }
        labels = next
        pending = model
        let input = model.filter { !asked.contains($0.target.merchant) }.map {
            PrivacyGate.Candidate(merchant: $0.target.raw.merchant, amount: $0.target.raw.amount)
        }
        request = PrivacyGate.prepare(input, categories: allowed, destination: .mac)
    }

    public func categories(answers: [String: ModelSuggestion], engine: Engine?) throws -> [TransactionKey: LocalSpendingCategory] {
        try categories(answers: answers, engines: engine.map { [$0] } ?? [])
    }

    public func categories(answers: [String: ModelSuggestion], engines: [Engine]) throws -> [TransactionKey: LocalSpendingCategory] {
        var next = labels
        guard !engines.isEmpty else { return next }
        for (target, expected) in pending {
            try Task.checkCancellation()
            guard let answer = answers[target.merchant], !answer.engine.isCloud, engines.contains(answer.engine),
                  answer.confidence == .high, request.request.categories.contains(answer.category),
                  expected == nil || expected == SpendingCategory.key(answer.category) else { continue }
            next[target.raw.ledgerKey] = .init(row: target.raw, category: answer.category, engine: answer.engine.name)
        }
        return next
    }

    // A payment processor, marketplace or generic descriptor does not
    // identify the kind of goods bought, even after repeated transactions.
    private static func mixedMerchant(_ key: String) -> Bool {
        if ["payment", "purchase", "card purchase", "debit", "charge", "transaction", "other",
            "unknown", "unknown merchant", "merchant", "check", "ach", "pos"].contains(key) { return true }
        return ["apple", "itunes", "google", "amazon", "amzn", "paypal", "venmo", "zelle", "cash app", "stripe", "square"]
            .contains { key == $0 || key.hasPrefix($0 + " ") || key.hasPrefix($0 + ".") }
    }
}
