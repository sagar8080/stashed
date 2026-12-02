import FinanceCore
import Foundation
import PDFKit
import Testing
@testable import FinanceIntegrations

private func fixture(_ name: String, _ ext: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Test func pdfColumnsReassembleAndClosingDateOverridesImportDate() async throws {
    let p = try await CardStatementImporter.preview(data: fixture("november", "pdf"), filename: "statement.pdf",
                                                     statementEnd: ImportValue.day("2028-03-31")!)
    #expect(p.issues == [])
    #expect(p.rows.count == 4)
    #expect(p.charges == Decimal(string: "107.32"))
    #expect(p.payments == 100)
    #expect(p.detectedStatementEnd == ImportValue.day("2026-11-30"))
    #expect(p.detectedBalance == Decimal(string: "-191.60"))
    #expect(p.rows.first?.date == ImportValue.day("2026-11-03"))
    #expect(p.rows.first?.merchant == "Whole Foods Market")
    #expect(p.rows.last?.category == "Credit Card Payment")
    #expect(!p.usedOCR)
}

@Test func readsACompressedSpreadsheetMLWorkbook() async throws {
    let p = try await CardStatementImporter.preview(data: fixture("october", "xlsx"), filename: "statement.xlsx")
    #expect(p.issues == [])
    #expect(p.rows.count == 4)
    #expect(p.charges == Decimal(string: "100.29"))
    #expect(p.payments == 80)
    #expect(p.rows.first?.date == ImportValue.day("2026-10-03"))
    #expect(p.rows.last?.category == "Credit Card Payment")
}

@Test func cardCSVSourceIdentityMatchesExistingLedgerAndKeepsDuplicatePurchases() async throws {
    let csv = Data("date,merchant,amount,id\n2026-12-05,Juniper Cafe,-7.50,\n2026-12-05,Juniper Cafe,-7.50,\n2026-12-06,Autopay Payment,50,BANK1".utf8)
    let end = ImportValue.day("2026-12-31")!
    let old = try CSVImportProvider(data: csv, accountName: " Harbor ", closingBalance: -100, kind: .credit, balanceDate: end).snapshot
    let account = CardStatementImporter.account(name: " Harbor ", institution: "Statement import", kind: .credit,
                                                 currency: "usd", closingBalance: -100, asOf: end)
    let p = try await CardStatementImporter.preview(data: csv, filename: "renamed.csv")
    let snapshot = try p.snapshot(account: account, closingBalance: -100, balanceDate: end)
    #expect(snapshot == old)
    #expect(Set(snapshot.transactions.map(\.id)).count == 3)
    #expect(snapshot.transactions.last?.category == "Credit Card Payment")
}

@Test func cardImportConventionsTypesAndRollover() async throws {
    let csv = Data("""
    Transaction Date,Description,Amount,Type
    12/31,North Books,24.50,Sale
    01/01,Payment Thank You,150,Payment
    01/02,North Books,5.00,Return
    01/02,Juniper Cafe,8.25,
    01/03,North Books,3.50 CR,
    """.utf8)
    let end = ImportValue.day("2027-01-25")!
    let p = try await CardStatementImporter.preview(data: csv, filename: "charges.csv", convention: .chargesPositive, statementEnd: end)
    #expect(p.canImport)
    #expect(p.rows.map(\.amount) == [-24.5,150,5,-8.25,3.5])
    #expect(p.rows.first?.date == ImportValue.day("2026-12-31"))
    #expect(p.rows[1].category == "Credit Card Payment")
    #expect(p.rows[2].category == "Refunds")
}

@Test func cardImportBlocksUnrecognizedRowsConflictingColumnsAndConflictingIDs() async throws {
    let data = Data("""
    date,merchant,charges,payments,id
    11/03/2026,Cafe,8.00,,entry
    11/10/2026,Shop,5.00,4.00,ambiguous
    11/35/2026,Broken,6,,date
    11/12/2026,Store,7,,entry
    """.utf8)
    let p = try await CardStatementImporter.preview(data: data, filename: "card.csv")
    #expect(!p.canImport)
    #expect(p.rows.count == 2)
    #expect(p.issues.count == 3)
    let date = ImportValue.day("2026-11-30")!
    let account = CardStatementImporter.account(name: "Card", institution: "Test", kind: .credit, currency: "USD", closingBalance: -100, asOf: date)
    #expect(throws: ProviderError.self) { try p.snapshot(account: account, closingBalance: -100, balanceDate: date) }
}

@Test func legacyWorkbookAndInvalidArchiveProvideActionableErrors() async {
    for ext in ["xls", "xlsx", "pdf"] {
        await #expect(throws: ProviderError.self) { try await CardStatementImporter.preview(data: Data([0,1]), filename: "statement." + ext) }
    }
}

@Test func readsRasterOnlyPDFWithOnDeviceOCR() async throws {
    let original = try #require(PDFDocument(data: fixture("november", "pdf"))?.page(at: 0)?.pageRef)
    let bounds = original.getBoxRect(.mediaBox)
    let factor = 2
    let pixels = try #require(CGContext(data: nil, width: Int(bounds.width) * factor, height: Int(bounds.height) * factor,
                                        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    pixels.scaleBy(x: CGFloat(factor), y: CGFloat(factor))
    pixels.setFillColor(CGColor(gray: 1, alpha: 1))
    pixels.fill(bounds)
    pixels.drawPDFPage(original)
    let scanned = try #require(pixels.makeImage())
    let bytes = NSMutableData()
    let sink = try #require(CGDataConsumer(data: bytes))
    var box = bounds
    let pdf = try #require(CGContext(consumer: sink, mediaBox: &box, nil))
    pdf.beginPDFPage(nil)
    pdf.draw(scanned, in: bounds)
    pdf.endPDFPage()
    pdf.closePDF()
    let p = try await CardStatementImporter.preview(data: bytes as Data, filename: "scan.pdf")
    // A restricted test host may deny Vision's local service. Production must block
    // the entire import and offer the searchable export in that environment.
    if p.issues == ["Page 1 could not be read with on-device text recognition. Export a searchable PDF or CSV."] {
        #expect(!p.canImport)
        #expect(p.rows.isEmpty)
        #expect(ProcessInfo.processInfo.environment["STASHED_REQUIRE_OCR"] != "1", "The host could not perform the required local Vision recognition.")
        return
    }
    #expect(p.issues == [])
    #expect(p.usedOCR)
    #expect(p.rows.map(\.merchant) == ["Whole Foods Market", "Spotify", "Juniper Cafe", "Autopay Payment"])
    #expect(p.detectedBalance == Decimal(string: "-191.60"))
    #expect(p.rows.count == 4)
    #expect(p.charges == Decimal(string: "107.32"))
    #expect(p.payments == 100)
}

@Test func workbookRespects1904EpochSharedRichStringsAndSparseCells() async throws {
    let p = try await CardStatementImporter.preview(data: fixture("serial-dates", "xlsx"), filename: "workbook.xlsx")
    #expect(p.canImport)
    #expect(p.rows.first?.date == ImportValue.day("2026-10-31"))
    #expect(p.rows.first?.merchant == "Market Plaza")
    #expect(p.rows.first?.amount == Decimal(string: "-13.2"))
    #expect(p.rows.first?.evidence.contains("row 4") == true)
}

@Test func cannotSnapshotABalanceBeforeTheFinalPostingDay() async throws {
    let data = Data("Date,Description,Amount\n2026-11-15,Market,-24".utf8)
    let p = try await CardStatementImporter.preview(data: data, filename: "card.csv")
    let latest = ImportValue.day("2026-11-15")!
    let account = CardStatementImporter.account(name: "Card", institution: "Bank", kind: .credit, currency: "USD", closingBalance: -24, asOf: latest)
    #expect(throws: ProviderError.self) { try p.snapshot(account: account, closingBalance: -24, balanceDate: ImportValue.day("2026-11-14")!) }
    #expect(try p.snapshot(account: account, closingBalance: -24, balanceDate: Calendar.current.startOfDay(for: latest)).accounts.count == 1)
}

@Test func reviewedMonthlyStatementsKeepOneCardAndPaymentTransfers() async throws {
    let samples = [("september", "csv", "90.49", "75.00", "2026-09-30", "-163.99"),
                   ("october", "xlsx", "100.29", "80.00", "2026-10-31", "-184.28"),
                   ("november", "pdf", "107.32", "100.00", "2026-11-30", "-191.60")]
    var account = CardStatementImporter.account(name: "Harbor", institution: "Statement import", kind: .credit,
                                                 currency: "USD", closingBalance: Decimal(string: "-148.50")!, asOf: ImportValue.day("2026-08-31")!)
    var ids = Set<String>()
    for (name, ext, charges, payments, closingDay, closingBalance) in samples {
        let end = ImportValue.day(closingDay)!
        let p = try await CardStatementImporter.preview(data: fixture(name, ext), filename: name + "." + ext, statementEnd: end)
        #expect(p.canImport)
        #expect(p.charges == Decimal(string: charges))
        #expect(p.payments == Decimal(string: payments))
        let snapshot = try p.snapshot(account: account, closingBalance: p.detectedBalance ?? Decimal(string: closingBalance)!, balanceDate: end)
        #expect(account.balance + p.payments - p.charges == snapshot.accounts.first?.balance)
        #expect(snapshot.transactions.filter { SpendingCategory.isTransfer($0.category) }.count == 1)
        #expect(snapshot.transactions.allSatisfy { $0.accountID == account.id })
        ids.formUnion(snapshot.transactions.map(\.id))
        account = try #require(snapshot.accounts.first)
    }
    #expect(ids.count == 12)
    #expect(account.balance == Decimal(string: "-191.60"))
}

@Test func explicitCRAndDRMarkersMustAgreeWithBankType() async throws {
    let csv = Data("Date,Merchant,Amount,Type\n2026-11-05,Example,19.00 CR,Sale\n2026-11-06,Hardware Store Return,18.00 CR,Refund".utf8)
    let p = try await CardStatementImporter.preview(data: csv, filename: "report.csv", convention: .chargesPositive)
    #expect(!p.canImport)
    #expect(p.issues.count == 1)
    #expect(p.rows.first?.amount == 18)
    #expect(p.rows.first?.category == "Refunds")
}

@Test func normalPDFAndWorkbookRespectCumulativeBudgets() throws {
    let pdf = try fixture("november", "pdf")
    let book = try fixture("october", "xlsx")
    #expect(throws: ProviderError.self) { try CardPDF.read(pdf, convention: .signedLedger, end: .now, wordBudget: 8) }
    #expect(throws: ProviderError.self) { try CardWorkbook.read(book, convention: .signedLedger, end: .now, textBudget: 32) }
}

@Test func CSVColumnLimitAgreesAcrossBothImporters() async {
    let metadata = (0..<StatementLimits.columns).map { "Field " + String($0) }
    let data = Data((["date", "merchant", "amount"] + metadata).joined(separator: ",").utf8)
    #expect(throws: ProviderError.self) {
        try CSVImportProvider(data: data, accountName: "Test", closingBalance: 0)
    }
    await #expect(throws: ProviderError.self) {
        try await CardStatementImporter.preview(data: data, filename: "report.csv")
    }
}

@Test func workbookValidatesSheetNameBeforeUsingItInEvidence() async throws {
    let name = String(repeating: "月", count: 31)
    let allowed = try await CardStatementImporter.preview(data: fixture("worksheet-title-limit", "xlsx"), filename: "statement.xlsx")
    #expect(allowed.canImport)
    #expect(allowed.rows.first?.evidence.hasPrefix(name + " row ") == true)

    do {
        _ = try await CardStatementImporter.preview(data: fixture("worksheet-title-too-long", "xlsx"), filename: "statement.xlsx")
        Issue.record("Expected the overlong worksheet title to be rejected.")
    } catch ProviderError.invalidStatement(let message) {
        #expect(message.contains("1–31 characters"))
    }
}

@Test func workbookRecognizesDoctypeInUTF16WithoutByteOrderMark() async throws {
    let document = try fixture("worksheet-dtd", "xlsx")
    await #expect(throws: ProviderError.self) {
        try await CardStatementImporter.preview(data: document, filename: "statement.xlsx")
    }
}
