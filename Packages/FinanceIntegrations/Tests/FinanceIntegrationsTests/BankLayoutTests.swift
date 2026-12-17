import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

// The column layouts the large US banks use for CSV downloads, filled with fictional rows.
// Each bank changes these from time to time; a layout here records what the reader must keep accepting.

private func read(_ text: String, convention: CardAmountConvention = .signedLedger,
                  kind: AccountKind? = nil) async throws -> CardStatementPreview {
    try await CardStatementImporter.preview(data: Data(text.utf8), filename: "download.csv", convention: convention,
                                            statementEnd: ImportValue.day("2026-11-30")!, accountKind: kind)
}

private func amounts(_ preview: CardStatementPreview) -> [Decimal] { preview.rows.map(\.amount) }
private func money(_ text: String) -> Decimal { Decimal(string: text)! }

@Test func aCheckingDownloadWithTypeAndBalanceColumnsAndTrailingCommas() async throws {
    let p = try await read("""
    Details,Posting Date,Description,Amount,Type,Balance,Check or Slip #
    DEBIT,11/20/2026,"NORTH BOOKS 11/19",-24.50,DEBIT_CARD,5175.50,,
    CREDIT,11/15/2026,"HARBOR PAYROLL PPD ID: 123",3200.00,ACH_CREDIT,5200.00,,
    DEBIT,11/03/2026,"ONLINE TRANSFER TO SAV ...4411",-500.00,ACCT_XFER,2000.00,,
    CHECK,11/02/2026,"CHECK 1042",-125.00,CHECK_PAID,2500.00,1042,
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-24.50"), 3200, -500, -125])
    #expect(p.rows.first?.merchant == "NORTH BOOKS 11/19")
}

@Test func aCardDownloadWithSaleAndPaymentTypes() async throws {
    let p = try await read("""
    Transaction Date,Post Date,Description,Category,Type,Amount,Memo
    11/18/2026,11/19/2026,JUNIPER CAFE,Food & Drink,Sale,-8.25,
    11/12/2026,11/12/2026,Payment Thank You-Mobile,,Payment,150.00,
    11/10/2026,11/11/2026,NORTH BOOKS,Shopping,Return,5.00,
    11/09/2026,11/10/2026,ANNUAL MEMBERSHIP FEE,Fees & Adjustments,Fee,-95.00,
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 150, 5, -95])
    #expect(p.rows[0].date == ImportValue.day("2026-11-18"))
    #expect(p.rows[1].category == "Credit Card Payment")
}

@Test func aCheckingDownloadWithASummaryBlockAndABeginningBalanceRow() async throws {
    let p = try await read("""
    Description,,Summary Amt.
    Beginning balance as of 11/01/2026,,"4,200.00"
    Total credits,,"3,200.00"
    Total debits,,"-2,224.00"
    Ending balance as of 11/30/2026,,"5,176.00"

    Date,Description,Amount,Running Bal.
    11/01/2026,Beginning balance as of 11/01/2026,,"4,200.00"
    11/03/2026,"HARBOR PAYROLL DES:DIRECT DEP ID:99",\"3,200.00\","7,400.00"
    11/05/2026,"NORTH PROPERTY DES:RENT",\"-1,850.00\","5,550.00"
    11/20/2026,"CHECKCARD 1119 JUNIPER CAFE",-374.00,"5,176.00"
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [3200, -1850, -374])
    #expect(p.detectedOpeningBalance == 4200)
    #expect(p.detectedBalance == 5176)
    #expect(p.detectedStatementEnd == ImportValue.day("2026-11-30"))
}

@Test func aCardDownloadWithReferenceNumbersAndAddresses() async throws {
    let p = try await read("""
    Posted Date,Reference Number,Payee,Address,Amount
    11/18/2026,24692166322100784512345,"JUNIPER CAFE","SEATTLE       WA ",-8.25
    11/12/2026,74692166316000012345678,"PAYMENT - THANK YOU","",150.00
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 150])
    #expect(p.rows[0].sourceID == "24692166322100784512345")
}

@Test func aDownloadWithNoHeaderRow() async throws {
    let p = try await read("""
    "11/20/2026","-24.50","*","","PURCHASE AUTHORIZED ON 11/19 NORTH BOOKS SEATTLE WA CARD 4411"
    "11/15/2026","3200.00","*","","HARBOR PAYROLL DIRECT DEP"
    "11/02/2026","-125.00","*","1042","CHECK # 1042"
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-24.50"), 3200, -125])
    #expect(p.rows[0].merchant.hasPrefix("PURCHASE AUTHORIZED"))
    #expect(p.rows[2].merchant == "CHECK # 1042")
    #expect(p.notices.contains { $0.contains("no column headers") })
}

@Test func aHeaderlessDownloadWithTwoMoneyColumnsIsNotGuessed() async throws {
    let p = try await read("""
    11/20/2026,-24.50,5175.50,NORTH BOOKS
    11/15/2026,3200.00,5200.00,HARBOR PAYROLL
    """)
    #expect(p.rows.isEmpty)
    #expect(p.issues.contains { $0.contains("column headers") })
}

@Test func aCardDownloadWithSeparateDebitAndCreditColumnsAndAStatusColumn() async throws {
    let p = try await read("""
    Status,Date,Description,Debit,Credit,Member Name
    Cleared,11/18/2026,"JUNIPER CAFE SEATTLE WA",8.25,,ALEX RIVERA
    Cleared,11/12/2026,"ONLINE PAYMENT, THANK YOU",,-150.00,ALEX RIVERA
    Cleared,11/10/2026,"NORTH BOOKS",,-5.00,ALEX RIVERA
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 150, 5])
}

@Test func aCardDownloadWithCardNumberAndDebitCreditColumns() async throws {
    let p = try await read("""
    Transaction Date,Posted Date,Card No.,Description,Category,Debit,Credit
    2026-11-18,2026-11-19,4411,JUNIPER CAFE,Dining,8.25,
    2026-11-12,2026-11-12,4411,CAPITAL PAYMENT,Payment/Credit,,150.00
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 150])
}

@Test func aBankDownloadWithUnsignedAmountsAndADebitOrCreditTypeColumn() async throws {
    let p = try await read("""
    Account Number,Transaction Description,Transaction Date,Transaction Type,Transaction Amount,Balance
    4411,Withdrawal to NORTH PROPERTY,11/05/26,Debit,1850.00,5550.00
    4411,Deposit from HARBOR PAYROLL,11/03/26,Credit,3200.00,7400.00
    4411,Monthly Interest Paid,11/30/26,Credit,1.12,5551.12
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [-1850, 3200, money("1.12")])
    #expect(p.rows[0].date == ImportValue.day("2026-11-05"))
}

@Test func aCardDownloadWhereChargesArePositive() async throws {
    let p = try await read("""
    Date,Description,Card Member,Account #,Amount
    11/18/2026,JUNIPER CAFE        SEATTLE             WA,ALEX RIVERA,-41001,8.25
    11/12/2026,ONLINE PAYMENT - THANK YOU,ALEX RIVERA,-41001,-150.00
    """, convention: .chargesPositive)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 150])
}

@Test func aCardDownloadWithAbbreviatedDateHeaders() async throws {
    let p = try await read("""
    Trans. Date,Post Date,Description,Amount,Category
    11/18/2026,11/18/2026,"JUNIPER CAFE SEATTLE WA",8.25,"Restaurants"
    11/12/2026,11/12/2026,"INTERNET PAYMENT - THANK YOU",-150.00,"Payments and Credits"
    """, convention: .chargesPositive)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 150])
}

@Test func aCardDownloadWithMerchantAndDescriptionAndACurrencyInTheHeader() async throws {
    let p = try await read("""
    Transaction Date,Clearing Date,Description,Merchant,Category,Type,Amount (USD),Purchased By
    11/18/2026,11/19/2026,"JUNIPER CAFE 12 PINE ST SEATTLE 98101 WA USA","Juniper Cafe","Restaurants","Purchase","8.25","Alex Rivera"
    11/12/2026,11/12/2026,"ACH DEPOSIT INTERNET TRANSFER FROM ACCOUNT ENDING IN 4411","Ach Deposit Internet Transfer From Account Ending In 4411","Payment","Payment","-150.00","Alex Rivera"
    """, convention: .chargesPositive)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 150])
    #expect(p.rows[0].merchant == "Juniper Cafe")
}

@Test func aBankDownloadWithCurrencySymbolsAndWithdrawalAndDepositColumns() async throws {
    let p = try await read("""
    "Date","Status","Type","CheckNumber","Description","Withdrawal","Deposit","RunningBalance"
    "11/20/2026","Posted","VISA","","JUNIPER CAFE","$8.25","","$5,176.00"
    "11/15/2026","Posted","ACH","","HARBOR PAYROLL","","$3,200.00","$5,184.25"
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 3200])
}

@Test func aBankDownloadWithADebitOrCreditWordColumnBesideTheName() async throws {
    let p = try await read("""
    "Date","Transaction","Name","Memo","Amount"
    "2026-11-20","DEBIT","DEBIT PURCHASE -VISA JUNIPER CAFE","Download from usbank.com.","-8.2500"
    "2026-11-15","CREDIT","ELECTRONIC DEPOSIT HARBOR PAYROLL","Download from usbank.com.","3200.0000"
    """)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-8.25"), 3200])
    #expect(p.rows[0].merchant.contains("JUNIPER CAFE"))
}

@Test func aHeaderlessDownloadSavedByExcelWithAByteOrderMarkAndWindowsLineEndings() async throws {
    let text = "\u{FEFF}11/20/2026,-24.50,*,,NORTH BOOKS\r\n11/15/2026,\"3,200.00\",*,,HARBOR PAYROLL\r\n11/02/2026,(125.00),*,1042,CHECK # 1042\r\n"
    let p = try await read(text)
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-24.50"), 3200, -125])
}

@Test func aSummaryBlockThatDisagreesWithItsRowsStopsTheImport() async throws {
    let p = try await read("""
    Description,,Summary Amt.
    Beginning balance as of 11/01/2026,,"4,200.00"
    Ending balance as of 11/30/2026,,"5,176.00"

    Date,Description,Amount,Running Bal.
    11/03/2026,HARBOR PAYROLL,"3,200.00","7,400.00"
    """)
    #expect(!p.canImport)
    #expect(p.issues.contains { $0.contains("ending balance") })
}

@Test func aSingleRowWithNoHeaderIsStillRead() async throws {
    let p = try await read("11/20/2026,-24.50,*,,NORTH BOOKS\n")
    #expect(p.issues == [])
    #expect(amounts(p) == [money("-24.50")])
}
