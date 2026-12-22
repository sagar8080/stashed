import FinanceCore
import Foundation

/// Something the person worked toward and got to: worth saying once, then never again.
public struct Moment: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A savings goal reached its target.
        case goal(name: String, target: Decimal)
        /// Every budget ended a whole month within its limit. `left` is what remained across them.
        case month(start: Date, budgets: Int, left: Decimal)
        /// A loan that was owed on is paid off.
        case debt(name: String)
    }

    /// Changes when the goal's target does, so a raised target can be reached again.
    public let id: String
    public let kind: Kind

    public init(id: String, kind: Kind) { self.id = id; self.kind = kind }
}

public enum MomentFinder {
    /// What one budget came to in a finished month.
    public struct BudgetResult: Equatable, Sendable {
        public let limit: Decimal
        public let spent: Decimal
        public init(limit: Decimal, spent: Decimal) { self.limit = limit; self.spent = spent }
    }

    public static func goals(_ goals: [SavingsPlan]) -> [Moment] {
        goals.filter { $0.target > 0 && $0.saved >= $0.target }
            .map { Moment(id: "goal.\($0.id.uuidString).\($0.target)", kind: .goal(name: $0.name, target: $0.target)) }
    }

    /// Nil unless every budget held and money was spent against at least one of them. The caller passes only
    /// a month the ledger covers from end to end.
    public static func month(_ start: Date, currency: String, results: [BudgetResult], calendar: Calendar = .current) -> Moment? {
        guard !results.isEmpty, results.allSatisfy({ $0.limit > 0 && $0.spent <= $0.limit }), results.contains(where: { $0.spent > 0 }) else { return nil }
        let parts = calendar.dateComponents([.year, .month], from: start)
        return Moment(id: "month.\(currency).\(parts.year ?? 0)-\(parts.month ?? 0)",
                      kind: .month(start: start, budgets: results.count, left: results.reduce(0) { $0 + $1.limit - max(0, $1.spent) }))
    }

    /// Loans whose latest reported balance owes nothing, after a report that did.
    /// Credit cards are left out: one paid in full each month would celebrate twelve times a year.
    public static func debts(_ snapshot: LedgerSnapshot, currency: String) -> [Moment] {
        let owed = Set(snapshot.balances.filter { $0.amount < 0 }.map(\.accountID))
        return snapshot.accounts.filter {
            $0.kind == .loan && $0.currency.caseInsensitiveCompare(currency) == .orderedSame && $0.balance >= 0 && owed.contains($0.id)
        }.map { Moment(id: "debt.\($0.id)", kind: .debt(name: $0.name)) }
    }
}
