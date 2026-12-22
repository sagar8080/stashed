import Foundation
import Testing
@testable import FinanceCore

/// A home and its loan, entered by hand, beside a checking account that reports every month.
@Suite struct PropertyTests {
    let calendar = Calendar(identifier: .gregorian)
    let home = FinancialAccount.propertyPrefix + "home", loan = FinancialAccount.owedPrefix + "home"

    func day(_ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: 12))! }

    /// Counted from March 10 at 300,000 with 200,000 owed; worth 320,000 since May 5.
    func ledger(counted: Bool = true) -> LedgerSnapshot {
        var balances = (1...6).map { AccountBalance(accountID: "chk", date: day($0, 28), amount: Decimal(1000 * $0)) }
        if counted { balances += [.init(accountID: home, date: day(3, 9), amount: 0), .init(accountID: loan, date: day(3, 9), amount: 0)] }
        balances += [.init(accountID: home, date: day(3, 10), amount: 300_000), .init(accountID: home, date: day(5, 5), amount: 320_000),
                     .init(accountID: loan, date: day(3, 10), amount: -200_000)]
        return LedgerSnapshot(accounts: [
            .init(id: "chk", name: "Checking", institution: "Bank", kind: .checking, currency: "USD", balance: 6000, asOf: day(6, 28)),
            .init(id: home, name: "Home", institution: "Property", kind: .other, currency: "USD", balance: 320_000, asOf: day(5, 5)),
            .init(id: loan, name: "Home loan", institution: "Property", kind: .loan, currency: "USD", balance: -200_000, asOf: day(3, 10))
        ], transactions: (1...6).flatMap { month in [
            LedgerTransaction(id: "pay\(month)", accountID: "chk", date: day(month, 1), merchant: "Payroll", amount: 2000, category: "Paycheck"),
            LedgerTransaction(id: "buy\(month)", accountID: "chk", date: day(month, 5), merchant: "Shop", amount: -1000, category: "Shopping")] },
        balances: balances)
    }

    func journey(_ ledger: LedgerSnapshot) -> BalanceJourney {
        BalanceJourney(snapshot: ledger, currency: "USD", through: day(6, 30), connectedSince: [:], calendar: calendar)
    }

    @Test func anEnteredValueHoldsUntilTheNextAndIsZeroBeforeItCounted() {
        let journey = journey(ledger()), worth: [Decimal?] = [1000, 2000, 103_000, 104_000, 125_000, 126_000]
        #expect((1...6).map { journey.total(in: day($0, 15)) } == worth)
        #expect((1...6).allSatisfy { journey.estimatedIDs(in: day($0, 15)).isEmpty })
        // It holds: the balance shown is the one entered, with its own date.
        #expect(journey.balances(in: day(4, 15)).first { $0.accountID == home } == .init(accountID: home, date: day(3, 10), amount: 300_000))
        let analytics = LedgerAnalytics(snapshot: ledger(), currency: "USD", calendar: calendar)
        #expect(analytics.netWorthHistory(ending: day(6, 30)).map(\.amount) == worth)
        #expect(analytics.history(through: day(6, 30), journey: journey).months(ending: day(6, 30), count: 6).map(\.displayBalance) == worth)
        #expect(analytics.history(through: day(6, 30)).months(ending: day(6, 30), count: 6).allSatisfy { !$0.isEstimated })
    }

    @Test func aValueWithNoStartIsUnknownBeforeItNotZero() {
        let journey = journey(ledger(counted: false))
        #expect(journey.total(in: day(2, 15)) == nil && journey.total(in: day(3, 15)) == 103_000)
        #expect(LedgerAnalytics(snapshot: ledger(counted: false), currency: "USD", calendar: calendar).netWorthHistory(ending: day(6, 30)).map(\.amount).count == 4)
    }

    @Test func aPropertyAloneStillHasAHistory() {
        var alone = ledger()
        alone.accounts.removeAll { $0.id == "chk" }
        let journey = journey(alone)
        #expect(journey.months.count == 4 && journey.total(in: day(6, 15)) == 120_000)
    }

    @Test func aPropertyHidesNoGapAndRaisesNoFalseOne() {
        let ledger = ledger()
        var bank = ledger
        bank.accounts.removeAll { $0.isEnteredByHand }
        bank.balances.removeAll { $0.accountID != "chk" }
        func analytics(_ ledger: LedgerSnapshot) -> LedgerAnalytics { LedgerAnalytics(snapshot: ledger, currency: "USD", calendar: calendar) }
        // Nothing about the bank account's own checks changes when a home joins it.
        let with = analytics(ledger).balanceComparison(through: day(6, 30)), without = analytics(bank).balanceComparison(through: day(6, 30))
        #expect(with.difference == without.difference && with.uncheckedCount == without.uncheckedCount && with.mismatchCount == without.mismatchCount)
        #expect(with.closing == 126_000)
        #expect(analytics(ledger).history(through: day(6, 30)).coverage.map(\.id) == ["chk"])
        #expect(analytics(ledger).cashCoverage(through: day(6, 30)).comparable == analytics(bank).cashCoverage(through: day(6, 30)).comparable)
        #expect(analytics(ledger).worthMovement(through: day(6, 30)).last?.amount == 126_000)
        #expect(analytics(ledger).worthMovement(through: day(5, 30)).first { $0.id == "Home, new value" }?.amount == 20_000)
        #expect(AccountMatch.suggestions(ledger.accounts + [.init(id: FinancialAccount.propertyPrefix + "car", name: "Home 1", institution: "Property", kind: .other,
                                                                  currency: "USD", balance: 320_000, asOf: day(5, 5))]).isEmpty)
    }
}
