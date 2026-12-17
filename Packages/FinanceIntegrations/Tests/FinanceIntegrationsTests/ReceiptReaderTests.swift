import CoreGraphics
import CoreText
import FinanceCore
import Foundation
import Testing
@testable import FinanceIntegrations

@Suite struct ReceiptReaderTests {
    let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }()

    @Test func piecesAtTheSameHeightBecomeOneLine() {
        let lines = ReceiptReader.lines(from: [
            ("10.73", CGRect(x: 0.8, y: 0.20, width: 0.1, height: 0.03)), ("Total", CGRect(x: 0.1, y: 0.205, width: 0.2, height: 0.03)),
            ("BLUE BOTTLE COFFEE", CGRect(x: 0.2, y: 0.9, width: 0.6, height: 0.04)),
            ("Latte", CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.03)), ("5.50", CGRect(x: 0.8, y: 0.5, width: 0.1, height: 0.03)),
        ])
        #expect(lines == ["BLUE BOTTLE COFFEE", "Latte 5.50", "Total 10.73"])
    }

    /// Draws a receipt and reads it back with the system's recognizer, the same path a photo takes.
    @Test func readsADrawnReceipt() async throws {
        let rows: [(String, String?)] = [
            ("BLUE BOTTLE COFFEE", nil), ("11/14/2026", nil), ("Latte", "5.50"), ("Croissant", "4.25"),
            ("Subtotal", "9.75"), ("Tax", "0.98"), ("Total", "10.73"),
        ]
        let width = 900, height = 120 + rows.count * 90
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 44, nil)
        func draw(_ text: String, x: CGFloat, y: CGFloat) {
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes)!)
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }
        for (index, row) in rows.enumerated() {
            let y = CGFloat(height - 110 - index * 90)
            draw(row.0, x: 60, y: y)
            if let price = row.1 { draw(price, x: 700, y: y) }
        }
        let image = try #require(context.makeImage())
        let receipt = try await ReceiptReader.read(image: image, calendar: calendar)
        #expect(receipt.total == Decimal(string: "10.73"))
        #expect(receipt.date == calendar.date(from: DateComponents(year: 2026, month: 11, day: 14)))
        #expect(receipt.merchant == "Blue Bottle Coffee")
    }

    @Test func refusesWhatIsNotAnImage() async {
        await #expect(throws: ProviderError.self) { try await ReceiptReader.read(image: Data("not an image".utf8)) }
    }
}
