import CoreGraphics
import CoreText
import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

// A scanned statement with ruled debit and credit columns. The PDF has no text layer.
private func scannedBankTable() throws -> Data {
    let width = 1400, height = 1300
    let bitmap = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
    bitmap.setFillColor(gray: 0, alpha: 1)
    func printText(_ text: String, x: Int = 92, y: Int, size: CGFloat = 30) {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributed = NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
        bitmap.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), bitmap)
    }
    printText("Cedar Bank", y: 1180, size: 50)
    printText("Checking account statement", y: 1115)
    printText("Statement period: March 1, 2021 to March 31, 2021", y: 1055)
    printText("Account ending in 1234", y: 1000)
    printText("Statement currency: USD", y: 945)
    printText("Opening balance 1,000.00", y: 890)
    printText("Closing balance 1,758.00", y: 835)
    let rows = [["Date", "Description", "Debit", "Credit"], ["03/02", "Cedar Payroll", "", "850.00"],
                ["03/05", "Metro Grocers", "45.00", ""], ["03/09", "South Cafe", "12.00", ""],
                ["03/17", "City Transit", "35.00", ""]]
    let borders = [80, 310, 790, 1040, 1300]
    for y in stride(from: 735, through: 385, by: -70) {
        bitmap.move(to: CGPoint(x: 80, y: y))
        bitmap.addLine(to: CGPoint(x: 1300, y: y))
        bitmap.strokePath()
    }
    for x in borders {
        bitmap.move(to: CGPoint(x: x, y: 735))
        bitmap.addLine(to: CGPoint(x: x, y: 385))
        bitmap.strokePath()
    }
    for (row, fields) in rows.enumerated() {
        for (column, value) in fields.enumerated() { printText(value, x: borders[column] + 12, y: 686 - 70 * row) }
    }
    let image = try #require(bitmap.makeImage())
    let data = NSMutableData()
    let consumer = try #require(CGDataConsumer(data: data))
    var box = CGRect(x: 0, y: 0, width: 700, height: 650)
    let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    pdf.beginPDFPage(nil)
    pdf.draw(image, in: box)
    pdf.endPDFPage()
    pdf.closePDF()
    return data as Data
}

@Test func visionDocumentReadsHistoricSparseDebitAndCreditCellsFromAScan() async throws {
    let review = try await CardStatementImporter.previewWithDocumentRecognition(data: scannedBankTable())
    #expect(review.extractionSource == .visionDocument)
    #expect(review.canImport, "\(review.issues)")
    #expect(review.detectedAccountKind == .checking && review.detectedCurrency == "USD")
    #expect(review.detectedAccountSuffix == "1234")
    #expect(review.detectedStatementEnd == ImportValue.day("2021-03-31"))
    #expect(review.detectedBalance == 1758)
    #expect(review.rows.map(\.amount) == [850, -45, -12, -35])
    #expect(review.rows.map(\.merchant) == ["Cedar Payroll", "Metro Grocers", "South Cafe", "City Transit"])
    #expect(review.rows.first?.date == ImportValue.day("2021-03-02"))
}

@Test func visionDocumentCancellationStopsBeforeOpeningThePDF() async {
    let attempt = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await CardStatementImporter.previewWithDocumentRecognition(data: Data())
    }
    await #expect(throws: CancellationError.self) { _ = try await attempt.value }
}

@Test func detachedAmountColumnRequiresUniqueAlignedEvidenceOnEveryRow() {
    let rows = [["Date", "Description"], ["01/02", "Payroll"], ["01/03", "Rent"]]
    let dates = [0.66, 0.60, 0.54].map { CGRect(x: 0.08, y: $0, width: 0.08, height: 0.02) }
    let table = CGRect(x: 0.06, y: 0.53, width: 0.30, height: 0.16)
    func line(_ text: String, x: Double = 0.74, y: Double) -> VisionAmountColumn.Line {
        .init(text: text, box: CGRect(x: x, y: y, width: 0.09, height: 0.02), confidence: 0.95)
    }
    let heading = line("Amount", y: 0.66), income = line("3200.00", y: 0.60), rent = line("-1500.00", y: 0.54)
    func match(_ lines: [VisionAmountColumn.Line]) -> [Int]? {
        VisionAmountColumn.match(rows: rows, dateBoxes: dates, table: table, outside: lines)
    }
    #expect(match([income, rent, heading]) == [2, 0, 1])
    #expect(match([heading, income, rent, line("-70.00", x: 0.90, y: 0.54)]) == nil)
    #expect(match([heading, income, line("-1500.00", x: 0.89, y: 0.54)]) == nil)
    #expect(match([heading, income, line("-1500.00", y: 0.56)]) == nil)
    #expect(match([heading, income, rent, line("-70.00", y: 0.48)]) == nil)
    #expect(match([heading, income, line("balance 1500.00", y: 0.54)]) == nil)
}
