import FinanceCore
import FinanceIntelligence
import Foundation
import Testing

@Suite struct MomentTests {
    private let day = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func aGoalCountsOnceForEachTarget() {
        let id = UUID()
        func plan(_ saved: Decimal, of target: Decimal) -> SavingsPlan { SavingsPlan(id: id, name: "Trip", target: target, saved: saved, monthly: 50, currency: "USD") }
        #expect(MomentFinder.goals([plan(999, of: 1000)]).isEmpty)
        #expect(MomentFinder.goals([plan(0, of: 0)]).isEmpty)
        let first = MomentFinder.goals([plan(1000, of: 1000)])
        #expect(first.map(\.kind) == [.goal(name: "Trip", target: 1000)])
        #expect(first == MomentFinder.goals([plan(1000, of: 1000)]))
        #expect(first[0].id != MomentFinder.goals([plan(2000, of: 2000)])[0].id)
    }

    @Test func aMonthNeedsEveryBudgetToHold() throws {
        typealias Result = MomentFinder.BudgetResult
        func find(_ results: [Result]) -> Moment? { MomentFinder.month(day, currency: "USD", results: results) }
        #expect(find([]) == nil)
        #expect(find([Result(limit: 100, spent: 0)]) == nil, "an untouched budget isn't an achievement")
        #expect(find([Result(limit: 100, spent: 100.01), Result(limit: 900, spent: 1)]) == nil)
        let held = try #require(find([Result(limit: 100, spent: 100), Result(limit: 50, spent: -20)]))
        // A refund beyond the month's purchases doesn't add to what was left of the limit.
        #expect(held.kind == .month(start: day, budgets: 2, left: 50))
    }

    @Test func aLoanCountsWhenItWasOwedAndIsNot() {
        func ledger(_ kind: AccountKind, now: Decimal, before: Decimal?) -> LedgerSnapshot {
            LedgerSnapshot(accounts: [FinancialAccount(id: "a", name: "Car", institution: "", kind: kind, currency: "USD", balance: now, asOf: day)],
                           balances: before.map { [AccountBalance(accountID: "a", date: day.addingTimeInterval(-9_000_000), amount: $0)] } ?? [])
        }
        #expect(MomentFinder.debts(ledger(.loan, now: 0, before: -400), currency: "usd").map(\.kind) == [.debt(name: "Car")])
        #expect(MomentFinder.debts(ledger(.loan, now: -1, before: -400), currency: "USD").isEmpty)
        #expect(MomentFinder.debts(ledger(.loan, now: 0, before: nil), currency: "USD").isEmpty)
        #expect(MomentFinder.debts(ledger(.credit, now: 0, before: -400), currency: "USD").isEmpty)
        #expect(MomentFinder.debts(ledger(.loan, now: 0, before: -400), currency: "EUR").isEmpty)
    }
}
