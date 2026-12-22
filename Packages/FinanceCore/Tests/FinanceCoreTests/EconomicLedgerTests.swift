import Foundation
import Testing
@testable import FinanceCore

private let calendar = Calendar(identifier: .gregorian)
private func day(_ offset: Int) -> Date {
    calendar.date(from: DateComponents(year: 2025, month: 1, day: offset))!
}

private func example(_ count: Int = 3) -> (LedgerSnapshot, LedgerOverlay) {
    var snapshot = LedgerSnapshot(), overlay = LedgerOverlay()
    func account(_ id: String, _ kind: AccountKind, _ opening: Decimal, _ january: Decimal, _ closing: Decimal) {
        snapshot.accounts.append(.init(id: id, name: id, institution: "Example", kind: kind, currency: "usd", balance: closing, asOf: day(59)))
        snapshot.balances.append(.init(accountID: id, date: day(0), amount: opening))
        snapshot.balances.append(.init(accountID: id, date: day(31), amount: january))
        overlay.evidence.intervals.append(.init(accountID: id, firstDay: day(1), lastDay: day(59)))
    }
    func add(_ id: String, _ date: Int, _ name: String, _ amount: Decimal) {
        snapshot.transactions.append(.init(id: "\(date)", accountID: id, date: day(date), merchant: name, amount: amount, category: ""))
    }
    account("bank", .checking, 80, 480, 430)
    add("bank", 2, "Payroll", 500)
    add("bank", 31, "Transfer to savings", -100)
    add("bank", 47, "Credit card payment", -50)
    if count > 1 {
        account("card", .credit, 0, -60, 0)
        add("card", 9, "Whole Foods", -60)
        add("card", 40, "Whole Foods refund", 10)
        add("card", 47, "Payment thank you", 50)
    }
    if count > 2 {
        account("savings", .savings, 20, 20, 122)
        add("savings", 32, "Transfer from checking", 100)
        add("savings", 56, "Interest earned", 2)
    }
    return (snapshot, overlay)
}

@Test func progressiveCoverageAndClearing() {
    let scope = ReportScope(currency: "USD", through: day(59))
    for count in 1...3 {
        var (snapshot, overlay) = example(count)
        let ledger = EconomicLedger(snapshot: snapshot, overlay: overlay)
        let report = ledger.report(scope)
        #expect(report.missingPeers.count == 3 - count)
        #expect(report.grossMovement == 150)
        #expect(report.balances.difference == 0)
        #expect(report.netSavings == (count == 3 ? 452 : nil))
        #expect(report.cashChange == (count == 3 ? 452 : 350))
        #expect(report.flow.netSpending == (count == 1 ? 0 : 50))
        #expect(ledger.events.allSatisfy { $0.balances })
        #expect(ledger.sourceIndex.count == snapshot.transactions.count)
        snapshot.transactions.reverse()
        #expect(ledger.events == EconomicLedger(snapshot: snapshot, overlay: overlay).events)
        if count == 3 {
            let jan = ledger.report(.init(currency: "USD", through: day(31)))
            let feb = ledger.report(.init(currency: "USD", through: day(59), interval: DateInterval(start: day(32), end: day(60))))
            #expect(jan.netSavings == 440)
            #expect(jan.inTransit == 100)
            #expect(feb.inTransit == 0)
            #expect(feb.netSavings == 12)
            #expect(feb.flow.netSpending == -10)
            #expect(report.balances.closing == 552)
            overlay.categoryAliases["paycheck"] = "Work"
            #expect(EconomicLedger(snapshot: snapshot, overlay: overlay).report(scope).flow.netIncome == 502)
        }
    }
}

@Test func cardCreditAloneCannotPairAndUnknownMoneyIsVisible() {
    var (snapshot, overlay) = example(2)
    snapshot.transactions = [
        .init(id: "a", accountID: "bank", date: day(4), merchant: "Unknown", amount: -10, category: ""),
        .init(id: "b", accountID: "card", date: day(4), merchant: "Refund", amount: 10, category: "Groceries")
    ]
    let ledger = EconomicLedger(snapshot: snapshot, overlay: overlay)
    #expect(ledger.events.count == 2)
    let scope = ReportScope(currency: "usd", through: day(59))
    #expect(ledger.report(scope).unresolved.count == 1)
    let flow = ledger.report(scope).flow
    #expect(flow.netSpending == -10)
    #expect(flow.diagramBranches.sources == [.refunds])
    #expect(flow.diagramBranches.uses == [.saved])
    let key = TransactionKey(snapshot.transactions[0])
    overlay.splits[key] = [.init(category: "Transfer", amount: -9), .init(category: "Fees", amount: -1)]
    let split = EconomicLedger(snapshot: snapshot, overlay: overlay)
    #expect(split.sourceIndex[key]?.count == 2)
    #expect(split.report(scope).flow.netSpending == -9)
}

@Test func splitLoanPrincipalPairsOnceAndInterestRemainsSpending() {
    var (source, overlay) = example(2)
    source.accounts[1].kind = .loan
    source.transactions = [
        .init(id: "p", accountID: "bank", date: day(12), merchant: "Loan payment", amount: -25, category: "Loan Payment"),
        .init(id: "q", accountID: "card", date: day(12), merchant: "Principal payment", amount: 20, category: "Transfer")
    ]
    overlay.splits[TransactionKey(source.transactions[0])] = [.init(category: "Transfer", amount: -20), .init(category: "Interest", amount: -5)]
    let ledger = EconomicLedger(snapshot: source, overlay: overlay)
    let report = ledger.report(.init(currency: "USD", through: day(59)))
    #expect(report.flow.netSpending == 5)
    #expect(report.grossMovement == 20)
    #expect(report.routes.first?.kind == .debtPrincipal)
    #expect(report.missingPeers.isEmpty)
    #expect(report.cashChange == -25)
    #expect(ledger.events.allSatisfy { $0.balances })
}

@Test func selectionOrderAndConflictingClosesCannotChangeTheWinner() {
    let (ledger, _) = example()
    let files = ledger.accounts.map { account in
        StatementEvidence(digest: account.id, snapshot: LedgerSnapshot(accounts: [account],
            transactions: ledger.transactions.filter { $0.accountID == account.id },
            balances: ledger.balances.filter { $0.accountID == account.id }))
    }
    func plan(_ docs: [StatementEvidence]) -> StatementPlan {
        StatementPlan(docs, stored: LedgerSnapshot(), suffixes: [:], known: [])
    }
    let first = plan(files)
    #expect(first.accepted.count == 3)
    #expect(first.accepted.map(\.digest) == plan(files.reversed()).accepted.map(\.digest))
    #expect(plan(files + files).unchanged == 3)
    var bad = files[0].snapshot
    let initial = bad.balances[0]
    bad.balances[0] = .init(accountID: initial.accountID, date: initial.date, amount: initial.amount + 10)
    let conflict = plan(files + [.init(digest: "conflict", snapshot: bad)])
    #expect(conflict.deferred.count == 2)
    #expect(conflict.accepted.count == 2)
}

@Test func movingMoneyInCirclesDoesNotCreateSavings() {
    var (source, overlay) = example()
    source.transactions = []
    for index in 0..<100 {
        let amount: Decimal = index.isMultiple(of: 2) ? 100 : -100
        for (id, number) in [("savings", amount), ("bank", -amount)] {
            source.transactions.append(.init(id: "\(index)", accountID: id, date: day(index + 1), merchant: "Transfer",
                amount: number, category: "Transfer"))
        }
        let out = TransactionKey(accountID: amount > 0 ? "bank" : "savings", transactionID: "\(index)")
        let into = TransactionKey(accountID: amount < 0 ? "bank" : "savings", transactionID: "\(index)")
        overlay.linkedTransfers.insert(.init(outflow: out, inflow: into))
    }
    let ledger = EconomicLedger(snapshot: source, overlay: overlay)
    let report = ledger.report(.init(currency: "USD", through: day(101)))
    #expect(report.flow.netIncome == 0)
    #expect(report.flow.netSpending == 0)
    #expect(report.grossMovement == 10000)
    #expect(report.cashChange == 0)
    #expect(report.inTransit == 0)
}

@Test func maskedStatementRequiresContinuityBeforeReusingManualAccount() {
    let date = day(31)
    let account = FinancialAccount(id: "manual", name: "My account", institution: "Example Bank",
                                   kind: .checking, currency: "USD", balance: 10, asOf: date)
    let statement = FinancialAccount(id: "csv:masked", name: "Checking", institution: account.institution,
                                     kind: .checking, currency: "USD", balance: 16, asOf: day(59))
    let interval = StatementInterval(accountID: statement.id, firstDay: day(32), lastDay: day(59))
    var file = StatementEvidence(digest: "repeated", snapshot: .init(accounts: [statement]),
                                 intervals: [interval], suffixes: [statement.id: "1234"])
    func plan() -> StatementPlan {
        StatementPlan([file], stored: .init(accounts: [account]), suffixes: [account.id: "1234"], known: [])
    }
    #expect(plan().accepted.isEmpty)
    file.snapshot.balances.append(.init(accountID: statement.id, date: date, amount: 10))
    file.snapshot.transactions = [.init(id: "tx", accountID: statement.id, date: day(37), merchant: "Interest earned", amount: 6, category: "Interest")]
    let result = plan().accepted.first
    #expect(result?.snapshot.accounts.first?.name == account.name)
    #expect(result?.snapshot.transactions.first?.accountID == account.id)
    #expect(result?.intervals.first?.accountID == account.id)
}

@Test func verifiedQuietMonthAndMissingMonthHaveDifferentResults() {
    var (snapshot, overlay) = example(1)
    snapshot.transactions = []
    let end = day(59).addingTimeInterval(86399)
    let verified = LedgerAnalytics(journal: EconomicLedger(snapshot: snapshot, overlay: overlay), currency: "USD")
    #expect(verified.history(ending: end, months: 1).first?.spending == 0)
    overlay.evidence.intervals.removeAll()
    let unknown = LedgerAnalytics(journal: EconomicLedger(snapshot: snapshot, overlay: overlay), currency: "USD")
    #expect(unknown.history(ending: end, months: 1).first?.spending == nil)
}

@Test func exactPrintedLoanAllocationNeedsNoManualSplit() {
    var (source, _) = example(1)
    source.transactions = [.init(id: "p", accountID: "bank", date: day(12),
        merchant: "Loan payment principal: 18.50 interest: 5.50 fee: 1.00", amount: -25, category: "Loan Payment")]
    let scope = ReportScope(currency: "USD", through: day(59))
    let ledger = EconomicLedger(snapshot: source)
    #expect(ledger.report(scope).flow.netSpending == 6.5)
    #expect(ledger.report(scope).grossMovement == 18.5)
    #expect(ledger.events.count == 3)
    source.transactions[0].amount = -26
    let unverified = EconomicLedger(snapshot: source).report(scope)
    #expect(unverified.unresolved.count == 1)
    #expect(unverified.flow.netSpending == 0)
}

@Test func offsettingStatementErrorsNeverCertifyAnAccount() {
    var (snapshot, overlay) = example(1)
    snapshot.transactions = []
    snapshot.accounts[0].balance = 80
    snapshot.balances[1] = .init(accountID: "bank", date: day(31), amount: 81)
    overlay.evidence.intervals = [.init(accountID: "bank", firstDay: day(1), lastDay: day(59))]
    let report = EconomicLedger(snapshot: snapshot, overlay: overlay).report(.init(currency: "USD", through: day(59)))
    #expect(report.balances.difference == 0)
    #expect(report.balances.mismatchCount == 1)
    #expect(report.balances.accounts[0].imbalances.map(\.difference) == [1, -1])
    #expect(report.netSavings == nil)
}

@Test func aPaymentCannotSwallowAnEqualPurchaseOrClaimAnInvalidatedPeer() {
    var (snapshot, overlay) = example(2)
    let debit = LedgerTransaction(id: "debit", accountID: "bank", date: day(2), merchant: "Bakery", amount: -5, category: "Dining")
    let payment = LedgerTransaction(id: "payment", accountID: "card", date: day(2), merchant: "Payment thank you", amount: 5,
                                    category: "Credit Card Payment")
    snapshot.transactions = [debit, payment]
    let scope = ReportScope(currency: "USD", through: day(59))
    let report = EconomicLedger(snapshot: snapshot, overlay: overlay).report(scope)
    #expect(report.flow.netSpending == 5)
    #expect(report.missingPeers.map(\.id) == ["payment"])
    overlay.linkedTransfers.insert(.init(outflow: .init(accountID: "bank", transactionID: "removed"), inflow: TransactionKey(payment)))
    snapshot.transactions[0].category = "Transfer"
    let revised = EconomicLedger(snapshot: snapshot, overlay: overlay).report(scope)
    #expect(revised.unresolved.map(\.id) == ["payment"])
}

@Test func noAccountsAndRowsOutsideTheReconciledPeriodCannotProveSavings() {
    let scope = ReportScope(currency: "USD", through: day(59))
    #expect(EconomicLedger(snapshot: .init()).report(scope).netSavings == nil)
    var (snapshot, overlay) = example()
    snapshot.transactions.append(.init(id: "extra", accountID: "bank", date: day(0), merchant: "Bakery", amount: -2, category: "Dining"))
    overlay.evidence.intervals.append(.init(accountID: "bank", firstDay: day(0), lastDay: day(0)))
    let report = EconomicLedger(snapshot: snapshot, overlay: overlay).report(scope)
    #expect(report.balances.outside.count == 1)
    #expect(report.netSavings == nil)
}

@Test func coverageGapsAreInclusiveAndOwnershipChangesRebuildBothSides() {
    var (snapshot, overlay) = example()
    let scope = ReportScope(currency: "USD", through: day(59), calendar: calendar)
    overlay.evidence.intervals.removeAll { $0.accountID == "bank" }
    overlay.evidence.intervals += [.init(accountID: "bank", firstDay: day(1), lastDay: day(8)),
                                   .init(accountID: "bank", firstDay: day(10), lastDay: day(57))]
    overlay.evidence.ownership["card"] = .external
    let report = EconomicLedger(snapshot: snapshot, overlay: overlay).report(scope)
    #expect(report.gaps == [.init(accountID: "bank", firstDay: day(9), lastDay: day(9)),
                             .init(accountID: "bank", firstDay: day(58), lastDay: day(59))])
    #expect(report.flow.netSpending == 0)
    #expect(report.missingPeers.count == 1)
    #expect(report.invalidCount == 0)
    overlay.evidence.ownership["card"] = .owned
    #expect(EconomicLedger(snapshot: snapshot, overlay: overlay).report(scope).flow.netSpending == 50)
}

@Test func threeWayConflictsDeferEveryAffectedFileAndIsolateBadReferences() {
    let ledger = example(1).0
    let first = StatementEvidence(digest: "a", snapshot: ledger)
    let same = StatementEvidence(digest: "b", snapshot: ledger)
    var different = ledger
    different.accounts[0].balance += 1
    let conflict = StatementEvidence(digest: "c", snapshot: different)
    for files in [[first, same, conflict], [conflict, same, first], [same, conflict, first]] {
        let plan = StatementPlan(files, stored: .init(), suffixes: [:], known: [])
        #expect(plan.accepted.isEmpty)
        #expect(plan.deferred.count == 3)
    }
    different.transactions.append(.init(id: "orphan", accountID: "absent", date: day(1), merchant: "Store", amount: -100, category: "Other"))
    let bad = StatementEvidence(digest: "bad", snapshot: different)
    let plan = StatementPlan([bad, first], stored: .init(), suffixes: [:], known: [])
    #expect(plan.accepted.map(\.digest) == ["a"])
    #expect(plan.deferred.map(\.digest) == ["bad"])
}

@Test func denseTransferWindowsNeverManufactureUniquePairs() {
    var source = example().0
    source.transactions.removeAll()
    for i in 0..<500 {
        for (id, value): (String, Decimal) in [("bank", -10), ("savings", 10)] {
            source.transactions.append(.init(id: String(i), accountID: id, date: day(12), merchant: "Transfer", amount: value, category: "Transfer"))
        }
    }
    source.transactions.append(.init(id: "later", accountID: "bank", date: day(32), merchant: "Transfer", amount: -10, category: "Transfer"))
    source.transactions.append(.init(id: "later", accountID: "savings", date: day(32), merchant: "Transfer", amount: 10, category: "Transfer"))
    let matches = TransferMatcher.matches(source.transactions, accounts: source.accounts)
    #expect(matches.filter(\.isClear).map(\.pair.outflow.transactionID) == ["later"])
    #expect(matches == TransferMatcher.matches(source.transactions.reversed(), accounts: source.accounts))
}

@Test func staleLinksAndSplitNameCollisionsCannotEraseSourceAmounts() {
    var (source, edits) = example()
    var debit = LedgerTransaction(id: "x", accountID: "bank", date: day(3), merchant: "Cafe", amount: -15, category: "Dining")
    var credit = LedgerTransaction(id: "y", accountID: "card", date: day(3), merchant: "Refund", amount: 8, category: "Dining")
    debit.transferPeer = TransactionKey(credit)
    credit.transferPeer = TransactionKey(debit)
    source.transactions = [debit, credit]
    let untrusted = EconomicLedger(snapshot: source)
    #expect(untrusted.events.allSatisfy { $0.balances && $0.resolution != .paired })
    source.transactions.append(.init(id: "x#split-1", accountID: "bank", date: day(5), merchant: "Book", amount: -5, category: "Books"))
    edits.splits[TransactionKey(debit)] = [.init(category: "Dining", amount: -7), .init(category: "Groceries", amount: -8)]
    let journal = EconomicLedger(snapshot: source, overlay: edits)
    #expect(journal.invalidSources == [TransactionKey(debit)])
    #expect(journal.sourceIndex.count == 3)
    #expect(journal.report(.init(currency: "USD", through: day(59))).flow.netActivity == -12)
}

@Test func importedPayLabelsReconcileAcrossAllMonths() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let start = try #require(cal.date(from: DateComponents(year: 2026, month: 1, day: 1)))
    let nextYear = try #require(cal.date(byAdding: .year, value: 1, to: start))
    let account = FinancialAccount(id: "cash", name: "Checking", institution: "Fixture", kind: .checking,
                                   currency: "USD", balance: 0, asOf: start)
    var rows = [LedgerTransaction]()
    var expected = Decimal.zero
    for index in 0..<12 {
        let first = try #require(cal.date(byAdding: .month, value: index, to: start))
        let middle = try #require(cal.date(byAdding: .day, value: 14, to: first))
        let next = try #require(cal.date(byAdding: .month, value: 1, to: first))
        let amount = Decimal(10001 + index) / 100
        func add(_ id: String, _ date: Date, _ category: String, _ value: Decimal, pending: Bool = false) {
            rows.append(.init(id: "\(index)-\(id)", accountID: account.id, date: date, merchant: "Fixture",
                              amount: value, category: category, isPending: pending))
        }
        add("early", middle, " WAGES ", amount)
        add("late", next.previousLedgerInstant, "Paychecks", amount)
        add("correction", next.previousLedgerInstant, "Salary", -Decimal(1) / 100)
        add("transfer", middle, "Transfer", amount)
        add("refund", middle, "Dining", amount)
        add("pending", middle, "Payroll", amount, pending: true)
        expected += 2 * amount - Decimal(1) / 100
    }
    let journal = EconomicLedger(snapshot: .init(accounts: [account], transactions: rows), calendar: cal)
    let analytics = LedgerAnalytics(journal: journal, currency: "USD", calendar: cal)
    var total = Decimal.zero
    for index in 0..<12 {
        let first = try #require(cal.date(byAdding: .month, value: index, to: start))
        let flow = analytics.cashFlow(containing: first)
        #expect(flow.netIncome == Decimal(20001 + index * 2) / 100)
        #expect(flow.transactions.filter(CashTotals.isIncome).count == 3)
        #expect(analytics.month(containing: first).income == flow.netIncome)
        total += flow.netIncome
    }
    #expect(total == expected)
    #expect(journal.report(.init(currency: "USD", through: nextYear.previousLedgerInstant, calendar: cal)).flow.netIncome == total)
    #expect(!SpendingCategory.isDeclaredIncome("Wage advance fee"))
}
