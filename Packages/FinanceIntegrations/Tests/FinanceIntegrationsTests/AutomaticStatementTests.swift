import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

@Test func automaticIntakeRequiresIdentityAndArithmetic() async throws {
    let source = """
    Institution,Example Bank
    Checking account statement
    Account ending in 0101
    Currency,USD
    Statement period: 2025-01-01 to 2025-01-31
    Opening balance,80.00
    Closing balance as of 2025-01-31,480.00
    Date,Description,Amount
    2025-01-02,Payroll,500.00
    2025-01-31,Transfer to savings,-100.00
    """
    func read(_ input: String) async throws -> StatementEvidence {
        try await AutomaticStatement.read(data: Data(input.utf8), filename: "unnamed.csv")
    }
    let result = try await read(source)
    #expect(result.snapshot.accounts.first?.kind == .checking)
    #expect(result.snapshot.balances.count == 2)
    #expect(result.intervals.count == 1)
    #expect(result.snapshot.transactions.count == 2)
    await #expect(throws: AutomaticStatement.Issue.verification) { try await read(source.replacingOccurrences(of: "480", with: "490")) }
    await #expect(throws: AutomaticStatement.Issue.identity) { try await read(source.replacingOccurrences(of: "0101", with: "")) }
}

@Test func automaticOFXRejectsDuplicateIDsBadCurrencyAndRowsAfterClose() async throws {
    let row = "<STMTTRN><TRNTYPE>DEBIT</TRNTYPE><DTPOSTED>20250115120000</DTPOSTED><TRNAMT>-9.00</TRNAMT><FITID>7</FITID><NAME>Test</NAME></STMTTRN>"
    func read(_ entries: String, currency: String = "USD") async throws -> StatementEvidence {
        let input = """
        <OFX><STMTRS><CURDEF>\(currency)</CURDEF><BANKACCTFROM><BANKID>Example</BANKID><ACCTID>0011</ACCTID><ACCTTYPE>CHECKING</ACCTTYPE></BANKACCTFROM>
        <BANKTRANLIST><DTSTART>20250101120000</DTSTART><DTEND>20250131120000</DTEND>\(entries)</BANKTRANLIST>
        <LEDGERBAL><BALAMT>12</BALAMT><DTASOF>20250131120000</DTASOF></LEDGERBAL></STMTRS></OFX>
        """
        return try await AutomaticStatement.read(data: Data(input.utf8), filename: "document.qfx")
    }
    #expect(try await read(row).snapshot.transactions.count == 1)
    await #expect(throws: AutomaticStatement.Issue.verification) { try await read(row + row) }
    await #expect(throws: AutomaticStatement.Issue.identity) { try await read(row, currency: "U1D") }
    await #expect(throws: AutomaticStatement.Issue.verification) { try await read(row.replacingOccurrences(of: "20250115", with: "20250201")) }
}

@Test func cardTableRereadKeepsTypeDirectedCreditsAndChecksTheExactGap() async throws {
    let input = """
    Institution,Example Bank
    Credit card statement
    Account ending in 1234
    Currency,USD
    Statement period: 2025-01-01 to 2025-01-31
    Opening balance,-20.00
    Closing balance as of 2025-01-31,-32.00
    Date,Description,Amount,Type
    2025-01-15,Cafe,22.00,
    2025-01-16,Store,10.00,Refund
    """
    let data = Data(input.utf8)
    let initial = try await CardStatementImporter.preview(data: data, filename: "card.csv")
    #expect(!initial.canImport)
    #expect(initial.suggestedConvention(for: .credit, reading: .signedLedger) == .chargesPositive)
    let changed = Data(input.replacingOccurrences(of: "Cafe", with: "Bakery").utf8)
    let different = try await CardStatementImporter.preview(data: changed, filename: "card.csv", convention: .chargesPositive)
    #expect(different.reconcilesPrintedBalances)
    #expect(!initial.hasSameSignEvidence(as: different))
    let accepted = try await AutomaticStatement.read(data: data, filename: "card.csv")
    #expect(accepted.snapshot.transactions.map(\.amount) == [-22, 10])
    let gap = Data(input.replacingOccurrences(of: "-32.00", with: "-32.01").utf8)
    await #expect(throws: AutomaticStatement.Issue.verification) {
        try await AutomaticStatement.read(data: gap, filename: "card.csv")
    }
}

@Test func mismatchesCanBeCorrectedWithoutBypassingAccountOrPeriodChecks() async throws {
    let source = """
    Institution,Example Bank
    Checking account statement
    Account ending in 0101
    Currency,USD
    Statement period: 2025-01-01 to 2025-01-31
    Opening balance,100.00
    Closing balance as of 2025-01-31,90.01
    Date,Description,Amount
    2025-01-02,Cafe,10.00
    """
    let data = Data(source.utf8)
    guard case .review(var draft, .verification) = try await AutomaticStatement.intake(data: data, filename: "review.csv") else {
        Issue.record("A readable mismatch should be available to correct.")
        return
    }
    let end = try #require(draft.end)
    let cents = Decimal(1) / 100
    var target = CardStatementImporter.account(name: "Test", institution: "Example Bank", kind: .checking, currency: "USD",
                                               closingBalance: 90 + cents, asOf: end)
    #expect(draft.difference == -20 + cents)
    #expect(throws: ProviderError.self) { try draft.resolved(account: target) }
    draft.rows[0].amount = -10
    #expect(draft.difference == cents)
    draft.rows.append(.init(date: end, merchant: "Interest", amount: cents, category: "Income"))
    #expect(draft.difference == 0)
    let posted = try draft.resolved(account: target)
    #expect(posted.snapshot.transactions.map(\.amount) == [-10, cents])
    #expect(posted.digest == AutomaticStatement.identity(of: data))
    #expect(posted.intervals.count == 1)
    #expect(posted.suffixes[target.id] == "0101")
    target.currency = "EUR"
    #expect(throws: ProviderError.self) { try draft.resolved(account: target) }
    target.currency = "USD"
    target.balance = 90
    #expect(throws: ProviderError.self) { try draft.resolved(account: target) }
    target.balance = 90 + cents
    draft.rows[0].date = end.addingTimeInterval(86_400)
    #expect(throws: ProviderError.self) { try draft.resolved(account: target) }
    let invalid = Data((source + "\n2025-01-30,Missing,?").utf8)
    let partial = try await CardStatementImporter.preview(data: invalid, filename: "partial.csv")
    #expect(!partial.canDraft)
}

private func cardExport(_ rows: String, previous: String = "20.00", next: String = "20.00") -> Data {
    Data("""
    Institution,Example Bank
    Credit card statement
    Account ending in 1234
    Currency,USD
    Statement period: 2023-12-16 to 2024-01-15
    Previous balance,\(previous)
    New balance,\(next)
    \(rows)
    """.utf8)
}

@Test func printedCycleUsesPostedDatesAndUnsignedDebtRatherThanSaleDayOrCurrentYear() async throws {
    let data = cardExport("""
    Transaction Date,Post Date,Description,Amount
    12/14,12/16,Store,10.00
    12/31,01/02,Cafe,2.00
    """, next: "32.00")
    let result = try await AutomaticStatement.read(data: data, filename: "card.csv")
    #expect(result.snapshot.accounts.first?.balance == -32)
    #expect(result.snapshot.transactions.map(\.amount) == [-10, -2])
    #expect(result.snapshot.transactions.map { ImportValue.dayString($0.date) } == ["2023-12-16", "2024-01-02"])
    #expect(result.intervals.first?.firstDay == ImportValue.day("2023-12-16"))
    let credit = cardExport("Date,Description,Amount\n2024-01-02,Payment received,25.00", next: "5.00 CR")
    let paid = try await AutomaticStatement.read(data: credit, filename: "card.csv")
    #expect(paid.snapshot.accounts.first?.balance == 5)
}

@Test func offsettingPurchasesAndPaymentsCannotHideReversedSigns() async throws {
    for amount in [50, -50] {
        let item = cardExport("Date,Description,Amount\n2024-01-02,Cafe,\(amount)\n2024-01-04,Payment thank you,\(-amount)")
        let read = try await AutomaticStatement.read(data: item, filename: "card.csv")
        #expect(read.snapshot.transactions.map(\.amount) == [-50, 50])
        #expect(read.snapshot.transactions.last?.category == "Credit Card Payment")
    }
    let unknown = cardExport("Date,Description,Amount\n2024-01-02,Cafe,50\n2024-01-04,Store,-50")
    guard case .review(let draft, .verification) = try await AutomaticStatement.intake(data: unknown, filename: "card.csv") else {
        Issue.record("Two equally plausible conventions need review.")
        return
    }
    #expect(draft.rows.count == 2)
    let fixed = cardExport("Date,Description,Debit,Credit\n2024-01-02,Cafe,50,\n2024-01-04,Store,,50")
    #expect(try await AutomaticStatement.read(data: fixed, filename: "card.csv").snapshot.transactions.map(\.amount) == [-50, 50])
}

@Test func conflictingCardSummariesAreNotSilentlyDropped() async throws {
    let data = cardExport("Closing balance,10.00\nDate,Description,Amount\n2024-01-12,Store,-10.00")
    let preview = try await CardStatementImporter.preview(data: data, filename: "conflict.csv")
    #expect(!preview.canImport)
    #expect(!preview.reconcilesPrintedBalances)
}

@Test func balancedSubcentRowsStayEditableAndCannotBePostedUnchanged() async throws {
    let csv = """
    Institution,Example Bank
    Checking account statement
    Account ending in 1234
    Currency,USD
    Statement period: 2025-01-01 to 2025-01-31
    Opening balance,20.00
    Closing balance as of 2025-01-31,20.00
    Date,Description,Amount
    2025-01-02,Fixture one,-0.005
    2025-01-03,Fixture two,0.005
    """
    let bytes = Data(csv.utf8)
    guard case .review(var draft, .verification) = try await AutomaticStatement.intake(data: bytes, filename: "amount.csv") else {
        Issue.record("Sub-cent charges must go to review even when the net change is zero.")
        return
    }
    #expect(draft.rows.map(\.amount) == [Decimal(-5) / 1000, Decimal(5) / 1000])
    let end = try #require(draft.end)
    let target = CardStatementImporter.account(name: "Test", institution: "Example Bank", kind: .checking,
                                                currency: "USD", closingBalance: 20, asOf: end)
    #expect(throws: ProviderError.self) { try draft.resolved(account: target) }
    draft.rows[0].amount = Decimal(-1) / 100
    draft.rows[1].amount = Decimal(1) / 100
    #expect(try draft.resolved(account: target).snapshot.transactions.map(\.amount) == [Decimal(-1) / 100, Decimal(1) / 100])
    let precise = try await AutomaticStatement.read(data: Data(csv.replacingOccurrences(of: "USD", with: "KWD").utf8),
                                                    filename: "amount.csv")
    #expect(precise.snapshot.transactions.map(\.amount) == [Decimal(-5) / 1000, Decimal(5) / 1000])
}

@Test func ofxFractionalCentIsPreservedForReviewWithoutPartialPosting() async throws {
    let bytes = Data("""
        <OFX><STMTRS><CURDEF>USD</CURDEF><BANKACCTFROM><BANKID>Fixture</BANKID><ACCTID>0011</ACCTID><ACCTTYPE>CHECKING</ACCTTYPE></BANKACCTFROM>
        <BANKTRANLIST><STMTTRN><TRNTYPE>DEBIT</TRNTYPE><DTPOSTED>20250115120000</DTPOSTED><TRNAMT>-1.005</TRNAMT><FITID>7</FITID><NAME>Test</NAME></STMTTRN></BANKTRANLIST>
        <LEDGERBAL><BALAMT>10</BALAMT><DTASOF>20250131120000</DTASOF></LEDGERBAL></STMTRS></OFX>
        """.utf8)
    #expect(throws: ProviderError.self) { try OFXImportProvider(data: bytes) }
    guard case .review(let draft, .verification) = try await AutomaticStatement.intake(data: bytes, filename: "amount.ofx") else {
        Issue.record("A recoverable OFX amount should remain editable.")
        return
    }
    #expect(draft.rows.first?.amount == Decimal(string: "-1.005"))
    #expect(draft.closing == 10)
}

@Test func checkingPaymentKeepsSignedDebitAndBalancesBorrowPostingDecimalMark() async throws {
    let text = """
    Institution;Example Bank
    Checking account statement
    Account ending in 0101
    Currency;EUR
    Statement period: 2025-01-01 to 2025-01-31
    Opening balance;1.234
    Closing balance as of 2025-01-31;1.233,99
    Date;Description;Amount;Type
    2025-01-02;Water bill;-0,01;Payment
    """
    let result = try await ImportValue.$region.withValue(Locale(identifier: "en_US")) {
        try await AutomaticStatement.read(data: Data(text.utf8), filename: "account.csv")
    }
    #expect(result.snapshot.balances.last?.amount == 1234)
    #expect(result.snapshot.accounts.first?.balance == Decimal(string: "1233.99"))
    let row = try #require(result.snapshot.transactions.first)
    #expect(row.amount == Decimal(string: "-0.01"))
    #expect(!SpendingCategory.isTransfer(row.category))
}
