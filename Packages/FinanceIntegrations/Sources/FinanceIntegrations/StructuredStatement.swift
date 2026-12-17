import CryptoKit
import FinanceCore
import Foundation
import PDFKit

struct StructuredStatementPage: Decodable, Sendable {
    let number: Int
    let blocks: [StructuredStatementBlock]
}

enum StructuredStatementBlock: Decodable, Sendable {
    case text(String)
    case table([[String]])

    private enum Key: String, CodingKey { case type, text, rows }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        switch try box.decode(String.self, forKey: .type) {
        case "text" where !box.contains(.rows): self = .text(try box.decode(String.self, forKey: .text))
        case "table" where !box.contains(.text): self = .table(try box.decode([[String]].self, forKey: .rows))
        default: throw ProviderError.invalidStatement("The extracted document contains an unsupported or incomplete block.")
        }
    }
}

private struct DoclingResult: Decodable {
    let schemaVersion: Int
    let status: String
    let sourceSHA256: String
    let pageCount: Int
    let pages: [StructuredStatementPage]
}

extension CardStatementImporter {
    public static func preview(doclingJSON: Data, sourcePDF: Data, convention: CardAmountConvention = .signedLedger,
                               statementEnd: Date? = nil, accountKind: AccountKind? = nil) async throws -> CardStatementPreview {
        try StatementLimits.checkSize(sourcePDF)
        try StructuredStatement.checkJSON(doclingJSON)
        let extracted: DoclingResult
        do { extracted = try JSONDecoder().decode(DoclingResult.self, from: doclingJSON) }
        catch { throw ProviderError.invalidStatement("Choose complete Stashed Docling extraction JSON alongside its original PDF.") }
        guard extracted.schemaVersion == 1, extracted.status == "success" else {
            throw ProviderError.invalidStatement("Docling did not return a complete, supported extraction. Convert the whole statement again.")
        }
        let digest = SHA256.hash(data: sourcePDF).map { String(format: "%02x", $0) }.joined()
        guard extracted.sourceSHA256 == digest else {
            throw ProviderError.invalidStatement("The extraction belongs to a different PDF. Choose its original statement or rerun Docling.")
        }
        return try structuredPreview(pages: extracted.pages, expectedPageCount: extracted.pageCount, source: .docling,
            convention: convention, statementEnd: statementEnd, accountKind: accountKind, sourcePDF: sourcePDF)
    }

    static func structuredPreview(pages: [StructuredStatementPage], expectedPageCount: Int, source: StatementExtractionSource,
                                  convention: CardAmountConvention, statementEnd: Date?, accountKind: AccountKind?,
                                  sourcePDF: Data? = nil) throws -> CardStatementPreview {
        guard source != .native, (1...150).contains(expectedPageCount), pages.count == expectedPageCount else {
            throw ProviderError.invalidStatement("The extraction must cover all pages of one PDF (up to 150 pages).")
        }
        let document: PDFDocument?
        if let sourcePDF {
            try StatementLimits.checkSize(sourcePDF)
            guard let original = PDFDocument(data: sourcePDF), !original.isLocked, original.pageCount == expectedPageCount else {
                throw ProviderError.invalidStatement("The extraction page count differs from the original PDF, or the PDF is locked.")
            }
            document = original
        } else { document = nil }
        let parsed = try StructuredStatement.pages(pages)
        var initial = CardStatementPreview()
        initial.extractionSource = source
        var preview = try CardPDF.review(pages: parsed, initial: initial, convention: convention, end: statementEnd, accountKind: accountKind)
        if let document, preview.canImport {
            try StructuredStatement.corroborate(&preview, document: document, convention: convention, end: statementEnd, kind: accountKind)
        }
        return checked(preview)
    }
}

enum StructuredStatement {
    // Bound container and element counts before JSONDecoder materializes nested arrays.
    static func checkJSON(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { throw StatementLimits.tableError }
        var depth = 0, tokens = 0, quoted = false, escaped = false
        for (i, byte) in data.enumerated() {
            if i.isMultiple(of: 65_536) { try Task.checkCancellation() }
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else {
                switch byte {
                case 34: quoted = true
                case 91, 123: depth += 1; tokens += 1
                case 93, 125: depth -= 1
                case 44: tokens += 1
                default: break
                }
                guard (0...12).contains(depth), tokens <= 350_000 else { throw StatementLimits.tableError }
            }
        }
    }

    static func pages(_ evidence: [StructuredStatementPage]) throws -> [CardPDF.Page] {
        var pages: [CardPDF.Page] = []
        var totalBytes = 0, cells = 0
        for (i, page) in evidence.enumerated() {
            try Task.checkCancellation()
            guard page.number == i + 1, (1...5000).contains(page.blocks.count) else {
                throw ProviderError.invalidStatement("The extraction is missing page content or has repeated or out-of-order pages.")
            }
            var lines: [CardPDF.Line] = []
            var tables: [Int: [[String]]] = [:]
            var transactionLines = IndexSet()
            func append(_ value: String) throws {
                totalBytes += value.utf8.count
                guard value.utf8.count <= 8192, totalBytes <= 8 * 1024 * 1024, lines.count < 5000 else { throw StatementLimits.tableError }
                lines.append(CardPDF.Line(text: value, confidence: 1, midY: 0, fragments: []))
            }
            for block in page.blocks {
                switch block {
                case .text(let text):
                    guard text.utf8.count <= StatementLimits.fieldBytes else { throw StatementLimits.tableError }
                    for part in text.split(whereSeparator: \.isNewline) {
                        let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !value.isEmpty { try append(value) }
                    }
                case .table(let table):
                    guard let width = table.first?.count, (1...128).contains(width), !table.isEmpty,
                          table.count <= 5000 - lines.count, table.allSatisfy({ $0.count == width }) else {
                        throw ProviderError.invalidStatement("Page \(page.number) has incomplete or inconsistent table columns.")
                    }
                    cells += width * table.count
                    guard cells <= 250_000 else { throw StatementLimits.tableError }
                    var grid: [[String]] = []
                    let offset = lines.count
                    for row in table {
                        let count = row.reduce(0) { $0 + $1.utf8.count }
                        guard count <= 8192 else { throw StatementLimits.tableError }
                        let trimmed = row.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
                        grid.append(trimmed)
                        try append(trimmed.filter { !$0.isEmpty }.joined(separator: " "))
                    }
                    tables[offset] = grid
                    if let first = grid.firstIndex(where: { CardTable.isHeader($0.map(header)) }) {
                        let columns = RecordFields(grid[first].map(header))
                        for i in grid.indices where i != first && columns.containsPosting(grid[i]) { transactionLines.insert(offset + i) }
                    }
                }
            }
            guard lines.contains(where: { !$0.text.isEmpty }) else { throw ProviderError.invalidStatement("Page \(page.number) has no extracted evidence. Review the original PDF.") }
            pages.append(CardPDF.Page(number: page.number, lines: lines, tables: tables, transactionLines: transactionLines))
        }
        return pages
    }
}

extension StructuredStatement {
    private static func header(_ text: String) -> String {
        let key = CardValues.key(text)
        switch key {
        case "posted on", "posting", "effective date": return "posting date"
        case "transaction details", "transaction narrative", "particulars": return "description"
        case "money in", "additions", "deposits additions", "payments credits": return "credits"
        case "money out", "subtractions", "withdrawals subtractions": return "debits"
        case "ending daily balance", "running balance", "account balance": return "balance"
        default: return CardTable.column(text)
        }
    }

    /// Purchase and value dates inform date order. Only the booking date is
    /// constrained by the billing cycle, just as in the native text reader.
    static func dateCells(_ table: [[String]]) -> (postings: [String], other: [String]) {
        guard let first = table.firstIndex(where: { CardTable.isHeader($0.map(header)) }) else { return ([], []) }
        let keys = table[first].map(header)
        let posted = keys.firstIndex(where: CardTable.postedDates.contains) ?? keys.firstIndex(where: CardTable.dates.contains)
        let others = keys.indices.filter { $0 != posted && (CardTable.dates.contains(keys[$0]) || keys[$0] == "value date") }
        let rows = table.dropFirst(first + 1)
        return (posted.map { column in rows.map { $0[column] } } ?? [], rows.flatMap { row in others.map { row[$0] } })
    }

    /// A printed date, or a merchant with a populated money cell, identifies a data
    /// row even when the merchant's name itself looks like an account heading.
    private struct RecordFields {
        let dates: [Int]
        let merchants: [Int]
        let money: [Int]
        init(_ keys: [String]) {
            dates = keys.indices.filter { CardTable.dates.contains(keys[$0]) }
            merchants = keys.indices.filter { CardTable.merchants.contains(keys[$0]) }
            money = keys.indices.filter { (CardTable.amounts + CardTable.credits + CardTable.debits).contains(keys[$0]) }
        }
        func containsPosting(_ row: [String]) -> Bool {
            if dates.contains(where: { row[$0].first?.isNumber == true || CardValues.date(row[$0], end: .now) != nil || CardValues.yearless(row[$0]) }) { return true }
            return merchants.contains(where: { !row[$0].isEmpty }) && money.contains(where: { !row[$0].isEmpty })
        }
    }

    private static func summary(_ row: [String], order: DateOrder) -> Bool {
        let populated = row.filter { !$0.isEmpty }
        let printed = populated.joined(separator: " ")
        let key = CardValues.key(printed)
        if key.isEmpty || CardPDF.Format.openingFields(printed) != nil || CardPDF.Format.closingFields(printed) != nil ||
            CardPDF.Format.periodDays(printed, anchor: .now, order: order) != nil || CardPDF.Format.noActivity(key) || CardPDF.Format.accountSuffix(printed) != nil { return true }
        if populated.count == 1, printed.contains(where: \.isNumber) == false, CardPDF.Format.accountKind(key) != nil { return true }
        if ["account summary","payment information","balance summary","transaction summary","account activity"].contains(key) { return true }
        let label = CardValues.key(populated.first ?? "")
        if ["currency","statement currency","billing currency"].contains(label), populated.count == 2,
           populated[1].range(of: #"^[A-Za-z]{3}$"#, options: .regularExpression) != nil { return true }
        let totals = ["total deposits", "total withdrawals", "total purchases", "total payments", "total credits", "total debits", "total fees", "total interest", "total debits and credits"]
        return totals.contains(label) && row.filter { !$0.isEmpty }.dropFirst().allSatisfy { CardValues.amount($0, convention: .signedLedger) != nil }
    }

    static func read(_ table: [[String]], label: String, section: String?, accountKind: AccountKind?,
                     convention: CardAmountConvention, anchor: Date?, start: Date?, printedEnd: Date?,
                     order: DateOrder, mark: Character?,
                     result: inout CardStatementPreview, running: inout [Int: CardPDF.RunningBalance]) throws {
        var normalized = table
        guard let first = table.firstIndex(where: { CardTable.isHeader($0.map(header)) }) else {
            if !table.allSatisfy({ summary($0, order: order) }) { result.issues.append("\(label) has an unrecognized table. Export its transactions as CSV or use another reader.") }
            return
        }
        let labels = table[first].map(header)
        let record = RecordFields(labels)
        var keys = labels
        if keys.contains(where: CardTable.postedDates.contains) {
            for i in keys.indices where ["transaction date", "trans date", "date"].contains(keys[i]) { keys[i] = "purchase date" }
        }
        let references = ["id","transaction id","reference number","reference id","fitid","reference","check number","check no","purchase date","value date"]
        let extra = ["balance","currency","currency code","category","transaction category","type","transaction type","debit credit","credit debit"]
        let supported = Set(CardTable.dates + CardTable.merchants + CardTable.amounts + CardTable.debits + CardTable.credits + references + extra)
        let distinctAmountFamilies = keys.contains(where: CardTable.amounts.contains) && keys.contains(where: (CardTable.debits + CardTable.credits).contains)
        let dualRoles = [CardTable.dates, CardTable.merchants, CardTable.amounts, CardTable.debits, CardTable.credits].contains { roles in keys.filter(roles.contains).count > 1 }
        guard !distinctAmountFamilies, !dualRoles else { result.issues.append("\(label) has ambiguous transaction columns."); return }
        for i in keys.indices where !supported.contains(keys[i]) && table.dropFirst(first + 1).contains(where: { !$0[i].isEmpty }) {
            result.issues.append("\(label) includes an unrecognized populated column. Compare the statement or export the transaction table as CSV.")
            return
        }
        let balance = keys.firstIndex(of: "balance"), amount = keys.firstIndex(where: CardTable.amounts.contains)
        let type = keys.firstIndex(where: { ["type", "transaction type", "debit credit", "credit debit"].contains($0) })
        let debit = keys.firstIndex(where: CardTable.debits.contains), credit = keys.firstIndex(where: CardTable.credits.contains)
        let liability = accountKind == .credit || accountKind == .loan
        let balanceMark = balance.flatMap { column in
            CardTable.decimalMarks(table[(first + 1)...], columns: [column: table[first][column]], source: label,
                                   fallback: mark, issues: &result.issues, notices: &result.notices)[column]
        }
        var balances: [String: CardPDF.RunningBalance] = [:]
        normalized[first] = keys
        for i in table.indices where i != first {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            let row = table[i]
            if row.map(header) == labels { normalized[i] = keys; continue }
            if !record.containsPosting(row), summary(row, order: order) { normalized[i] = Array(repeating: "", count: keys.count); continue }
            let location = CardTable.location(source: label, rowIndex: i)
            let printed = row.filter { !$0.isEmpty }.joined(separator: " ")
            if CardPDF.Format.openingFields(printed) != nil || CardPDF.Format.closingFields(printed) != nil {
                result.issues.append("\(location) places a balance in the transaction columns. Compare the PDF or use the native reader.")
                normalized[i] = Array(repeating: "", count: keys.count)
                continue
            }
            if i < first { result.issues.append("\(location) precedes the transaction headers and could not be classified."); continue }
            if let printed = debit.map({ row[$0].uppercased() }), printed.hasSuffix("CR") {
                result.issues.append("\(location) has a credit in a debit column.")
            }
            if let printed = credit.map({ row[$0].uppercased() }), printed.hasSuffix("DR") {
                result.issues.append("\(location) has a debit in a credit column.")
            }
            if let balance, !row[balance].isEmpty {
                guard let value = CardValues.amount(row[balance], convention: liability ? .chargesPositive : .signedLedger, decimal: balanceMark) else {
                    result.issues.append("\(location) has an unreadable running balance."); continue
                }
                let mayInfer = amount.map { !CardPDF.explicitSign(row[$0]) } == true && section == nil && type.map { row[$0].isEmpty } != false
                balances[location] = CardPDF.RunningBalance(value: value, mayInferSign: mayInfer)
            }
        }
        let rows = try CardTable.read(normalized, source: label, convention: convention, end: anchor, section: section,
                                      accountKind: accountKind, dateOrder: order, decimal: mark)
        result.issues.append(contentsOf: rows.issues)
        result.notices.append(contentsOf: rows.notices)
        result.requiresStatementEnd = result.requiresStatementEnd || rows.requiresStatementEnd
        if let code = rows.detectedCurrency {
            if let previous = result.detectedCurrency, previous != code { result.issues.append("\(label) uses another currency.") }
            else { result.detectedCurrency = code }
        }
        if rows.rows.isEmpty && rows.issues.isEmpty && !rows.requiresStatementEnd && !result.explicitNoActivity {
            result.issues.append("\(label) has transaction headings but no readable postings.")
        }
        for row in rows.rows {
            if start.map({ row.date < $0 }) == true || printedEnd.map({ row.date > $0 }) == true {
                result.issues.append("\(row.id) falls outside the printed statement period.")
            }
            running[result.rows.count] = balances[row.id]
            result.rows.append(row)
        }
    }
}

extension StructuredStatement {
    /// A matching digest pairs files but cannot establish extraction quality. Check the
    /// selectable layer independently when the normal parser can read it. Scans retain
    /// the same manual review, account and reconciliation rules without doing OCR twice.
    static func corroborate(_ result: inout CardStatementPreview, document: PDFDocument, convention: CardAmountConvention,
                            end: Date?, kind: AccountKind?) throws {
        var pages: [CardPDF.Page] = []
        var remaining = 250_000, extractedBytes = 0
        var partial = false
        for i in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: i) else { throw ProviderError.invalidStatement("The original PDF contains an unreadable page.") }
            if try CardPDF.inspectImages(page) { partial = true }
            let lines = try autoreleasepool { try CardPDF.textLines(page, remainingWords: &remaining) }
            guard lines.count <= 5000, lines.allSatisfy({ $0.text.utf8.count <= 8192 }) else { throw StatementLimits.tableError }
            extractedBytes += lines.reduce(0) { $0 + $1.text.utf8.count }
            guard extractedBytes <= 8 * 1024 * 1024 else { throw StatementLimits.tableError }
            pages.append(CardPDF.Page(number: i + 1, lines: lines))
        }
        let reference = CardStatementImporter.checked(try CardPDF.review(pages: pages, initial: CardStatementPreview(), convention: convention, end: end, accountKind: kind))
        // Text can be a footer over a scan. Require each independently readable field
        // in the extraction, but do not infer that a partial text layer accounts for all rows.
        if (reference.detectedOpeningBalance != nil && result.detectedOpeningBalance != reference.detectedOpeningBalance) ||
            (reference.detectedBalance != nil && result.detectedBalance != reference.detectedBalance) ||
            (reference.detectedStatementEnd != nil && result.detectedStatementEnd != reference.detectedStatementEnd) ||
            (reference.detectedCurrency != nil && result.detectedCurrency != reference.detectedCurrency) ||
            (reference.detectedAccountKind != nil && result.detectedAccountKind != reference.detectedAccountKind) ||
            (reference.detectedAccountSuffix != nil && result.detectedAccountSuffix != reference.detectedAccountSuffix) {
            result.issues.append("Extracted account details, currency, closing date or balances differ from the selectable text of the original PDF.")
        }
        guard reference.canImport, !reference.rows.isEmpty else { return }
        if reference.reconcilesPrintedBalances && !result.reconcilesPrintedBalances {
            result.issues.append("The extraction omitted evidence for the printed opening and closing balances.")
        }
        // Preserve multiplicity and existing row identities. The original selectable
        // spelling is authoritative when the only difference is case or whitespace.
        struct Posting: Hashable { let date: Date; let amount: Decimal; let merchant: String }
        func identity(_ row: CardStatementRow) -> Posting {
            let merchant = row.merchant.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            return Posting(date: row.date, amount: row.amount, merchant: merchant)
        }
        var available: [Posting: [Int]] = [:]
        for i in result.rows.indices.reversed() { available[identity(result.rows[i]), default: []].append(i) }
        for original in reference.rows {
            let key = identity(original)
            guard let i = available[key]?.popLast() else {
                result.issues.append("The extracted tables omit or change a posting independently read from the original PDF. Review both documents or use the native reader.")
                return
            }
            let row = result.rows[i]
            if row.merchant != original.merchant {
                result.rows[i] = CardStatementRow(id: row.id, date: row.date, merchant: original.merchant, amount: row.amount,
                                                  evidence: row.evidence, category: row.category, sourceID: row.sourceID)
            }
        }
        if !partial && available.values.contains(where: { !$0.isEmpty }) {
            result.issues.append("The extraction contains extra postings compared with the readable selectable text of the original PDF.")
        }
    }
}
