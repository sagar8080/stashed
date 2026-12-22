import FinanceCore
import Foundation

/// What each budget carries over and the limits it has had, and the one-number budget for each currency.
struct BudgetBook: WorkspaceFeature {
    static let key = "budget.book"
    /// By the budget's id.
    private(set) var rollovers: [String: BudgetRollover] = [:]
    /// By currency code.
    private(set) var flexible: [String: FlexibleRule] = [:]
    /// Whether Budgets opens on the one number rather than on categories.
    var leadsWithFlexible = false

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rollovers = try values.decodeIfPresent([String: BudgetRollover].self, forKey: .rollovers) ?? [:]
        flexible = try values.decodeIfPresent([String: FlexibleRule].self, forKey: .flexible) ?? [:]
        leadsWithFlexible = try values.decodeIfPresent(Bool.self, forKey: .leadsWithFlexible) ?? false
    }

    subscript(budget: UUID) -> BudgetRollover? {
        get { rollovers[budget.uuidString] }
        // Without a start or an earlier limit there is nothing to remember.
        set { rollovers[budget.uuidString] = newValue.flatMap { $0 == BudgetRollover() ? nil : $0 } }
    }

    func flexible(in currency: String) -> FlexibleRule { flexible[currency.uppercased()] ?? FlexibleRule() }
    mutating func setFlexible(_ rule: FlexibleRule, in currency: String) {
        flexible[currency.uppercased()] = rule == FlexibleRule() ? nil : rule
    }

    var byBudget: [UUID: BudgetRollover] {
        Dictionary(uniqueKeysWithValues: rollovers.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    /// Notes every limit that changed, so earlier months keep the one they had.
    mutating func follow(_ old: [BudgetLimit], _ new: [BudgetLimit], in month: LedgerMonth) {
        guard old != new else { return }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for budget in new {
            guard let prior = before[budget.id] else {
                self[budget.id] = BudgetRollover(made: month)
                continue
            }
            guard prior != budget else { continue }
            var rollover = self[budget.id] ?? BudgetRollover()
            if SpendingCategory.key(prior.category) != SpendingCategory.key(budget.category) { rollover.restart(in: month, limit: budget.limit) }
            else if prior.limit != budget.limit { rollover.changeLimit(from: prior.limit, to: budget.limit, in: month) }
            self[budget.id] = rollover
        }
        let kept = Set(new.map(\.id.uuidString))
        rollovers = rollovers.filter { kept.contains($0.key) }
    }

    mutating func rename(_ old: String, to new: String) {
        for key in rollovers.keys { rollovers[key]?.rename(old, to: new) }
        for key in flexible.keys { flexible[key]?.rename(old, to: new) }
    }
}

extension AppState {
    var budgetBook: BudgetBook { feature() }

    /// The month limits change in: today's, whichever month is on screen.
    var budgetMonth: LedgerMonth { LedgerMonth(reference) }

    /// Starts carrying a budget over from a month, or stops with nil.
    @discardableResult
    func setRollover(_ budget: BudgetLimit, from month: Date?) -> Bool {
        updateFeature(BudgetBook.self) { book in
            var rollover = book[budget.id] ?? BudgetRollover()
            if let month { rollover.turnOn(from: LedgerMonth(month), limit: budget.limit) } else { rollover.turnOff() }
            book[budget.id] = rollover
        }
    }

    @discardableResult
    func updateFlexible(_ change: (inout FlexibleRule) -> Void) -> Bool {
        let code = currency
        return updateFeature(BudgetBook.self) { book in
            var rule = book.flexible(in: code)
            change(&rule)
            book.setFlexible(rule, in: code)
        }
    }

    /// Makes the budgets inside a group into one for all of it. Narrower budgets would count the same spending twice, so
    /// the group takes their limits, and what the ones that carried over had left.
    @discardableResult
    func combineBudgets(into budget: BudgetLimit, group: String) -> Bool {
        let inside = preferences.budgets.filter {
            $0.id != budget.id && $0.isInCurrency(budget.currency) && SpendingCategory.key(overlay.group(of: $0.category)) == SpendingCategory.key(group)
        }
        let limit = ([budget] + inside).reduce(Decimal.zero) { $0 + $1.limit }
        var book = budgetBook
        let combined = BudgetRollover.combining(([budget] + inside).map { ($0, book[$0.id]) }, limit: limit, in: budgetMonth)
        for item in inside { book[item.id] = nil }
        book[budget.id] = combined
        return updatePreferences(book: book) { preferences in
            preferences.budgets.removeAll { item in inside.contains { $0.id == item.id } }
            if let index = preferences.budgets.firstIndex(where: { $0.id == budget.id }) {
                preferences.budgets[index].category = group
                preferences.budgets[index].limit = limit
            }
        }
    }
}
