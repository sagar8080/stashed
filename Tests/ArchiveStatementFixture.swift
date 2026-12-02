import CoreGraphics
import CoreText
import Foundation

/// Five calendar years of fictional monthly checking statements for the archive workflow.
enum ArchiveStatementFixture {
    static func date(_ index: Int, day: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 2021 + index / 12, month: index % 12 + 1, day: day, hour: 12))!
    }

    static func netChange(_ i: Int) -> Int { income(i) - spending(i) - 350 }
    static func income(_ i: Int) -> Int { 3200 + 180 * (i / 12) + (i % 12 == 11 ? 450 : 0) }
    static func groceries(_ i: Int) -> Int { 300 + 21 * (i / 12) + [74, -28, 15, 0, 31, 4][i % 6] }
    static func extraExpense(_ i: Int) -> Int { i % 12 == 6 ? [650, 2500, 650, 3000, 650][i / 12] : 0 }
    static func spending(_ i: Int) -> Int { 1500 + groceries(i) + extraExpense(i) }
    static func opening(_ i: Int) -> Int { (0..<i).reduce(4200) { $0 + netChange($1) } }

    static func write(_ i: Int, to url: URL, suffix: String? = "4628", closingAdjustment: Int = 0) throws {
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &page, nil) else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        func line(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 11, bold: Bool = false) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
            let text = NSAttributedString(string: string, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        let month = i % 12 + 1
        let year = 2021 + i / 12
        let days = Calendar(identifier: .gregorian).range(of: .day, in: .month, for: date(i, day: 1))!.count
        line("Cedar Cooperative", 48, 710, size: 19, bold: true)
        line("Checking account statement", 48, 682, size: 15)
        line(String(format: "Statement period: %02d/01/%d to %02d/%02d/%d", month, year, month, days, year), 48, 648)
        line("Currency: USD", 48, 627)
        if let suffix { line("Account ending in " + suffix, 48, 610) }
        line("Opening balance: \(opening(i)).00", 48, 586)
        line("Closing balance: \(opening(i) + netChange(i) + closingAdjustment).00", 48, 566)
        line("Date", 48, 514, bold: true)
        line("Description", 130, 514, bold: true)
        line("Amount", 454, 514, bold: true)
        var items = [(2, "Cedar Payroll", income(i)), (3, "Rent Payment", -1500),
                     (12, "Aldi Groceries", -groceries(i)), (22, "Transfer to savings", -350)]
        if extraExpense(i) > 0 {
            let merchant = extraExpense(i) > 650 ? "Cedar Dental Clinic" : "Metro Transit annual pass"
            items.append((25, merchant, -extraExpense(i)))
        }
        for (n, item) in items.enumerated() {
            let y = CGFloat(487 - n * 26)
            line(String(format: "%02d/%02d", month, item.0), 48, y)
            line(item.1, 130, y)
            line("\(item.2).00", 454, y)
        }
        line("Fictional account   /   Stashed workflow test", 48, 54, size: 9)
        context.endPDFPage()
        context.closePDF()
    }
}
