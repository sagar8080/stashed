import Foundation
import FinanceCore
import PDFKit
import Vision

enum CardPDF {
    struct Line {
        let text: String
        let confidence: Float
        let midY: CGFloat
        let fragments: [Fragment]

        func center(of range: NSRange) -> CGFloat? {
            var offset = 0
            var box = CGRect.null
            for part in fragments {
                let length = (part.text as NSString).length
                if NSIntersectionRange(range, NSRange(location: offset, length: length)).length > 0 { box = box.union(part.rect) }
                offset += length + 1
                if offset >= NSMaxRange(range) { break }
            }
            return box.isNull ? nil : box.midX
        }
    }
    struct Fragment {
        let text: String
        let rect: CGRect
        let confidence: Float
    }
    struct Page {
        let number: Int
        let lines: [Line]
        /// Structured tables are keyed by the offset of their first printed row.
        var tables: [Int: [[String]]] = [:]
        var transactionLines: IndexSet = []
    }

    private static let dateToken = Format.dated
    // Thousands groups (1,234.56, 1.234,56, 1'234.50, Indian 1,23,456.78) and exactly two decimals,
    // so a dotted date such as 31.01.26 is never read as an amount.
    private static let number = #"(?:\d{1,3}(?:[,.'’]\d{3})+|\d{1,2}(?:,\d{2})+,\d{3}|\d+)[.,]\d{2}"#
    private static let symbol = #"(?:[$€£¥₹]|R\$)"#
    static let moneyToken = #"(?:\(?(?:[+−-]?\s*"# + symbol + #"?|"# + symbol + #"\s*[+−-]?)\s*"# + number +
        #"(?:\s?(?:[$€£¥₹]|kr\.?|CHF|EUR|USD|GBP|CAD|AUD|INR|SEK|NOK|DKK|BRL))?(?:\)|[+−-])?(?:\s*(?:CR|DR))?)"#
    private static let posting = try! NSRegularExpression(pattern: "^(" + dateToken + ")\\s+(?:(" + dateToken + ")\\s+)?(.+?)\\s+(" + moneyToken + ")$", options: .caseInsensitive)
    static let merchantPrefix = try! NSRegularExpression(pattern: "^" + dateToken + "\\s+(?:" + dateToken + "\\s+)?(.+)$", options: .caseInsensitive)
    static let financialAmounts = try! NSRegularExpression(pattern: #"(?<!\S)"# + moneyToken + #"(?=\s|$)"#, options: .caseInsensitive)
    static let extraAmount = try! NSRegularExpression(pattern: #"(?:^|\s)"# + symbol + #"?[+−-]?"# + number + #"(?:\s|$)"#)
    private static let amountEnd = try! NSRegularExpression(pattern: moneyToken + "$", options: .caseInsensitive)
    private static let startsDated = try! NSRegularExpression(pattern: "^(?:" + dateToken + #"|\d{1,4}[/\-]\d{1,2})(?=\s|$)"#, options: .caseInsensitive)
    private static let words = try! NSRegularExpression(pattern: #"\S+"#)

    static func read(_ data: Data, convention: CardAmountConvention, end: Date?, accountKind: AccountKind? = nil, wordBudget: Int = 250_000) throws -> CardStatementPreview {
        guard let document = PDFDocument(data: data), !document.isLocked else {
            throw ProviderError.invalidStatement("Open the PDF in Preview, unlock it if necessary, and export a readable copy.")
        }
        guard (1...150).contains(document.pageCount) else { throw ProviderError.invalidStatement("Choose a PDF with 1–150 pages.") }
        var result = CardStatementPreview()
        var pages: [Page] = []
        var extractedBytes = 0
        var remainingWords = wordBudget
        for i in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: i) else { result.issues.append("Page \(i+1) could not be opened."); continue }
            let hasScannedLayer = try inspectImages(page)
            var lines = try autoreleasepool { try textLines(page, remainingWords: &remainingWords) }
            try validate(lines)
            let hasHeading = lines.contains { activityHeading(CardValues.key($0.text)) }
            let hasRows = lines.contains { groups(posting, in: $0.text) != nil }
            let sparse = lines.map(\.text).joined(separator: " ").count < 32
            if sparse || hasScannedLayer || (hasHeading && !hasRows) {
                do {
                    let scanned = try autoreleasepool { try recognize(page) }
                    if !scanned.isEmpty {
                        let textCount = lines.filter { groups(posting, in: $0.text) != nil }.count
                        let scanCount = scanned.filter { groups(posting, in: $0.text) != nil }.count
                        if sparse || (hasScannedLayer && !hasRows) || scanCount > textCount {
                            lines = scanned
                            result.usedOCR = true
                        }
                    } else if sparse || (hasScannedLayer && !hasRows) { result.issues.append("Page \(i+1) contains no readable text. Export a searchable PDF or CSV.") }
                } catch let error as ProviderError { throw error }
                catch { result.issues.append("Page \(i+1) could not be read with on-device text recognition. Export a searchable PDF or CSV.") }
            }
            if lines.contains(where: { transactionHeading(CardValues.key($0.text)) }),
               !lines.contains(where: { groups(posting, in: $0.text) != nil }),
               !lines.contains(where: { Format.noActivity(CardValues.key($0.text)) }) {
                result.issues.append("Page \(i+1) has transaction headings without readable postings. Check the original or export as CSV.")
            }
            extractedBytes += lines.reduce(0) { $0 + $1.text.utf8.count }
            guard extractedBytes <= 8 * 1024 * 1024 else { throw StatementLimits.tableError }
            pages.append(Page(number: i+1, lines: lines))
        }
        return try review(pages: pages, initial: result, convention: convention, end: end, accountKind: accountKind)
    }

    static func review(pages: [Page], initial: CardStatementPreview, convention: CardAmountConvention,
                       end: Date?, accountKind: AccountKind?) throws -> CardStatementPreview {
        var result = initial
        let dateReference = end ?? Date()
        let (order, mark) = formats(pages, end: end, issues: &result.issues, notices: &result.notices)
        var statementStart: Date?
        var rawOpening: String?
        var rawClosing: String?
        var hasIssuerSite = false, hasCreditLine = false, hasDollarTerms = false
        for page in pages {
            try Task.checkCancellation()
            for (offset, line) in page.lines.enumerated() where !page.transactionLines.contains(offset) {
                let key = CardValues.key(line.text)
                if offset < 10 { result.readIdentity(line.text) }
                if page.number <= 2 {
                    if key.hasPrefix("total credit line ") || key.hasPrefix("cash credit line ") { hasCreditLine = true }
                    if line.text.lowercased().split(whereSeparator: \.isWhitespace).contains("www.bankofamerica.com") { hasIssuerSite = true }
                    if key.contains("in u s dollars") { hasDollarTerms = true }
                }
                if Format.noActivity(key) { result.explicitNoActivity = true }
                if let suffix = Format.accountSuffix(line.text) {
                    if let prior = result.detectedAccountSuffix, prior != suffix {
                        result.issues.append("Page \(page.number) identifies another account number. Import one account statement at a time.")
                    } else { result.detectedAccountSuffix = suffix }
                }
                if let kind = Format.accountKind(key) {
                    if let prior = result.detectedAccountKind, prior != kind {
                        result.issues.append("Page \(page.number) names another account type. Import one account statement at a time.")
                    } else { result.detectedAccountKind = kind }
                }
                let opening = Format.openingFields(line.text), closing = Format.closingFields(line.text)
                var period = Format.periodDays(line.text, anchor: dateReference, order: order)
                if let closing, !CardValues.yearless(closing[1]), let day = CardValues.date(closing[1], end: dateReference, order: order) { period = (nil, day) }
                if let period {
                    if let prior = result.detectedStatementEnd, prior != period.end {
                        result.issues.append("Page \(page.number) has a different statement closing date. Import one statement at a time.")
                    } else { result.detectedStatementEnd = period.end }
                    if let start = period.start {
                        if start > period.end || (statementStart != nil && statementStart != start) {
                            result.issues.append("Page \(page.number) has inconsistent statement periods. Import one statement at a time.")
                        } else { statementStart = start }
                    }
                }
                if let opening {
                    if let previous = rawOpening, CardValues.amount(previous, convention: .signedLedger, decimal: mark) != CardValues.amount(opening[2], convention: .signedLedger, decimal: mark) {
                        result.issues.append("Page \(page.number) lists another opening balance. Import one statement at a time.")
                    } else { rawOpening = opening[2] }
                }
                if let closing {
                    if let previous = rawClosing, CardValues.amount(previous, convention: .signedLedger, decimal: mark) != CardValues.amount(closing[2], convention: .signedLedger, decimal: mark) {
                        result.issues.append("Page \(page.number) lists a different closing balance. Import one statement at a time.")
                    } else { rawClosing = closing[2] }
                }
                if let match = line.text.range(of: #"(?i)^(?:statement currency|billing currency|currency)\s*:?\s*[A-Z]{3}$"#, options: .regularExpression) {
                    let code = String(line.text[match].suffix(3)).uppercased()
                    if let prior = result.detectedCurrency, prior != code { result.issues.append("Page \(page.number) uses another statement currency.") }
                    else { result.detectedCurrency = code }
                }
            }
        }
        // Require the issuer's site and card-specific summary together. Neither
        // a merchant name nor a dollar sign identifies a U.S. credit card.
        if hasIssuerSite && hasCreditLine, rawOpening != nil, rawClosing != nil {
            if result.detectedAccountKind == nil { result.detectedAccountKind = .credit }
            if result.detectedAccountKind == .credit {
                if result.detectedInstitution == nil { result.detectedInstitution = "Bank of America" }
                if result.detectedCurrency == nil, hasDollarTerms, rawClosing?.contains("$") == true {
                    result.detectedCurrency = "USD"
                }
            }
        }
        result.detectedStatementStart = statementStart
        let anchor = result.detectedStatementEnd ?? end
        let kind = result.detectedAccountKind ?? accountKind
        // Different products can share an issuer's template. Never prefill an unknown
        // unsigned balance as a liability. A user can supply the actual signed balance.
        let isLiability = kind == .credit || kind == .loan
        let balanceConvention: CardAmountConvention = isLiability ? .chargesPositive : .signedLedger
        let opening = kind == nil ? nil : rawOpening.flatMap { CardValues.amount($0, convention: balanceConvention, decimal: mark) }
        result.detectedOpeningBalance = opening
        result.detectedBalance = kind == nil ? nil : rawClosing.flatMap { CardValues.amount($0, convention: balanceConvention, decimal: mark) }
        if let detected = result.detectedAccountKind, let accountKind, detected != accountKind {
            result.issues.append("The PDF identifies a \(detected.rawValue) account. Choose a matching account type.")
        }
        return try CardStatementPreview.reviewingSigns(convention, kind: kind) { sign in
            var reading = result
            try readPostings(pages, into: &reading, convention: sign, balanceConvention: balanceConvention,
                             kind: kind, anchor: anchor, order: order, mark: mark)
            return reading
        }
    }

    private static func readPostings(_ pages: [Page], into result: inout CardStatementPreview,
                                     convention: CardAmountConvention, balanceConvention: CardAmountConvention,
                                     kind: AccountKind?, anchor: Date?, order: DateOrder, mark: Character?) throws {
        let dateReference = anchor ?? Date()
        let statementStart = result.detectedStatementStart
        let isLiability = kind == .credit || kind == .loan
        var runningBalances: [Int: RunningBalance] = [:]
        var inActivity = false
        var section: String?
        var columns: Columns?
        var postingDates = PostingDates()
        var unrecognizedColumns = false
        for page in pages {
            try Task.checkCancellation()
            var endOfTable = 0
            var tableNumber = 0
            for (offset, line) in page.lines.enumerated() {
                if offset < endOfTable { continue }
                if let table = page.tables[offset] {
                    tableNumber += 1
                    endOfTable = offset + table.count
                    let label = "Page \(page.number), table \(tableNumber)"
                    try StructuredStatement.read(table, label: label, section: section, accountKind: kind,
                        convention: convention, anchor: anchor, start: statementStart, printedEnd: result.detectedStatementEnd,
                        order: order, mark: mark, result: &result, running: &runningBalances)
                    continue
                }
                let text = line.text
                let location = "Page \(page.number), line \(offset + 1)"
                let key = CardValues.key(text)
                // Period spans and dated balance headers can resemble postings.
                if Format.periodDays(text, anchor: dateReference, order: order) != nil || Format.openingFields(text) != nil || Format.closingFields(text) != nil { continue }
                if let parts = groups(posting, in: text) {
                    if result.extractionSource != .native {
                        result.issues.append("\(location): a possible posting was extracted outside the transaction tables. Compare the original PDF or use the native reader.")
                        continue
                    }
                    let stamp = postingDates.stamp(parts)
                    if anchor == nil && CardValues.yearless(stamp) { result.requiresStatementEnd = true; continue }
                    guard !unrecognizedColumns, let date = CardValues.date(stamp, end: dateReference, order: order),
                          let values = amounts(parts, line: line, columns: columns, convention: convention, balanceConvention: balanceConvention,
                                               section: section, decimal: mark) else {
                        result.issues.append("\(location): check the date and amount columns in “\(text.prefix(105))”.")
                        continue
                    }
                    if let closingDay = result.detectedStatementEnd, date > closingDay || (statementStart.map { date < $0 } ?? false) {
                        result.issues.append("\(location): the posting date falls outside the printed statement period.")
                        continue
                    }
                    if line.confidence < 0.45 { result.issues.append("\(location): text recognition was uncertain. Check the original or export to CSV.") }
                    let amount = values.amount
                    if let observed = values.runningBalance {
                        runningBalances[result.rows.count] = RunningBalance(value: observed, mayInferSign: values.mayInferSign)
                    }
                    let merchant = postingDates.description(values.merchant)
                    let bankDeposit = !isLiability && section == "credit"
                    let category = CardValues.category(merchant: merchant, type: bankDeposit ? "deposit" : section ?? "",
                                                       supplied: "", amount: amount, accountKind: kind)
                    result.rows.append(CardStatementRow(id: location, date: date, merchant: merchant, amount: amount,
                                                        evidence: "\(location) · \(text)", category: category, sourceID: nil))
                    continue
                }
                if activityHeading(key) {
                    inActivity = true
                    if key.contains("date") {
                        postingDates.readHeader(key, previous: offset > 0 ? CardValues.key(page.lines[offset - 1].text) : nil)
                        columns = Columns(line)
                        unrecognizedColumns = columns == nil && (key.contains("balance") || key.contains("withdrawal") || key.contains("debit") || key.contains("credit") || key.contains("deposit"))
                    } else {
                        section = Format.section(key)
                        if (kind == .checking || kind == .savings) && section == "payment" {
                            // A bank's payments section can contain signed bills.
                            // Do not apply the credit-card payment convention.
                            section = nil
                        }
                        columns = nil
                        unrecognizedColumns = false
                    }
                    continue
                }
                if summaryHeading(key) {
                    inActivity = false
                    columns = nil
                    postingDates = PostingDates()
                    unrecognizedColumns = false
                    section = nil
                    continue
                }
                if inActivity, kind == .credit, Format.cardSummaryAmount(text) { continue }
                if key.hasPrefix("total ") || key.hasPrefix("subtotal ") { continue }
                let dated = groups(startsDated, in: text) != nil
                if (inActivity && (dated || groups(amountEnd, in: text) != nil)) || (dated && groups(amountEnd, in: text) != nil) {
                    result.issues.append("\(location): could not identify a complete transaction in “\(text.prefix(105))”.")
                }
            }
        }
        if !runningBalances.isEmpty { checkRunningBalances(&result, running: runningBalances, opening: result.detectedOpeningBalance) }
        if kind == .credit {
            // An issuer may print its entire interest schedule, including unused products.
            result.rows.removeAll { $0.amount == 0 && CardValues.key($0.merchant).hasPrefix("interest charged on ") }
        }
        result.checkPrintedBalances()
        if result.explicitNoActivity && !result.rows.isEmpty {
            result.issues.append("The statement reports both no activity and dated postings. Import one account statement at a time.")
        }
    }

    /// One date order and one decimal mark for the whole statement, so no posting is read differently
    /// from another. Periods, balances, postings and table date columns all count as evidence.
    private static func formats(_ pages: [Page], end: Date?, issues: inout [String], notices: inout [String]) -> (order: DateOrder, mark: Character?) {
        var dates: [String] = [], postings: [String] = [], periods: [(start: String?, end: String)] = []
        var postingDates = PostingDates()
        var marks: [Character: Int] = [:]
        func money(_ raw: String) {
            if case .mark(let mark) = CardValues.evidence(raw) { marks[mark, default: 0] += 1 }
        }
        for page in pages {
            var tableLines = IndexSet()
            for (offset, table) in page.tables {
                tableLines.insert(integersIn: offset..<offset + table.count)
                let cells = StructuredStatement.dateCells(table)
                postings += cells.postings
                dates += cells.other
            }
            for (offset, line) in page.lines.enumerated() where !tableLines.contains(offset) {
                if let period = Format.periodText(line.text) {
                    periods.append(period)
                    dates += [period.start, period.end].compactMap { $0 }
                }
                let balanceFields = [Format.openingFields(line.text), Format.closingFields(line.text)].compactMap { $0 }
                for fields in balanceFields {
                    dates.append(fields[1])
                    money(fields[2])
                }
                if !balanceFields.isEmpty { continue }
                if let parts = groups(posting, in: line.text) {
                    // Both dates inform day/month order, but only the posting date
                    // must be in the statement window.
                    let stamp = postingDates.stamp(parts)
                    postings.append(stamp)
                    if !parts[2].isEmpty { dates.append(stamp == parts[1] ? parts[2] : parts[1]) }
                    money(parts[4])
                } else {
                    let key = CardValues.key(line.text)
                    if key.contains("date"), activityHeading(key) { postingDates.readHeader(key, previous: offset > 0 ? CardValues.key(page.lines[offset - 1].text) : nil) }
                    else if summaryHeading(key) { postingDates = PostingDates() }
                }
            }
        }
        if marks.count > 1 { issues.append("The statement mixes decimal commas and decimal points. Compare the PDF or export the transactions as CSV.") }
        let mark: Character? = marks.isEmpty ? nil : (marks["."] ?? 0) >= (marks[","] ?? 0) ? "." : ","
        // An order that puts a posting outside the printed period is ruled out.
        let decision = DateOrder.decide(dates + postings, source: "The statement") { order in
            let windows = periods.compactMap { period -> (start: Date?, end: Date)? in
                guard let last = CardValues.date(period.end, end: end ?? .now, order: order) else { return nil }
                return (period.start.flatMap { CardValues.date($0, end: last, order: order) }, last)
            }
            guard let close = windows.map(\.end).max() ?? end else { return true }
            let open = windows.compactMap(\.start).min().map(ImportValue.dayString), last = ImportValue.dayString(close)
            return postings.allSatisfy { value in
                guard let day = CardValues.date(value, end: close, order: order).map(ImportValue.dayString) else { return true }
                return day <= last && open.map { day >= $0 } != false
            }
        }
        if let issue = decision.issue { issues.append(issue) }
        if let notice = decision.notice { notices.append(notice) }
        return (decision.order, mark)
    }

    // Heading words beyond English, after `CardValues.key` folding.
    static let headingDates = ["datum", "fecha", "data", "buchungstag", "wertstellung", "valuta"]
    static let headingNames = ["beschreibung", "verwendungszweck", "buchungstext", "vorgang", "libelle", "descripcion", "concepto",
                               "descrizione", "operazione", "omschrijving", "descricao", "historico", "lancamento"]
    static let headingAmounts = ["betrag", "umsatz", "montant", "importe", "importo", "bedrag", "valor"]
    private static let headingMoney = headingAmounts + ["soll", "haben", "saldo", "solde", "debit", "credit", "cargo", "abono",
                                                        "dare", "avere", "af", "bij", "debito", "credito"]

    /// English heading words match inside longer words, as before. Other languages match whole
    /// words, or compounds such as “Buchungsdatum” for words of five or more letters.
    static func mentions(_ key: String, english: [String], other: [String]) -> Bool {
        if english.contains(where: key.contains) { return true }
        let words = key.split(separator: " ")
        return other.contains { $0.count >= 5 ? key.contains($0) : words.contains(Substring($0)) }
    }

    private static func transactionHeading(_ key: String) -> Bool {
        mentions(key, english: ["date"], other: headingDates) && mentions(key, english: ["amount"], other: headingAmounts) &&
            mentions(key, english: ["description", "merchant"], other: headingNames)
    }

    private static func summaryHeading(_ key: String) -> Bool {
        if ["account summary", "payment information", "interest charge calculation", "interest charges calculation", "interest rate", "rewards summary", "fees and interest totals", "important information", "how to avoid paying interest"].contains(where: key.hasPrefix) { return true }
        if ["payment coupon", "payment slip", "balance summary", "new balance summary", "year to date totals", "totals year to date"].contains(key) { return true }
        return key.hasSuffix(" totals year to date") && key.dropLast(" totals year to date".count).count == 4 &&
            key.prefix(4).allSatisfy(\.isASCIIDigit)
    }

    private static func activityHeading(_ key: String) -> Bool {
        if Format.section(key) != nil { return true }
        if ["transaction activity", "account activity", "transactions", "transaction detail", "transaction details", "transaction history"].contains(key) { return true }
        let identity = mentions(key, english: ["description", "merchant", "details", "transaction", "particulars"], other: headingNames)
        let money = mentions(key, english: ["amount", "debit", "credit", "deposit", "withdrawal", "balance"], other: headingMoney)
        return mentions(key, english: ["date"], other: headingDates) && identity && money
    }

    static func groups(_ regex: NSRegularExpression, in value: String) -> [String]? {
        let s = value as NSString
        guard let m = regex.firstMatch(in: value, range: NSRange(location: 0, length: s.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : s.substring(with: m.range(at: $0)) }
    }

    private static func validate(_ lines: [Line]) throws {
        guard lines.count <= 5000, lines.allSatisfy({ $0.text.utf8.count <= 8192 }) else { throw StatementLimits.tableError }
    }

    static func textLines(_ page: PDFPage, remainingWords: inout Int) throws -> [Line] {
        guard page.numberOfCharacters <= 100_000 else { throw StatementLimits.tableError }
        guard let raw = page.string, !raw.isEmpty else { return [] }
        let text = raw as NSString
        guard text.length <= 100_000 else { throw ProviderError.invalidStatement("A PDF page contains too much text. Export the transaction table as CSV.") }
        let range = NSRange(location: 0, length: text.length)
        let count = words.numberOfMatches(in: raw, range: range)
        guard count <= 12_000, count <= remainingWords else { throw StatementLimits.tableError }
        remainingWords -= count
        let fragments = words.matches(in: raw, range: range).compactMap { match -> Fragment? in
            guard let rect = page.selection(for: match.range)?.bounds(for: page), !rect.isEmpty, !rect.isInfinite else { return nil }
            return Fragment(text: text.substring(with: match.range), rect: rect, confidence: 1)
        }
        return lines(fragments)
    }

    private static func lines(_ fragments: [Fragment]) -> [Line] {
        let sorted = fragments.sorted { $0.rect.midY > $1.rect.midY }
        var grouped: [[Fragment]] = []
        for item in sorted {
            if let last = grouped.last?.first, abs(last.rect.midY - item.rect.midY) < min(last.rect.height, item.rect.height) * 0.48 {
                grouped[grouped.count - 1].append(item)
            } else { grouped.append([item]) }
        }
        return grouped.map { row in
            let items = row.sorted { $0.rect.minX < $1.rect.minX }
            return Line(text: items.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces),
                        confidence: items.map(\.confidence).min() ?? 1, midY: items.first?.rect.midY ?? 0, fragments: items)
        }
    }

    /// Some issuers add a selectable footer over a scanned transaction table.
    static func inspectImages(_ page: PDFPage) throws -> Bool {
        guard var dictionary = page.pageRef?.dictionary else { return false }
        var resources: CGPDFDictionaryRef?
        for _ in 0..<10 {
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources) { break }
            var parent: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent), let parent else { break }
            dictionary = parent
        }
        guard let resources else { return false }
        var pending = [resources]
        var visited = Set<CGPDFDictionaryRef>()
        var remainingPixels = 128_000_000
        var objectsVisited = 0
        var tooLarge = false
        var hasScan = false
        while let group = pending.popLast() {
            guard visited.insert(group).inserted else { continue }
            var objects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(group, "XObject", &objects), let objects else { continue }
            CGPDFDictionaryApplyBlock(objects, { _, object, _ in
                objectsVisited += 1
                guard objectsVisited <= 4000 else { tooLarge = true; return false }
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                      let entry = CGPDFStreamGetDictionary(stream) else { return true }
                var width = 0, height = 0
                if CGPDFDictionaryGetInteger(entry, "Width", &width), CGPDFDictionaryGetInteger(entry, "Height", &height) {
                    guard width > 0, height > 0, width <= remainingPixels / height else { tooLarge = true; return false }
                    remainingPixels -= width * height
                    if width >= 520 && height >= 400 { hasScan = true }
                } else {
                    var nested: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(entry, "Resources", &nested), let nested { pending.append(nested) }
                }
                return true
            }, nil)
            guard !tooLarge else { throw ProviderError.invalidStatement("A PDF page is too complex to read. Export a lower-resolution copy or CSV.") }
        }
        return hasScan
    }

    static func renderedImage(_ page: PDFPage) throws -> CGImage {
        guard let ref = page.pageRef else { throw ProviderError.invalidStatement("Unable to render PDF page.") }
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else { throw ProviderError.invalidStatement("Empty PDF page.") }
        let scale = min(3, 3000 / max(bounds.width, bounds.height))
        let width = max(1, Int((bounds.width * scale).rounded())), height = max(1, Int((bounds.height * scale).rounded()))
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ProviderError.invalidStatement("Unable to render PDF page.")
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(canvas)
        // CGPDF's drawing transform centers a page at native point size when the destination
        // is larger. Scale the bitmap CTM explicitly so small statement type is legible.
        context.scaleBy(x: CGFloat(width) / bounds.width, y: CGFloat(height) / bounds.height)
        context.concatenate(ref.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: bounds.size),
                                                   rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(ref)
        guard let image = context.makeImage() else { throw ProviderError.invalidStatement("Unable to render PDF page.") }
        return image
    }

    private static func recognize(_ page: PDFPage) throws -> [Line] {
        let image = try renderedImage(page)
        func read(_ level: VNRequestTextRecognitionLevel) throws -> [Line] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            request.usesLanguageCorrection = false
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            var fragments: [Fragment] = []
            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first else { continue }
                let string = candidate.string
                guard string.utf8.count <= 8192 else { throw StatementLimits.tableError }
                let matches = words.matches(in: string, range: NSRange(string.startIndex..., in: string))
                guard fragments.count + matches.count <= 12_000 else { throw StatementLimits.tableError }
                // Vision sometimes returns a whole row as one observation. Word boxes
                // retain the distinction between an empty debit cell and an empty credit cell.
                let items: [Fragment] = matches.compactMap { match in
                    guard let range = Range(match.range, in: string),
                          let word = try? candidate.boundingBox(for: range) else { return nil }
                    return Fragment(text: String(string[range]), rect: word.boundingBox, confidence: candidate.confidence)
                }
                if items.count > 1, items.count == matches.count,
                   zip(items, items.dropFirst()).allSatisfy({ $0.rect.midX < $1.rect.midX }) {
                    fragments.append(contentsOf: items)
                } else {
                    fragments.append(Fragment(text: string, rect: observation.boundingBox, confidence: candidate.confidence))
                }
            }
            let result = lines(fragments)
            try validate(result)
            return result
        }
        let primary = try read(.accurate)
        let incomplete = primary.indices.filter { groups(startsDated, in: primary[$0].text) != nil && groups(posting, in: primary[$0].text) == nil }
        guard !incomplete.isEmpty else { return primary }
        // The character-level recognizer can recover digits that the language model
        // misreads. Require a complete posting at the same location with the same date.
        let secondary = try read(.fast)
        var result = primary
        for i in incomplete {
            let date = primary[i].text.split(separator: " ").first
            let candidates = secondary.filter {
                abs($0.midY - primary[i].midY) < 0.005 && $0.text.split(separator: " ").first == date &&
                groups(posting, in: $0.text) != nil
            }
            if candidates.count == 1 { result[i] = candidates[0] }
        }
        return result
    }
}
