import FinanceCore
import Foundation
import Testing

private let journeyCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
}()
private func stamp(_ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
    journeyCalendar.date(from: DateComponents(year: 2025, month: month, day: day, hour: hour))!
}

private func bankJourney() -> LedgerSnapshot {
    let bank = FinancialAccount(id: "bank", name: "Cash", institution: "Fixture", kind: .checking,
                                currency: "USD", balance: 740, asOf: stamp(4, 10, 8))
    let card = FinancialAccount(id: "card", name: "Card", institution: "Fixture", kind: .credit,
                                currency: "usd", balance: -130, asOf: stamp(4, 10, 8))
    func row(_ key: String, _ id: String, _ date: Date, _ amount: Decimal, pending: Bool = false) -> LedgerTransaction {
        LedgerTransaction(id: key, accountID: id, date: date, merchant: "Fixture", amount: amount,
                          category: key == "move" ? "Transfer" : "Dining", isPending: pending)
    }
    return LedgerSnapshot(accounts: [bank, card], transactions: [
        row("start", "bank", stamp(1, 25), 100), row("start", "card", stamp(1, 25), -15),
        row("move", "bank", stamp(2, 28), -120), row("move", "card", stamp(3, 1), 120),
        row("purchase", "card", stamp(3, 9), -100), row("fee", "bank", stamp(4, 10), -40),
        row("hold", "card", stamp(4, 4), -700, pending: true), row("future", "card", stamp(4, 11), -30)
    ], balances: [.init(accountID: "bank", date: bank.asOf, amount: 0)])
}

private let starts = ["bank": stamp(1, 25), "card": stamp(1, 25)]
private let through = stamp(4, 10, 23)
private func journey(_ ledger: LedgerSnapshot, since: [String: Date] = starts) -> BalanceJourney {
    BalanceJourney(snapshot: ledger, currency: "USD", through: through, connectedSince: since, calendar: journeyCalendar)
}

@Test func signedBankHistoryStaysSeparateFromTheBooks() {
    let raw = bankJourney(), series = journey(raw)
    #expect(series.months.count == 4)
    #expect(series.total(in: stamp(4, 1)) == 610)
    #expect(series.total(in: stamp(3, 1)) == 650)
    #expect(series.total(in: stamp(2, 1)) == 630)
    #expect(series.total(in: stamp(1, 1)) == 750)
    #expect(series.estimatedIDs(in: stamp(4, 1)).isEmpty)
    #expect(series.estimatedIDs(in: stamp(3, 1)) == ["bank", "card"])
    let books = LedgerAnalytics(snapshot: raw, calendar: journeyCalendar)
    let history = books.history(through: through, journey: series).months(ending: through, count: 4)
    #expect(history.map(\.netWorth) == [nil, nil, nil, 610])
    #expect(history.map(\.displayBalance) == [750, 630, 650, 610])
    #expect(history.map(\.isEstimated) == [true, true, true, false])
    #expect(books.history(through: through).months(ending: through, count: 4).map(\.displayBalance) == [nil, nil, nil, 610])
    #expect(books.netWorthHistory(ending: through, months: 4).map(\.amount) == [610])
    #expect(!books.hasStatementCoverage(from: stamp(1, 25), through: through))
}

@Test func balanceEstimatesRequireAccountScopePeriodAndEligibleSource() {
    let snapshot = bankJourney()
    #expect(journey(snapshot, since: [:]).months.count == 1)
    #expect(journey(snapshot, since: ["card": stamp(1, 25)]).total(in: stamp(3, 1)) == nil)
    #expect(journey(snapshot, since: ["card": stamp(2, 1), "bank": stamp(1, 25)]).total(in: stamp(1, 1)) == nil)
    var scoped = snapshot
    scoped.accounts.removeLast()
    #expect(LedgerAnalytics(snapshot: scoped, calendar: journeyCalendar)
        .history(through: through, journey: journey(snapshot)).months(ending: through, count: 2).first?.displayBalance == nil)
    for kind in [AccountKind.investment, .loan, .other] {
        var unsupported = snapshot
        unsupported.accounts[0].kind = kind
        #expect(journey(unsupported).total(in: stamp(3, 1)) == nil)
    }
    var duplicate = snapshot
    duplicate.transactions.append(snapshot.transactions[2])
    #expect(journey(duplicate).total(in: stamp(3, 1)) == nil)
}

@Test func conflictingAnchorsRejectTheDisputedSegmentAndKeepRealReports() {
    var ledger = bankJourney()
    ledger.balances.append(.init(accountID: "bank", date: stamp(1, 31), amount: 900))
    #expect(journey(ledger).total(in: stamp(2, 15)) == 630)
    ledger.balances.append(.init(accountID: "bank", date: stamp(1, 31, 20), amount: 901))
    let disputed = journey(ledger)
    #expect(disputed.total(in: stamp(1, 31)) == 751)
    #expect(disputed.total(in: stamp(2, 28)) == nil)
    #expect(disputed.total(in: stamp(3, 31)) == nil)
    #expect(disputed.total(in: through) == 610)
}
