import Foundation
import Testing
@testable import FinanceCore

private let unitCalendar: Calendar = {
    var result = Calendar(identifier: .gregorian)
    result.timeZone = TimeZone(secondsFromGMT: 0)!
    return result
}()

private func statementDay(_ day: Int) -> Date {
    unitCalendar.date(from: DateComponents(year: 2025, month: 1, day: day, hour: 12))!
}

private func decimal(_ value: String) -> Decimal {
    Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))!
}

private func account(_ id: String, _ code: String = "USD", _ kind: AccountKind = .checking,
                     _ balance: Decimal = 0) -> FinancialAccount {
    .init(id: id, name: id, institution: "Fixture", kind: kind, currency: code, balance: balance, asOf: statementDay(31))
}

private func entry(_ id: String, _ amount: Decimal, _ category: String = "Dining", in accountID: String = "bank",
                   on day: Int = 5) -> LedgerTransaction {
    .init(id: id, accountID: accountID, date: statementDay(day), merchant: category, amount: amount, category: category)
}

private func report(_ snapshot: LedgerSnapshot, _ overlay: LedgerOverlay = .init(), currency: String = "USD") -> FinancialReport {
    EconomicLedger(snapshot: snapshot, overlay: overlay, calendar: unitCalendar)
        .report(.init(currency: currency, through: statementDay(31), calendar: unitCalendar))
}

@Test func supportedCurrencyUnitsAcceptOnlyExactCashAmounts() {
    for code in ["USD", "usd", "jPy", "EUR", "KWD"] { #expect(CurrencyPrecision.isValid(code)) }
    for code in ["", " USD", "USD ", "123", "XX", "XXX", "ZZZ", "USＤ"] {
        #expect(!CurrencyPrecision.isValid(code))
        #expect(!CurrencyPrecision.isExact(1, currency: code))
    }
    for (code, last, outside) in [
        ("JPY", "999999999999999999", "1000000000000000000"),
        ("usd", "9999999999999999.99", "10000000000000000"),
        ("KWD", "999999999999999.999", "1000000000000000")
    ] {
        #expect(CurrencyPrecision.isExact(decimal(last), currency: code))
        #expect(!CurrencyPrecision.isExact(-decimal(outside), currency: code))
        #expect(!CurrencyPrecision.isExact(.nan, currency: code))
    }
    #expect(CurrencyPrecision.isExact(decimal("-0.0100"), currency: "usd"))
    #expect(!CurrencyPrecision.isExact(decimal("-0.001"), currency: "usd"))
    #expect(CurrencyPrecision.isExact(decimal("-0.001"), currency: "kwd"))
    #expect(!CurrencyPrecision.isExact(decimal("1.0001"), currency: "kwd"))
    #expect(!CurrencyPrecision.isExact(decimal("1.01"), currency: "jpy"))
}

@Test func incomeRefundsCorrectionsAndTransfersConserveTheLastMinorUnit() {
    let cent = decimal("0.01")
    let rows = [
        entry("salary", 100, "Salary"), entry("clawback", -cent, "Salary"),
        entry("charge", -cent, "Dining"), entry("refund", 3 * cent, "Dining"),
        entry("books", -2 * cent, "Books"), entry("out", -cent, "Transfer"),
        entry("in", cent, "Transfer", in: "save", on: 6),
        entry("euro", -8, "Dining", in: "foreign")
    ]
    var source = LedgerSnapshot(accounts: [account("bank", "usd", .checking, 100 - 2 * cent),
        account("save", "usd", .savings, cent), account("foreign", "EUR", .checking, -8)], transactions: rows)
    source.balances = source.accounts.map { .init(accountID: $0.id, date: statementDay(0), amount: 0) }
    var overlay = LedgerOverlay()
    overlay.evidence.intervals = source.accounts.map { .init(accountID: $0.id, firstDay: statementDay(1), lastDay: statementDay(31)) }
    let statement = report(source, overlay)
    #expect(statement.reconciliation.isConsistent)
    #expect(statement.reconciliation.postingDifference == 0)
    #expect(statement.reconciliation.flowDifference == 0)
    #expect(statement.reconciliation.unexplainedMagnitude == 0)
    #expect(statement.netSavings == 100 - cent)
    #expect(statement.grossMovement == cent && statement.flow.netTransfers == 0)
    #expect(statement.flow.spent == 2 * cent && statement.flow.refunds == 2 * cent)
    #expect(statement.balances.closing == statement.netSavings)
    #expect(report(source, overlay, currency: "eur").netSavings == -8)
    source.transactions.reverse()
    #expect(report(source, overlay).reconciliation == statement.reconciliation)
}

@Test func oppositeStatementDiscrepanciesRemainVisibleByIntervalAndAccount() {
    let cent = decimal("0.01")
    let source = LedgerSnapshot(accounts: [account("bank"), account("card", "USD", .credit)], balances: [
        .init(accountID: "bank", date: statementDay(1), amount: 0),
        .init(accountID: "bank", date: statementDay(10), amount: cent),
        .init(accountID: "card", date: statementDay(1), amount: 0),
        .init(accountID: "card", date: statementDay(10), amount: -cent)
    ])
    let check = report(source)
    #expect(check.balances.difference == 0)
    #expect(check.reconciliation.balanceMismatches.map(\.accountID) == ["bank", "bank", "card", "card"])
    #expect(check.reconciliation.balanceMismatches.map(\.difference) == [cent, -cent, -cent, cent])
    #expect(check.reconciliation.unexplainedMagnitude == 4 * cent)
    #expect(!check.reconciliation.isConsistent && check.partial && check.netSavings == nil)
}

@Test func malformedMoneyAndAmbiguousIdentitiesCannotSupplyVerifiedTotals() {
    let tiny = decimal("0.001")
    let source = LedgerSnapshot(accounts: [account("bank"), account("foreign", "KWD")], transactions: [
        entry("subcent", tiny), entry("bad", .nan), entry("valid", -tiny, in: "foreign")
    ])
    let usd = report(source)
    #expect(usd.flow.postings.isEmpty)
    #expect(usd.reconciliation.invalidAmountCount == 2)
    #expect(usd.netSavings == nil && !usd.reconciliation.isConsistent)
    let kwd = report(source, currency: "KWD")
    #expect(kwd.reconciliation.isConsistent && kwd.flow.netSpending == tiny)
    #expect(kwd.partial && kwd.netSavings == nil)
    let malformed = LedgerSnapshot(accounts: [account("bad", "USD "), account("twice"), account("twice", "EUR")],
        transactions: [entry("orphan", -5), entry("ambiguous", -8, in: "twice")])
    let check = report(malformed)
    #expect(check.reconciliation.invalidCurrencyCount == 1)
    #expect(check.reconciliation.invalidRecordCount == 2)
    #expect(check.balances.closing == nil && check.flow.postings.isEmpty && check.partial)
    let nav = decimal("125.123456")
    let fund = LedgerSnapshot(accounts: [account("fund", "USD", .investment, nav)])
    #expect(StatementEvidence(digest: "nav", snapshot: fund).validStructure)
    let priced = report(fund)
    #expect(priced.balances.closing == nav && priced.reconciliation.invalidAmountCount == 1)
}

@Test func splitConservationRequiresSignCurrencyAndExactSum() {
    let tiny = decimal("0.001")
    let line = entry("purchase", -1)
    let pieces = [SplitLine(category: "Books", amount: -tiny), SplitLine(category: "Dining", amount: -1 + tiny)]
    #expect(!SplitLine.isValid(pieces, total: -1, currency: "USD"))
    #expect(SplitLine.isValid(pieces, total: -1, currency: "KWD"))
    #expect(!SplitLine.isValid([.init(category: "Books", amount: -2), .init(category: "Refund", amount: 1)], total: -1))
    let source = LedgerSnapshot(accounts: [account("bank")], transactions: [line])
    let statement = report(source, .init(splits: [line.ledgerKey: pieces]))
    #expect(statement.reconciliation.invalidAmountCount == 1)
    #expect(statement.unresolved.map(\.id) == ["purchase"])
    #expect(statement.flow.netActivity == -1 && statement.flow.netSpending == 0)
    #expect(statement.reconciliation.flowDifference == 0 && statement.reconciliation.postingDifference == 0)
}

@Test func verifiedLinkMustHaveOneEligiblePeerPerLeg() {
    let out = entry("out", -10, "Transfer")
    let first = entry("a", 10, "Transfer", in: "save")
    let other = entry("b", 10, "Transfer", in: "second")
    let source = LedgerSnapshot(accounts: [account("bank"), account("save", "USD", .savings), account("second")],
        transactions: [out, first, other])
    let pair = TransferPair(outflow: out.ledgerKey, inflow: first.ledgerKey)
    let second = TransferPair(outflow: out.ledgerKey, inflow: other.ledgerKey)
    let conflict = report(source, .init(linkedTransfers: [pair, second]))
    #expect(conflict.unresolved.count == 3 && conflict.routes.isEmpty)
    #expect(conflict.flow.netActivity == 10 && conflict.reconciliation.postingDifference == 0)
    #expect(conflict.partial)
    let rejected = report(source, .init(linkedTransfers: [pair], rejectedTransfers: [pair]))
    #expect(rejected.unresolved.count == 2)
    #expect(rejected.routes.allSatisfy { $0.resolution != .paired })
}

@Test func cutoffsRecognizeAnExactInstantAndOnlyTheSelectedAccountLeg() {
    let end = statementDay(8)
    let before = Date(timeIntervalSinceReferenceDate: end.timeIntervalSinceReferenceDate.nextDown)
    var bank = account("bank", "USD", .checking, -1)
    bank.asOf = before
    var out = entry("out", -1, "Transfer")
    var receipt = entry("receipt", 1, "Transfer", in: "save")
    out.date = before
    receipt.date = end
    let ledger = EconomicLedger(snapshot: .init(accounts: [bank, account("save", "USD", .savings, 1)],
        transactions: [out, receipt]), calendar: unitCalendar)
    let window = DateInterval(start: statementDay(7), end: end)
    let early = ledger.report(.init(currency: "USD", through: end, interval: window, calendar: unitCalendar))
    #expect(early.balances.accounts.first?.last?.date == before)
    #expect(early.grossMovement == 1 && early.inTransit == 1 && early.flow.netActivity == -1)
    #expect(early.reconciliation.isConsistent)
    let later = ledger.report(.init(currency: "USD", through: end, interval: .init(start: end, end: statementDay(9)),
        accountIDs: ["save"], calendar: unitCalendar))
    #expect(later.flow.netActivity == 1 && later.grossMovement == 1)
    #expect(later.inTransit == 0 && later.reconciliation.isConsistent)
    #expect(ledger.report(.init(currency: "USD", through: end)).inTransit == 0)
}

@Test func statementAndBankCashInputsRejectSubunitsWithoutChangingTheEvidence() {
    let amount = decimal("0.001")
    let source = LedgerSnapshot(accounts: [account("bank")], transactions: [entry("buy", -amount)])
    let document = StatementEvidence(digest: "fixture", snapshot: source)
    #expect(!document.validStructure)
    let plan = StatementPlan([document], stored: .init(), suffixes: [:], known: [])
    #expect(plan.accepted.isEmpty && plan.deferred.first?.snapshot.transactions.first?.amount == -amount)
    let delta = PlaidDelta(snapshot: source, suffixes: [:], removed: [], nextCursor: "fixture")
    #expect(throws: PlaidImportError.conflict) {
        try PlaidImportPlan(delta, stored: .init(), suffixes: [:], statementRows: [], mappedAccounts: [:],
            mappedRows: [:], requested: [:])
    }
    var revised = source
    revised.accounts[0].currency = "kwd"
    #expect(StatementEvidence(digest: "revised", snapshot: revised).validStructure)
    revised.balances = [.init(accountID: "bank", date: statementDay(2), amount: decimal("0.0001"))]
    #expect(!StatementEvidence(digest: "bad-close", snapshot: revised).validStructure)
}

@Test func currentReportsWinTiesWhileDisputedHistoricalEvidenceCannotCertifyAClose() {
    let current = account("bank", "USD", .checking, 100)
    var source = LedgerSnapshot(accounts: [current], balances: [
        .init(accountID: "bank", date: statementDay(1), amount: 100),
        .init(accountID: "bank", date: statementDay(1), amount: 101),
        .init(accountID: "bank", date: current.asOf, amount: 0)
    ])
    let statement = report(source)
    #expect(statement.balances.closing == 100)
    #expect(statement.balances.uncheckedCount == 1)
    #expect(statement.reconciliation.invalidRecordCount == 1)
    source.balances.reverse()
    #expect(report(source).reconciliation == statement.reconciliation)
}

@Test func repeatedSplitIdentifiersCannotCauseTwoSourcesToShareAnEvent() {
    let one = entry("one", -3), two = entry("two", -3)
    var item = SplitLine(category: "Books", amount: -1)
    item.identity = "ambiguous"
    let entries = [item, SplitLine(category: "Dining", amount: -2)]
    let split = LedgerOverlay(splits: [one.ledgerKey: entries, two.ledgerKey: entries])
    let ledger = EconomicLedger(snapshot: .init(accounts: [account("bank")], transactions: [one, two]), overlay: split)
    #expect(ledger.invalidSources == [one.ledgerKey, two.ledgerKey])
    #expect(ledger.events.count == 2 && ledger.events.allSatisfy { $0.kind == .unresolved && $0.balances })
    let check = ledger.report(.init(currency: "USD", through: statementDay(31)))
    #expect(check.flow.netActivity == -6 && check.reconciliation.invalidRecordCount == 2)
}

@Test func balancedNumbersCannotHideAnIncorrectJournalRoleOrSource() throws {
    let source = LedgerSnapshot(accounts: [account("bank")], transactions: [entry("charge", -2)])
    let event = try #require(EconomicLedger(snapshot: source).events.first)
    let offset = event.postings[1]
    let wrong = Posting(role: .income, source: offset.source, splitID: nil, date: offset.date,
                        amount: offset.amount, currency: offset.currency)
    let broken = JournalEvent(basis: event.basis, id: event.id, kind: event.kind, resolution: event.resolution,
        postings: [event.postings[0], wrong], observed: event.observed, policyVersion: event.policyVersion)
    #expect(event.balances && !broken.balances)
    #expect(broken.postings.reduce(Decimal.zero) { $0 + $1.amount } == 0)
}

@Test func interestUsesEachAccountsMinorUnitThroughoutPayoff() throws {
    for (code, balance, expected) in [("JPY", "150", "2"), ("KWD", "12.345", "0.123"), ("USD", "12.50", "0.13")] {
        let debt = try #require(DebtPlanner.debts(
            in: .init(accounts: [account("card", code, .credit, -decimal(balance))]),
            terms: [.init(accountID: "card", apr: 12, minimumPayment: 500)]
        ).first)
        let plan = DebtPlanner.plan([debt], strategy: .minimums, from: statementDay(1))
        #expect(debt.monthlyInterest == decimal(expected))
        #expect(plan.months == 1 && plan.totalInterest == debt.monthlyInterest)
        #expect(plan.debts.first?.firstPayment == debt.balance + debt.monthlyInterest)
    }
}
