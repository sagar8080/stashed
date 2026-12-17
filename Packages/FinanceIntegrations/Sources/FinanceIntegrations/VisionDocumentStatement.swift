import FinanceCore
import Foundation
import PDFKit
import Vision

extension CardStatementImporter {
    /// Reads one user-selected PDF with the system's on-device table recognizer.
    public static func previewWithDocumentRecognition(data: Data,
                                                       convention: CardAmountConvention = .signedLedger,
                                                       statementEnd: Date? = nil,
                                                       accountKind: AccountKind? = nil) async throws -> CardStatementPreview {
        try await previewWithDocumentRecognition(data: data, convention: convention, statementEnd: statementEnd,
                                                 accountKind: accountKind, corroborated: true)
    }

    /// `corroborated` checks the reading against the PDF's selectable text and takes its spelling. A second
    /// opinion must leave that out, or the two readings would no longer be independent.
    static func previewWithDocumentRecognition(data: Data, convention: CardAmountConvention, statementEnd: Date?,
                                               accountKind: AccountKind?, corroborated: Bool) async throws -> CardStatementPreview {
        try Task.checkCancellation()
        guard data.count <= StatementLimits.fileBytes else { throw StatementLimits.tableError }
        guard let pdf = PDFDocument(data: data), !pdf.isLocked else {
            throw ProviderError.invalidStatement("Choose a readable, unlocked PDF statement.")
        }
        guard (1...150).contains(pdf.pageCount) else {
            throw ProviderError.invalidStatement("Choose a PDF with 1–150 pages.")
        }
        var request = RecognizeDocumentsRequest()
        request.barcodeDetectionOptions.enabled = false
        request.textRecognitionOptions.useLanguageCorrection = false
        var pages: [StructuredStatementPage] = []
        var budget = DocumentRecognitionBudget()
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            let number = index + 1
            let image = try autoreleasepool {
                guard let page = pdf.page(at: index) else {
                    throw ProviderError.invalidStatement("Page \(number) could not be opened.")
                }
                _ = try CardPDF.inspectImages(page)
                return try CardPDF.renderedImage(page)
            }
            let observations: [DocumentObservation]
            do { observations = try await request.perform(on: image) }
            catch {
                try Task.checkCancellation()
                throw ProviderError.invalidStatement("This Mac could not recognize page \(number). Try a clearer PDF or a transaction export.")
            }
            try Task.checkCancellation()
            guard observations.count == 1, let observation = observations.first else {
                throw ProviderError.invalidStatement("Page \(number) could not be read as a single document. Try a clearer statement.")
            }
            let blocks = try VisionStatementPage.blocks(observation.document, number: number, budget: &budget)
            pages.append(StructuredStatementPage(number: number, blocks: blocks))
        }
        try Task.checkCancellation()
        var preview = try structuredPreview(pages: pages, expectedPageCount: pdf.pageCount, source: .visionDocument,
                                            convention: convention, statementEnd: statementEnd, accountKind: accountKind, sourcePDF: corroborated ? data : nil)
        preview.usedOCR = true
        return preview
    }
}

private struct DocumentRecognitionBudget {
    private var bytes = 16 * 1024 * 1024
    private var cells = 250_000

    mutating func consume(_ text: String) throws {
        let count = text.utf8.count
        guard count <= 8192, count <= bytes else { throw StatementLimits.tableError }
        bytes -= count
    }

    mutating func consume(rows: Int, columns: Int) throws {
        guard (1...5000).contains(rows), (1...128).contains(columns),
              rows <= cells / columns else { throw StatementLimits.tableError }
        cells -= rows * columns
    }
}

private enum VisionStatementPage {
    private typealias Table = DocumentObservation.Container.Table
    private struct LocatedBlock {
        let box: CGRect
        let block: StructuredStatementBlock
    }

    static func blocks(_ document: DocumentObservation.Container, number: Int,
                       budget: inout DocumentRecognitionBudget) throws -> [StructuredStatementBlock] {
        let tables = document.tables
        let lines = document.text.lines
        guard tables.count <= 64, lines.count <= 12_000 else { throw StatementLimits.tableError }
        let regions = tables.map { $0.boundingRegion.boundingBox.cgRect }
        var result: [LocatedBlock] = []
        var outside: [VisionAmountColumn.Line] = []
        var tableLines = Array(repeating: Set<UUID>(), count: tables.count)
        for line in lines {
            try Task.checkCancellation()
            let text = line.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            try budget.consume(text)
            let rect = line.boundingBox.cgRect
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let owners = regions.indices.filter { regions[$0].contains(center) }
            guard owners.count <= 1 else { throw uncertain(number) }
            // A low-confidence amount, date, identity, or transaction needs another source.
            if line.confidence < 0.45, !owners.isEmpty || text.contains(where: \.isNumber) { throw uncertain(number) }
            if let index = owners.first {
                tableLines[index].insert(line.uuid)
            } else {
                outside.append(.init(text: text, box: rect, confidence: line.confidence))
            }
        }
        for (index, table) in tables.enumerated() {
            try Task.checkCancellation()
            var rows = try matrix(table, expectedLines: tableLines[index], number: number, budget: &budget)
            // A widely spaced terminal amount column can be recognized as independent
            // text. Match it to the printed date baselines before permitting a join.
            if tables.count == 1, rows.first?.map(CardTable.column) == ["date", "description"] {
                let dates = table.rows.compactMap { cells -> CGRect? in
                    guard cells.count == 2,
                          let date = cells.first, date.columnRange == 0...0, date.rowRange.count == 1,
                          date.content.text.lines.count == 1 else { return nil }
                    return date.content.text.lines[0].boundingBox.cgRect
                }
                if let indexes = VisionAmountColumn.match(rows: rows, dateBoxes: dates, table: regions[index], outside: outside) {
                    try budget.consume(rows: rows.count, columns: 1)
                    for (row, index) in indexes.enumerated() { rows[row].append(outside[index].text) }
                    let consumed = Set(indexes)
                    outside = outside.enumerated().compactMap { consumed.contains($0.offset) ? nil : $0.element }
                }
            }
            result.append(.init(box: regions[index], block: .table(rows)))
        }
        result.append(contentsOf: outside.map { LocatedBlock(box: $0.box, block: .text($0.text)) })
        return result.sorted {
            $0.box.maxY == $1.box.maxY ? $0.box.minX < $1.box.minX : $0.box.maxY > $1.box.maxY
        }.map(\.block)
    }

    private static func matrix(_ table: Table, expectedLines: Set<UUID>, number: Int,
                               budget: inout DocumentRecognitionBudget) throws -> [[String]] {
        var remaining = expectedLines
        let rows = table.rows
        let columns = table.columns.count
        try budget.consume(rows: rows.count, columns: columns)
        var values = Array(repeating: Array(repeating: "", count: columns), count: rows.count)
        for (rowIndex, row) in rows.enumerated() {
            try Task.checkCancellation()
            guard row.count <= columns else { throw uncertain(number) }
            for cell in row {
                guard rows.indices.contains(cell.rowRange.lowerBound), rows.indices.contains(cell.rowRange.upperBound),
                      (0..<columns).contains(cell.columnRange.lowerBound), (0..<columns).contains(cell.columnRange.upperBound),
                      cell.rowRange.contains(rowIndex), cell.content.tables.isEmpty else { throw uncertain(number) }
                guard cell.rowRange.lowerBound == rowIndex else { continue }
                let value = cell.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                let column = cell.columnRange.lowerBound
                if !values[rowIndex][column].isEmpty {
                    guard values[rowIndex][column] == value else { throw uncertain(number) }
                    continue
                }
                try budget.consume(value)
                // The page-wide OCR and the cell share source line identities. Verify each
                // line is present in exactly one cell, at the cell's actual location.
                let text = cell.content.text
                let bounds = text.boundingRegion.boundingBox.cgRect
                let lines = text.lines
                for line in lines {
                    let rect = line.boundingBox.cgRect
                    guard bounds.contains(CGPoint(x: rect.midX, y: rect.midY)),
                          remaining.remove(line.uuid) != nil else { throw uncertain(number) }
                }
                let observed = lines.flatMap { $0.transcript.split(whereSeparator: \.isWhitespace) }
                guard observed == value.split(whereSeparator: \.isWhitespace) else { throw uncertain(number) }
                values[rowIndex][column] = value
            }
        }
        guard remaining.isEmpty else { throw uncertain(number) }
        return values
    }

    private static func uncertain(_ page: Int) -> ProviderError {
        .invalidStatement("Mac document recognition could not verify all text and table cells on page \(page). Check the original or use a transaction export.")
    }
}

enum VisionAmountColumn {
    struct Line {
        let text: String
        let box: CGRect
        let confidence: Float
    }

    private static let amount = try! NSRegularExpression(pattern: "^(?:" + CardPDF.moneyToken + ")$", options: .caseInsensitive)
    private static let date = try! NSRegularExpression(pattern: "^(?:" + CardPDF.Format.dated + ")$", options: .caseInsensitive)

    /// Returns the source line for each table row, including the printed Amount heading.
    static func match(rows: [[String]], dateBoxes: [CGRect], table: CGRect, outside: [Line]) -> [Int]? {
        guard rows.count >= 2, dateBoxes.count == rows.count, rows.first?.map(CardTable.column) == ["date", "description"],
              rows.dropFirst().allSatisfy({ $0.count == 2 && !$0[1].isEmpty && CardPDF.groups(date, in: $0[0]) != nil }),
              let top = dateBoxes.first, let bottom = dateBoxes.last,
              zip(dateBoxes, dateBoxes.dropFirst()).allSatisfy({ $0.midY > $1.midY }) else { return nil }

        let band = bottom.minY...top.maxY
        let candidates = outside.indices.filter { band.contains(outside[$0].box.midY) }
            .sorted { outside[$0].box.midY > outside[$1].box.midY }
        guard candidates.count == rows.count, let first = candidates.first,
              CardTable.column(outside[first].text) == "amount" else { return nil }
        let heading = outside[first].box
        // Allow the heading and numbers to share either a left or a right margin.
        // OCR jitter of at most one character height is tolerated across the column.
        let tolerance = min(0.015, heading.height)
        let leading = candidates.allSatisfy { abs(outside[$0].box.minX - heading.minX) <= tolerance }
        let trailing = candidates.allSatisfy { abs(outside[$0].box.maxX - heading.maxX) <= tolerance }
        guard leading || trailing else { return nil }
        for (i, index) in candidates.enumerated() {
            let line = outside[index], row = dateBoxes[i]
            guard line.confidence >= 0.45, line.box.minX > table.maxX,
                  abs(line.box.midY - row.midY) <= 0.5 * min(line.box.height, row.height),
                  i == 0 || CardPDF.groups(amount, in: line.text) != nil else { return nil }
        }
        let used = Set(candidates)
        for index in outside.indices where !used.contains(index) {
            let line = outside[index]
            let aligned = (leading && abs(line.box.minX - heading.minX) <= tolerance) ||
                          (trailing && abs(line.box.maxX - heading.maxX) <= tolerance)
            if aligned, CardTable.column(line.text) == "amount" || CardPDF.groups(amount, in: line.text) != nil { return nil }
        }
        return candidates
    }
}
