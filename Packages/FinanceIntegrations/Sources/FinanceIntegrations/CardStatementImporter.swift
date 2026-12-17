import FinanceCore
import Foundation

public enum CardAmountConvention: String, CaseIterable, Sendable {
    /// A positive amount is money received by the account.
    case signedLedger
    /// A positive amount is a purchase and a negative amount is a payment or credit.
    case chargesPositive
}

public struct CardStatementRow: Identifiable, Sendable {
    public let id: String
    public let date: Date
    public let merchant: String
    public let amount: Decimal
    public let evidence: String
    public let category: String
    public let sourceID: String?
}

public enum StatementExtractionSource: Sendable {
    case native, docling, visionDocument
}

public struct CardStatementPreview: Sendable {
    public internal(set) var extractionSource: StatementExtractionSource = .native
    public var usedDocling: Bool { extractionSource == .docling }

    public internal(set) var rows: [CardStatementRow] = []
    /// Problems that block the import until the file is fixed or the choices change.
    public internal(set) var issues: [String] = []
    /// Assumptions to check in the review, such as a date order taken from this Mac's region. They don't block the import.
    public internal(set) var notices: [String] = []
    public internal(set) var detectedOpeningBalance: Decimal?
    /// Signed from the account holder's perspective, including card debt and overdrafts.
    public internal(set) var detectedBalance: Decimal?
    public internal(set) var detectedStatementStart: Date?
    public internal(set) var detectedInstitution: String?
    public internal(set) var detectedStatementEnd: Date?
    public internal(set) var detectedAccountKind: AccountKind?
    /// Last four digits only, when the PDF explicitly labels or masks the account number.
    public internal(set) var detectedAccountSuffix: String?
    /// A yearless posting needs either a printed period or a user-confirmed closing date.
    public internal(set) var requiresStatementEnd = false
    /// Signed ledger balance computed from the opening balance and the rows actually read.
    public internal(set) var calculatedClosingBalance: Decimal?
    internal var verifiedAlternative: CardAmountConvention?
    internal var explicitNoActivity = false
    /// A printed closing date and both signed balances support the result.
    public var reconcilesPrintedBalances: Bool {
        guard let calculatedClosingBalance, calculatedClosingBalance == detectedBalance else { return false }
        return detectedStatementEnd != nil && issues.isEmpty && !requiresStatementEnd
    }

    static let balanceIssue = "The transactions do not reconcile the opening balance with the printed ending balance."
    static let precisionIssue = "Check the amounts against the account currency. Some entries have extra decimal places or exceed the supported range."

    func hasExactAmounts(in currency: String) -> Bool {
        [detectedOpeningBalance, detectedBalance].compactMap { $0 }.allSatisfy {
            CurrencyPrecision.isExact($0, currency: currency)
        } && rows.allSatisfy { CurrencyPrecision.isExact($0.amount, currency: currency) }
    }

    mutating func checkPrintedBalances() {
        guard let opening = detectedOpeningBalance, let closing = detectedBalance, !rows.isEmpty || explicitNoActivity else { return }
        let calculated = rows.reduce(opening) { $0 + $1.amount }
        calculatedClosingBalance = calculated
        if calculated != closing {
            issues.append(Self.balanceIssue)
        }
    }
    public internal(set) var detectedCurrency: String?
    public internal(set) var usedOCR = false
    /// A PDF's comparison with a second reader, when one was run.
    public internal(set) var secondReading: StatementAgreement?
    public var charges: Decimal { rows.reduce(0) { $0 - min(0, $1.amount) } }
    /// All positive postings, including merchant credits and payments.
    public var payments: Decimal { rows.reduce(0) { $0 + max(0, $1.amount) } }
    public var canImport: Bool { issues.isEmpty && (!rows.isEmpty || (explicitNoActivity && reconcilesPrintedBalances)) }

    /// Try the other card convention on the same extracted rows. Negating their sum
    /// would also flip entries fixed by a section, transaction type or CR/DR mark.
    static func reviewingSigns(_ convention: CardAmountConvention, kind: AccountKind?,
                               read: (CardAmountConvention) throws -> Self) throws -> Self {
        var first = try read(convention)
        guard (first.detectedAccountKind ?? kind) == .credit,
              first.calculatedClosingBalance != nil,
              first.detectedStatementEnd != nil, !first.rows.isEmpty else { return first }
        try Task.checkCancellation()
        let other: CardAmountConvention = convention == .signedLedger ? .chargesPositive : .signedLedger
        let alternate = try read(other)
        guard alternate.reconcilesPrintedBalances, first.hasSameSignEvidence(as: alternate) else { return first }
        if !first.reconcilesPrintedBalances {
            first.verifiedAlternative = other
            return first
        }
        // If purchases and payments cancel, both conventions can balance.
        // Only a clearly labelled payment on a row that actually changes sign
        // distinguishes the two readings. Fixed columns do not vote.
        var different = false
        var paymentSigns = Set<Bool>()
        for (a, b) in zip(first.rows, alternate.rows) where a.amount != b.amount {
            different = true
            if CardValues.isCardPayment(CardValues.key(a.merchant)) { paymentSigns.insert(a.amount > 0) }
        }
        guard different else { return first }
        if paymentSigns == [false] {
            first.verifiedAlternative = other
            first.notices.append("The payment is shown as a charge. Check the purchase sign.")
        } else if paymentSigns != [true] {
            first.notices.append("Both purchase signs give the printed balance. Check which rows are purchases and which are credits.")
        }
        return first
    }

    /// When a sign correction requires a new OCR pass, reject a different reading
    /// of the account, period, balances or transactions even if its total also matches.
    func hasSameSignEvidence(as other: Self) -> Bool {
        guard detectedAccountKind == other.detectedAccountKind, detectedInstitution == other.detectedInstitution,
              detectedAccountSuffix == other.detectedAccountSuffix, detectedCurrency == other.detectedCurrency,
              detectedStatementStart == other.detectedStatementStart, detectedStatementEnd == other.detectedStatementEnd,
              detectedOpeningBalance == other.detectedOpeningBalance, detectedBalance == other.detectedBalance,
              rows.count == other.rows.count else { return false }
        return zip(rows, other.rows).allSatisfy { lhs, rhs in
            lhs.date == rhs.date && lhs.sourceID == rhs.sourceID && lhs.merchant == rhs.merchant &&
                abs(lhs.amount) == abs(rhs.amount)
        }
    }

    /// Printed balances take precedence over payment wording and the ratio of purchases to credits.
    /// With both balances present, only a successful re-read can justify switching signs.
    public func suggestedConvention(for kind: AccountKind, reading: CardAmountConvention) -> CardAmountConvention? {
        guard kind == .credit else { return nil }
        if detectedOpeningBalance != nil && detectedBalance != nil {
            return verifiedAlternative == reading ? nil : verifiedAlternative
        }
        guard rows.count >= 2 else { return nil }
        let other: CardAmountConvention = reading == .signedLedger ? .chargesPositive : .signedLedger
        let payments = rows.filter { row in
            let words = Set(CardValues.key(row.merchant).split(separator: " "))
            return words.contains("payment") && (words.contains("thank") || words.contains("autopay") || words.contains("online") ||
                                                 words.contains("received") || words.contains("mobile"))
        }
        if !payments.isEmpty { return payments.allSatisfy { $0.amount < 0 } ? other : nil }
        return rows.filter { $0.amount > 0 }.count * 4 > rows.count * 3 ? other : nil
    }

    public func snapshot(account: FinancialAccount, closingBalance: Decimal, balanceDate: Date) throws -> LedgerSnapshot {
        guard canImport else { throw ProviderError.invalidStatement(issues.first ?? "No transactions to import.") }
        guard !account.id.isEmpty, !account.name.isEmpty, !account.currency.isEmpty, !closingBalance.isNaN else {
            throw ProviderError.invalidStatement("Choose an account, currency and statement closing balance.")
        }
        guard CurrencyPrecision.isExact(closingBalance, currency: account.currency), hasExactAmounts(in: account.currency) else {
            throw ProviderError.invalidStatement(Self.precisionIssue)
        }
        let calendar = Calendar(identifier: .gregorian)
        if let latest = rows.map(\.date).max(), calendar.startOfDay(for: balanceDate) < calendar.startOfDay(for: latest) {
            throw ProviderError.invalidStatement("Choose a statement closing date on or after the latest posting (\(ImportValue.dayString(latest))).")
        }
        if let detectedCurrency, detectedCurrency.caseInsensitiveCompare(account.currency) != .orderedSame {
            throw ProviderError.invalidStatement("This statement uses \(detectedCurrency). Choose an account with the same currency.")
        }
        if let detectedAccountKind, account.kind != detectedAccountKind {
            throw ProviderError.invalidStatement("The statement identifies a \(detectedAccountKind.rawValue) account. Choose a matching account type.")
        }
        if explicitNoActivity && (closingBalance != detectedBalance || detectedStatementEnd.map({ !calendar.isDate($0, inSameDayAs: balanceDate) }) != false) {
            throw ProviderError.invalidStatement("Use the printed date and balance for a statement with no transactions.")
        }
        var updated = account
        // File statements identify a civil day. Importing it twice with different
        // time-picker defaults must not create two closing observations for that day.
        guard let statementDay = ImportValue.day(ImportValue.dayString(balanceDate)) else {
            throw ProviderError.invalidStatement("Choose a valid statement closing date.")
        }
        updated.balance = closingBalance
        updated.asOf = statementDay
        var occurrences: [String: Int] = [:]
        let entries = rows.map { row -> LedgerTransaction in
            let id = ImportValue.statementID(accountID: account.id, date: row.date, merchant: row.merchant,
                                             amount: row.amount, sourceID: extractionSource == .native ? row.sourceID : nil, occurrences: &occurrences)
            return LedgerTransaction(id: id, accountID: account.id, date: row.date, merchant: row.merchant,
                                     amount: row.amount, category: row.category)
        }
        return LedgerSnapshot(accounts: [updated], transactions: entries, balances: [
            AccountBalance(accountID: account.id, date: statementDay, amount: closingBalance)
        ])
    }
}

public enum CardStatementImporter {
    public static func account(name: String, institution: String, kind: AccountKind, currency: String,
                               closingBalance: Decimal, asOf: Date) -> FinancialAccount {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let currency = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return FinancialAccount(id: ImportValue.id("csv", institution.lowercased(), cleanName.lowercased(), currency),
                                name: cleanName, institution: institution, kind: kind, currency: currency,
                                balance: closingBalance, asOf: asOf)
    }

    public static func preview(data: Data, filename: String, convention: CardAmountConvention = .signedLedger,
                               statementEnd: Date? = nil, accountKind: AccountKind? = nil) async throws -> CardStatementPreview {
        try StatementLimits.checkSize(data)
        let result: CardStatementPreview
        switch (filename as NSString).pathExtension.lowercased() {
        case "pdf":
            result = try CardPDF.read(data, convention: convention, end: statementEnd, accountKind: accountKind)
        case "xlsx":
            result = try CardWorkbook.read(data, convention: convention, end: statementEnd, accountKind: accountKind)
        case "csv":
            let rows = try CSVImportProvider.rows(ImportValue.statementText(data))
            result = try CardTable.review(rows, source: "CSV", convention: convention, end: statementEnd, accountKind: accountKind)
        case "xls":
            throw ProviderError.invalidStatement("Open the legacy .xls file in Numbers or Excel and export an Excel Workbook (.xlsx) or CSV.")
        default:
            throw ProviderError.invalidStatement("Choose a PDF, XLSX or CSV statement.")
        }
        return checked(result)
    }

    static func checked(_ result: CardStatementPreview) -> CardStatementPreview {
        var checked = result
        if checked.requiresStatementEnd {
            checked.issues.insert("Choose the statement closing date to determine the year of its postings.", at: 0)
        }
        if !checked.canImport && checked.rows.isEmpty && checked.issues.isEmpty { checked.issues.append("No recognizable transactions were found.") }
        if let currency = checked.detectedCurrency, CurrencyPrecision.isValid(currency),
           !checked.hasExactAmounts(in: currency), !checked.issues.contains(CardStatementPreview.precisionIssue) {
            checked.issues.append(CardStatementPreview.precisionIssue)
        }
        var sourceIDs = Set<String>()
        for row in checked.rows {
            if let id = row.sourceID, !sourceIDs.insert(id).inserted {
                checked.issues.append("\(row.evidence): duplicate transaction ID.")
            }
        }
        return checked
    }
}

enum CardValues {
    static func key(_ value: String) -> String {
        fold(value).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Case, accent and width folding, so “Débit”, “DEBIT” and “debit” match.
    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    // English month-first dates such as “Jan 5, 2026”.
    static let monthName = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\.?"#
    static let namedDay = monthName + #"\s+\d{1,2}"#

    /// Month names and abbreviations in English, German, French, Spanish, Italian, Dutch and Portuguese.
    private static let monthWords = [
        "january jan januar jänner janvier janv enero ene gennaio gen januari janeiro",
        "february feb februar février févr fév febrero febbraio februari fevereiro fev",
        "march mar märz mär mrz mars marzo maart mrt março",
        "april apr avril avr abril abr aprile",
        "may mai mayo maggio mag mei maio",
        "june jun juni juin junio giugno giu junho",
        "july jul juli juillet juil julio luglio lug julho",
        "august aug août agosto ago augustus",
        "september sep sept septembre septiembre setiembre settembre set setembro",
        "october oct oktober okt octobre octubre ottobre ott outubro out",
        "november nov novembre noviembre novembro",
        "december dec dezember dez décembre déc diciembre dic dicembre dezembro"]
    private static let months: [String: Int] = {
        var map: [String: Int] = [:]
        for (index, names) in monthWords.enumerated() {
            for name in names.split(separator: " ") { map[fold(String(name))] = index + 1 }
        }
        return map
    }()
    /// Abbreviations that are also everyday words count as months in PDF text only before a year.
    private static let wordLike = ["set", "out", "ago", "mag", "gen"]
    /// Day-first written dates in PDF text, such as “5 Jan”, “5. März”, “5-janv” or “5 de enero”.
    static let reversedNamedDay: String = {
        let spellings = monthWords.flatMap { $0.split(separator: " ").map(String.init) }
        let names = Set(spellings + spellings.map(fold)).subtracting(wordLike).sorted { $0.count > $1.count }
        let day = #"\d{1,2}(?:\.|er|º)?(?:\s+|[/-])(?:de\s+)?"#
        return "(?:" + day + "(?:" + names.joined(separator: "|") + #")\.?|"# +
            day + "(?:" + wordLike.joined(separator: "|") + #")\.?(?=(?:,?\s+(?:de\s+)?|[/-])\d{2}))"#
    }()
    private static let named = try! NSRegularExpression(pattern: "^(" + monthName + #")\s+(\d{1,2})(?:,?\s+(\d{4}))?$"#, options: .caseInsensitive)
    // Matched against folded text, so the month is plain lowercase letters.
    private static let reversed = try! NSRegularExpression(pattern: #"^(\d{1,2})(?:\.|er|º|°|st|nd|rd|th)?(?:\s+|[/-])(?:de\s+)?([a-z]+)\.?(?:(?:,?\s+(?:de\s+)?|[/-])(\d{4}|\d{2}))?$"#)

    private static func namedParts(_ text: String) -> (month: Int, day: Int, year: Substring?, order: DateOrder)? {
        guard text.utf8.count <= 40, text.contains(where: \.isLetter) else { return nil }
        let parts: [String], order: DateOrder
        if let m = CardPDF.groups(named, in: text) { parts = [m[1], m[2], m[3]]; order = .monthFirst }
        else if let m = CardPDF.groups(reversed, in: fold(text)) { parts = [m[2], m[1], m[3]]; order = .dayFirst }
        else { return nil }
        guard let month = months[fold(parts[0]).filter(\.isLetter)], let day = Int(parts[1]) else { return nil }
        return (month, day, parts[2].isEmpty ? nil : Substring(parts[2]), order)
    }

    private static func digits(_ text: Substring, _ count: ClosedRange<Int>) -> Int? {
        count.contains(text.count) && text.allSatisfy(\.isASCIIDigit) ? Int(text) : nil
    }

    private static func yearFirst(_ text: String) -> (year: Int, month: Int, day: Int)? {
        // Compact ISO dates (20260131), as Dutch bank exports print them.
        if text.count == 8, let year = digits(text.prefix(4), 4...4), (1900...2199).contains(year),
           let month = digits(text.dropFirst(4).prefix(2), 2...2), let day = digits(text.suffix(2), 2...2) {
            return (year, month, day)
        }
        guard let separator = text.first(where: { !$0.isASCIIDigit }), "-/.".contains(separator) else { return nil }
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 3, let year = digits(parts[0], 4...4), let month = digits(parts[1], 1...2),
              let day = digits(parts[2], 1...2) else { return nil }
        return (year, month, day)
    }

    /// Two numbers in printed order, as in 03/04, 3-4-26 or 03.04.2026, and the year if printed.
    private static func numeric(_ text: String) -> (first: Int, second: Int, year: Substring?)? {
        guard let separator = text.first(where: { !$0.isASCIIDigit }), "/-.".contains(separator) else { return nil }
        var parts = text.split(separator: separator, omittingEmptySubsequences: false)
        // A dotted date ends in a dot, with or without a year (31.01. or 31.01.2026), unlike 12.50.
        if separator == "." {
            guard parts.count == 3 else { return nil }
            if parts[2].isEmpty { parts.removeLast() }
        }
        guard (2...3).contains(parts.count), let first = digits(parts[0], 1...2), let second = digits(parts[1], 1...2) else { return nil }
        if parts.count == 3 { guard digits(parts[2], 2...2) != nil || digits(parts[2], 4...4) != nil else { return nil } }
        return (first, second, parts.count == 3 ? parts[2] : nil)
    }

    /// Which readings a numeric date allows. A number above 12 cannot be the month.
    static func orders(_ input: String) -> (monthFirst: Bool, dayFirst: Bool)? {
        guard let parts = numeric(input.trimmingCharacters(in: .whitespaces)) else { return nil }
        return ((1...12).contains(parts.first), (1...12).contains(parts.second))
    }

    /// The order of a date written with a month name: “31 Jan 2026” is day first.
    static func writtenOrder(_ input: String) -> DateOrder? {
        namedParts(input.trimmingCharacters(in: .whitespaces))?.order
    }

    static func yearless(_ input: String) -> Bool {
        if let parts = numeric(input) { return parts.year == nil }
        return namedParts(input).map { $0.year == nil } ?? false
    }

    static func date(_ input: String, end: Date, order: DateOrder = .monthFirst) -> Date? {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.utf8.count <= 40 else { return nil }
        if let parts = yearFirst(text) { return ImportValue.day(year: parts.year, month: parts.month, day: parts.day) }
        if let parts = numeric(text) {
            return order == .dayFirst ? resolve(month: parts.second, day: parts.first, year: parts.year, end: end)
                                      : resolve(month: parts.first, day: parts.second, year: parts.year, end: end)
        }
        guard let named = namedParts(text) else { return nil }
        return resolve(month: named.month, day: named.day, year: named.year, end: end)
    }

    /// A yearless posting belongs to the latest such day on or before the statement end.
    private static func resolve(month: Int, day: Int, year: Substring?, end: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let current = calendar.component(.year, from: end)
        guard let year else {
            let endMonth = calendar.component(.month, from: end)
            let late = month > endMonth || (month == endMonth && day > calendar.component(.day, from: end))
            return ImportValue.day(year: late ? current - 1 : current, month: month, day: day)
        }
        guard let number = Int(year) else { return nil }
        var stamp = year.count == 4 ? number : current / 100 * 100 + number
        if year.count == 2 && stamp > current + 50 { stamp -= 100 }
        return ImportValue.day(year: stamp, month: month, day: day)
    }

    private static let currencyCodes = Set(Locale.commonISOCurrencyCodes.map { $0.uppercased() })
    private static let symbols = #"(?:[A-Z]{1,3}\$|[$€£¥₹₩₽₺₪]|RS\.?|KR\.?|S?FR\.|ZŁ|KČ|[A-Z]{3})"#
    private static let leadingCurrency = try! NSRegularExpression(pattern: "^" + symbols + #"\s*"#)
    private static let trailingCurrency = try! NSRegularExpression(pattern: #"\s*"# + symbols + "$")

    private static func currency(in text: String, _ regex: NSRegularExpression) -> Range<String.Index>? {
        guard text.contains(where: { $0.isLetter || "$€£¥₹₩₽₺₪".contains($0) }),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        let token = text[range].trimmingCharacters(in: .whitespaces)
        guard token.count != 3 || !token.allSatisfy(\.isLetter) || currencyCodes.contains(token) else { return nil }
        return range
    }

    /// Separates a printed amount's digits from its sign, currency (€, £, CHF, ₹, kr, EUR …) and CR/DR marker.
    static func printed(_ input: String) -> (body: String, negative: Bool, polarity: Int?)? {
        guard input.utf8.count <= 128 else { return nil }
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: "−", with: "-")
        var polarity: Int?
        for (suffix, sign) in [("CR", 1), ("DR", -1)] where text.hasSuffix(suffix) {
            polarity = sign
            text = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        var negative = false, signs = 0, currencies = 0
        while let first = text.first, let last = text.last {
            if first == "(" && last == ")" {
                text = String(text.dropFirst().dropLast())
                negative = true
                signs += 1
            } else if first == "-" || first == "+" || last == "-" || last == "+" {
                let sign = first == "-" || first == "+" ? text.removeFirst() : text.removeLast()
                negative = negative || sign == "-"
                signs += 1
            } else if currencies < 2, let range = currency(in: text, leadingCurrency) ?? currency(in: text, trailingCurrency) {
                text.removeSubrange(range)
                currencies += 1
            } else { break }
            text = text.trimmingCharacters(in: .whitespaces)
        }
        guard signs <= 1, let first = text.first, first.isASCIIDigit || first == "." || first == ",",
              text.allSatisfy({ $0.isASCIIDigit || ImportValue.groupMarks.contains($0) }) else { return nil }
        return (text, negative, polarity)
    }

    static func evidence(_ input: String) -> ImportValue.DecimalEvidence {
        printed(input).map { ImportValue.decimalEvidence($0.body) } ?? .none
    }

    /// Without a column's `decimal` mark, a value's own separators decide, and 1,234 keeps its US reading.
    static func amount(_ input: String, convention: CardAmountConvention, decimal: Character? = nil) -> Decimal? {
        guard let printed = printed(input) else { return nil }
        var mark = decimal ?? "."
        if decimal == nil, case .mark(let proven) = ImportValue.decimalEvidence(printed.body) { mark = proven }
        guard let magnitude = ImportValue.number(printed.body, mark: mark) else { return nil }
        let value = printed.negative ? -magnitude : magnitude
        if let polarity = printed.polarity { return polarity > 0 ? abs(value) : -abs(value) }
        return convention == .chargesPositive ? -value : value
    }

    static func isCardPayment(_ label: String) -> Bool {
        let words = Set(label.split(separator: " "))
        guard words.isDisjoint(with: ["reversal", "returned", "reversed", "return", "fee", "failed", "adjustment"]) else { return false }
        return ["payment received", "payment thank you", "automatic payment", "autopay payment", "online payment",
                "payment payment", "payment from", "mobile payment", "payment received thank you"].contains {
            label == $0 || label.hasPrefix($0 + " ")
        }
    }

    static func category(merchant: String, type: String, supplied: String, amount: Decimal, accountKind: AccountKind? = nil) -> String {
        let label = key(merchant)
        let type = key(type)
        if supplied.isEmpty && amount < 0 && label.hasPrefix("interest charged on ") { return "Interest Charges" }
        if accountKind != .checking && accountKind != .savings &&
            (["payment", "payments", "card payment", "payment received"].contains(type) ||
             (amount > 0 && isCardPayment(label))) {
            return "Credit Card Payment"
        }
        let refund = type.contains("refund") || type == "return" || label.contains("refund") || label.contains("merchandise return")
        let classification = supplied.isEmpty ? MerchantCategorizer.category(merchant: merchant, amount: amount) : supplied
        if amount > 0, SpendingCategory.isIncome(classification), refund { return "Refunds" }
        if amount > 0, supplied.isEmpty, classification == "Income", type == "credit" { return "Card credit" }
        return classification
    }
}

enum CardTable {
    static let postedDates = ["posting date", "posted date", "post date", "posted"]
    static let dates = ["transaction date", "trans date", "date"] + postedDates
    static let merchants = ["merchant", "description", "transaction description", "payee", "name", "memo", "details"]
    static let amounts = ["amount", "transaction amount", "net amount", "amount usd"]
    static let debits = ["debit", "debits", "charge", "charges", "withdrawal", "withdrawals", "purchase", "purchases", "debit amount"]
    static let credits = ["credit", "credits", "payment", "payments", "deposit", "deposits", "credit amount", "payments credits"]
    private static let others = ["value date", "balance", "currency", "currency code", "category", "transaction category",
                                 "type", "transaction type", "debit credit", "credit debit", "id"]
    private static let roles = Set(dates + merchants + amounts + debits + credits + others)

    /// German, French, Spanish, Italian, Dutch, Portuguese and UK headers, folded like `CardValues.key`.
    private static let synonyms: [String: String] = {
        let names: [String: [String]] = [
            "transaction date": ["umsatzdatum", "transaktionsdatum", "belegdatum", "kaufdatum", "date operation", "date de l operation",
                                 "date de transaction", "date transaction", "fecha operacion", "fecha de operacion", "fecha de la operacion",
                                 "fecha transaccion", "data operazione", "data dell operazione", "data transazione", "transactiedatum",
                                 "data transacao", "data da transacao", "data operacao", "data da operacao", "data movimento", "data do movimento"],
            "date": ["datum", "fecha", "data"],
            "posting date": ["buchungstag", "buchungsdatum", "buchung", "booking date", "date comptable", "date de comptabilisation",
                             "fecha contable", "data contabile", "data registrazione", "boekdatum", "boekingsdatum", "data lancamento",
                             "data de lancamento", "data do lancamento", "data contabil"],
            "value date": ["valuta", "valutadatum", "wertstellung", "wertstellungsdatum", "date valeur", "date de valeur", "fecha valor",
                           "fecha de valor", "data valuta", "data valore", "rentedatum", "data valor", "data de valor"],
            "merchant": ["handler", "haendler", "commercant", "comercio", "establecimiento", "esercente", "estabelecimento"],
            "description": ["beschreibung", "buchungsbeschreibung", "umsatzbeschreibung", "vorgang verwendungszweck", "libelle",
                            "libelle operation", "libelle de l operation", "intitule", "descripcion", "concepto", "descrizione",
                            "descrizione operazione", "operazione", "omschrijving", "naam omschrijving", "beschrijving", "descricao",
                            "historico", "lancamento", "narrative", "title"],
            "payee": ["auftraggeber empfanger", "auftraggeber empfaenger", "auftraggeber begunstigter", "auftraggeber beguenstigter",
                      "begunstigter zahlungspflichtiger", "beguenstigter zahlungspflichtiger", "zahlungsempfanger", "zahlungsempfaenger",
                      "empfanger", "empfaenger", "begunstigter", "beguenstigter", "beneficiaire", "tiers", "beneficiario", "tegenpartij",
                      "naam tegenpartij", "begunstigde", "favorecido", "counterparty", "counter party"],
            "name": ["auftraggeber", "zahlungspflichtiger", "naam", "nom", "nombre", "nome", "ordenante"],
            "memo": ["verwendungszweck", "mededelingen", "causale", "observaciones", "observacoes", "commentaire"],
            "details": ["buchungstext", "buchungsdetails", "text", "detail", "detail de l ecriture", "detalle", "detalles", "dettagli",
                        "dettaglio", "descrizione estesa", "detalhes"],
            "amount": ["betrag", "umsatz", "montant", "montant de l operation", "montant operation", "importe", "monto", "importo",
                       "bedrag", "valor", "montante"],
            "debit": ["soll", "belastung", "abbuchung", "ausgang", "montant debit", "debe", "cargo", "debito", "addebito", "dare", "af",
                      "debet", "saida", "paid out", "money out"],
            "debits": ["ausgaben", "belastungen", "cargos", "debitos", "addebiti", "uscite", "saidas"],
            "credit": ["haben", "gutschrift", "eingang", "montant credit", "haber", "abono", "credito", "accredito", "avere", "bij",
                       "entrada", "paid in", "money in"],
            "credits": ["gutschriften", "einnahmen", "eingange", "eingaenge", "abonos", "creditos", "ingresos", "accrediti", "entrate", "entradas"],
            "balance": ["saldo", "kontostand", "solde", "saldo nach buchung", "saldo na mutatie", "saldo contable", "saldo contabile"],
            "currency": ["wahrung", "waehrung", "devise", "moneda", "divisa", "munt", "moeda"],
            "category": ["kategorie", "categorie", "categoria"],
            "type": ["umsatzart", "buchungsart", "transaktionsart", "type d operation", "type operation", "tipo", "tipo movimiento",
                     "tipo de movimiento", "tipo operazione", "af bij", "bij af", "soll haben", "tipo transacao", "tipo de transacao"],
            "id": ["identificador"]]
        var map: [String: String] = [:]
        for (role, keys) in names { for key in keys { map[key] = role } }
        return map
    }()
    private static let currencyWords = Set(Locale.commonISOCurrencyCodes.map { $0.lowercased() } + ["euro", "euros", "in"])

    /// The English role name for a header: “Buchungstag” is “posting date” and “Betrag (EUR)” is “amount”.
    static func column(_ text: String) -> String {
        let key = CardValues.key(text)
        if roles.contains(key) { return key }
        if let role = synonyms[key] { return role }
        let unit = text.replacingOccurrences(of: #"\s*[(\[][^)\]]*[)\]]\s*$"#, with: "", options: .regularExpression)
        var words = CardValues.key(unit).split(separator: " ")
        while words.count > 1, let last = words.last, currencyWords.contains(String(last)) { words.removeLast() }
        let stripped = words.joined(separator: " ")
        return roles.contains(stripped) ? stripped : synonyms[stripped] ?? key
    }

    static func isHeader(_ row: [String]) -> Bool {
        let keys = Set(row.map(column))
        return !keys.isDisjoint(with: dates) && !keys.isDisjoint(with: merchants) && !keys.isDisjoint(with: amounts + credits + debits)
    }

    static func location(source: String, rowIndex: Int) -> String { "\(source) row \(rowIndex + 1)" }

    /// The printed opening and closing balances are a separate logical
    /// column. They can resolve a transaction's ambiguous mark and vice versa.
    private static let balanceColumn = -1

    /// One decimal mark per money column. A value such as 1.234,56 or 12,5 proves the mark. A column
    /// that only has values like 1.234 borrows the mark from other columns, then `fallback`, then this Mac's region.
    static func decimalMarks(_ rows: ArraySlice<[String]>, columns: [Int: String], source: String,
                             fallback: Character?, issues: inout [String], notices: inout [String],
                             balances: [String] = []) -> [Int: Character] {
        var proven: [Int: Set<Character>] = [:], unclear: [Int: String] = [:]
        func observe(_ value: String, column: Int) {
            switch CardValues.evidence(value) {
            case .mark(let mark): proven[column, default: []].insert(mark)
            case .ambiguous: unclear[column] = unclear[column] ?? value.trimmingCharacters(in: .whitespaces)
            case .none: break
            }
        }
        for column in columns.keys {
            for row in rows where row.indices.contains(column) { observe(row[column], column: column) }
        }
        var labels = columns
        if !balances.isEmpty {
            labels[balanceColumn] = "balance"
            for value in balances { observe(value, column: balanceColumn) }
        }
        let shared = Set(proven.values.joined())
        let borrowed = (shared.count == 1 ? shared.first : nil) ?? fallback
        var marks: [Int: Character] = [:]
        for (column, name) in labels.sorted(by: { $0.key < $1.key }) {
            let found = proven[column] ?? []
            if found.count == 1 { marks[column] = found.first; continue }
            if found.isEmpty, let borrowed { marks[column] = borrowed; continue }
            let mark = ImportValue.regionDecimal
            if found.count > 1 {
                issues.append("\(source): the \(name) column mixes decimal commas and decimal points.")
            } else if let example = unclear[column] {
                notices.append("\(source): \(name) values such as “\(example)” could use either separator for decimals. Stashed used a decimal \(mark == "," ? "comma" : "point") from this Mac's region; check the amounts.")
            }
            marks[column] = mark
        }
        return marks
    }

    static func review(_ table: [[String]], source: String, convention: CardAmountConvention, end: Date?,
                       accountKind: AccountKind?, excelEpoch: Date? = nil) throws -> CardStatementPreview {
        try CardStatementPreview.reviewingSigns(convention, kind: accountKind) { sign in
            try read(table, source: source, convention: sign, end: end, excelEpoch: excelEpoch, accountKind: accountKind)
        }
    }

    /// `dateOrder` and `decimal` come from a whole document when the table is one part of it.
    static func read(_ table: [[String]], source: String, convention: CardAmountConvention, end: Date?,
                     excelEpoch: Date? = nil, section: String? = nil, accountKind: AccountKind? = nil,
                     dateOrder: DateOrder? = nil, decimal: Character? = nil, headerless: Bool = false) throws -> CardStatementPreview {
        var result = CardStatementPreview()
        guard let header = table.firstIndex(where: isHeader) else {
            guard !headerless, let labelled = unlabelled(table, end: end ?? Date()) else {
                result.issues.append("\(source): expected date, merchant or description, and amount or debit/credit columns. If the file has no column headers, add a first row that names them.")
                return result
            }
            var read = try read([labelled.header] + table, source: source, convention: convention, end: end, excelEpoch: excelEpoch,
                                section: section, accountKind: accountKind, dateOrder: dateOrder, decimal: decimal, headerless: true)
            read.notices.insert("\(source): the file has no column headers. Stashed took column \(labelled.date + 1) as the date, column \(labelled.amount + 1) as the amount and column \(labelled.description + 1) as the description; check the rows.", at: 0)
            return read
        }
        let keys = table[header].map(column)
        func index(_ names: [String]) -> Int? { names.compactMap { keys.firstIndex(of: $0) }.first }
        let preamble = table[..<header]
        let headerLines = preamble.map { $0.filter { !$0.isEmpty }.joined(separator: " ") }
        for line in headerLines { result.readIdentity(line) }
        let statementKind = result.detectedAccountKind ?? accountKind
        let depositAccount = statementKind == .checking || statementKind == .savings
        let periods = headerLines.compactMap(CardPDF.Format.periodText)
        let posted = index(postedDates)
        // Preserve the existing purchase-date semantics for a plain transaction download.
        // A statement window applies to posting dates, including at year boundaries.
        let usePosted = !periods.isEmpty || preamble.contains { row in
            row.first.map { balanceLine($0) != nil } ?? false
        }
        let dateIndex = (usePosted ? posted : nil) ?? index(dates)!, merchantIndexes = merchants.compactMap { keys.firstIndex(of: $0) }
        let debitIndex = index(debits), creditIndex = index(credits), amountIndex = index(amounts)
        let category = index(["category", "transaction category"]), id = index(["id", "transaction id", "reference number", "reference id", "fitid"])
        let type = index(["type", "transaction type", "debit credit", "credit debit"]), currency = index(["currency", "currency code"])
        // Distinct printed headers may share a role (Auftraggeber, Empfänger); the first in role order wins.
        let printed = table[header].map(CardValues.key).filter { !$0.isEmpty }
        guard Set(printed).count == printed.count else {
            result.issues.append("\(source): more than one column has the same header.")
            return result
        }
        let anchor = end ?? Date()
        let body = table[(header + 1)...]
        let order: DateOrder
        if let dateOrder { order = dateOrder } else {
            let columns = keys.indices.filter { dates.contains(keys[$0]) || keys[$0] == "value date" }
            let values = body.flatMap { row in columns.compactMap { row.indices.contains($0) ? row[$0].trimmingCharacters(in: .whitespaces) : nil } }
            let labels = periods.flatMap { [$0.start, $0.end].compactMap { $0 } }
            let decision = DateOrder.decide(values + labels, source: source) { candidate in
                let windows = headerLines.compactMap { CardPDF.Format.periodDays($0, anchor: anchor, order: candidate) }
                guard let last = windows.first?.end ?? end else { return true }
                let start = windows.compactMap(\.start).first
                return body.allSatisfy { row in
                    guard row.indices.contains(dateIndex),
                          let day = CardValues.date(row[dateIndex], end: last, order: candidate) else { return true }
                    return day <= last && start.map { day >= $0 } != false
                }
            }
            order = decision.order
            if let issue = decision.issue { result.issues.append(issue) }
            if let notice = decision.notice { result.notices.append(notice) }
        }
        var money: [Int: String] = [:]
        for column in [amountIndex, debitIndex, creditIndex].compactMap({ $0 }) { money[column] = table[header][column].trimmingCharacters(in: .whitespaces) }
        let balances = preamble.compactMap { row -> String? in
            let cells = row.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard cells.count >= 2, balanceLine(cells[0]) != nil else { return nil }
            return cells.last
        }
        let marks = decimalMarks(body, columns: money, source: source, fallback: decimal,
                                 issues: &result.issues, notices: &result.notices, balances: balances)
        // Pre-header titles and account metadata are common. Potential unlabelled postings must be reviewed.
        for i in 0..<header where table[i].contains(where: { (CardValues.date($0, end: anchor) ?? CardValues.date($0, end: anchor, order: .dayFirst)) != nil }) &&
            table[i].contains(where: { CardValues.amount($0, convention: convention) != nil }) {
            result.issues.append("\(source) row \(i+1): possible transaction before the column headers.")
        }
        summary(preamble, kind: statementKind, order: order, anchor: anchor, decimal: marks[balanceColumn], into: &result)
        for line in headerLines {
            if let period = CardPDF.Format.periodDays(line, anchor: anchor, order: order) {
                if let end = result.detectedStatementEnd, end != period.end {
                    result.issues.append("Conflicting statement dates.")
                } else {
                    result.detectedStatementEnd = period.end
                    if let start = period.start {
                        if start > period.end || result.detectedStatementStart.map({ $0 != start }) == true {
                            result.issues.append("Conflicting statement periods.")
                        } else { result.detectedStatementStart = start }
                    }
                }
            }
        }
        for i in table.indices where i > header {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            let row = table[i].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            func field(_ index: Int?) -> String { guard let index, row.indices.contains(index) else { return "" }; return row[index] }
            if row.allSatisfy(\.isEmpty) || row.map(column) == keys { continue }
            let location = location(source: source, rowIndex: headerless ? i - 1 : i)
            // A bank's own balance line inside the table is not a posting.
            if field(amountIndex).isEmpty, field(debitIndex).isEmpty, field(creditIndex).isEmpty,
               balanceLine(merchantIndexes.lazy.map({ field($0) }).first { !$0.isEmpty } ?? "") != nil { continue }
            if result.detectedStatementEnd == nil && end == nil && CardValues.yearless(field(dateIndex)) {
                result.requiresStatementEnd = true
                continue
            }
            var day = CardValues.date(field(dateIndex), end: result.detectedStatementEnd ?? anchor, order: order)
            if day == nil, let excelEpoch, let serial = Double(field(dateIndex)), serial.isFinite, serial >= 61, serial < 200_000 {
                day = Calendar(identifier: .gregorian).date(byAdding: .day, value: Int(serial.rounded(.down)), to: excelEpoch)
            }
            if let day, let last = result.detectedStatementEnd, day > last || result.detectedStatementStart.map({ day < $0 }) == true {
                result.issues.append("\(location): the posting date falls outside the printed statement period.")
                continue
            }
            // Banks leave the payee blank on fees and interest; the next description column then names the posting.
            let description = merchantIndexes.lazy.map { field($0) }.first { !$0.isEmpty } ?? ""
            let hint = CardValues.key(field(type))
            let debit = field(debitIndex), credit = field(creditIndex)
            var amount: Decimal?
            if !debit.isEmpty || !credit.isEmpty {
                let d = debit.isEmpty ? 0 : CardValues.amount(debit, convention: .signedLedger, decimal: debitIndex.flatMap { marks[$0] })
                let c = credit.isEmpty ? 0 : CardValues.amount(credit, convention: .signedLedger, decimal: creditIndex.flatMap { marks[$0] })
                if let d, let c, d == 0 || c == 0 { amount = abs(c) - abs(d) }
            } else if let value = CardValues.amount(field(amountIndex), convention: convention, decimal: amountIndex.flatMap { marks[$0] }) {
                let raw = field(amountIndex).uppercased()
                let debitType = ["debit", "dr", "d", "purchase", "sale", "charge", "fee", "interest charge",
                                 "s", "soll", "af", "debito", "cargo", "addebito", "dare", "debet"].contains(hint)
                // “Payment” is a credit on a card export but can describe an
                // outgoing bill on checking. Preserve its signed bank amount.
                let creditType = (!depositAccount && hint == "payment") ||
                    ["credit", "cr", "c", "refund", "return", "payment received",
                     "h", "haben", "bij", "credito", "abono", "accredito", "avere"].contains(hint)
                if raw.hasSuffix("CR") || raw.hasSuffix("DR") {
                    if (value > 0 && debitType) || (value < 0 && creditType) {
                        result.issues.append("\(location): the transaction type conflicts with the printed CR/DR amount.")
                        continue
                    }
                    amount = value
                } else if debitType { amount = -abs(value) }
                else if creditType { amount = abs(value) }
                else { amount = CardPDF.sectionAmount(value, raw: raw, section: section) }
            }
            guard let day, !description.isEmpty, let amount, row.dropFirst(keys.count).allSatisfy(\.isEmpty) else {
                result.issues.append("\(location): check the date, description and amount (\(row.filter { !$0.isEmpty }.joined(separator: " · ").prefix(110))).")
                continue
            }
            if !field(currency).isEmpty {
                let code = ["€": "EUR", "£": "GBP", "₹": "INR"][field(currency)] ?? field(currency).uppercased()
                if code.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) == nil ||
                    (result.detectedCurrency != nil && result.detectedCurrency != code) {
                    result.issues.append("\(location): the currency is invalid or differs between transactions.")
                } else { result.detectedCurrency = code }
            }
            var kind = hint
            if kind.isEmpty && amount > 0 {
                if !credit.isEmpty, let creditIndex {
                    kind = ["payment", "payments"].contains(keys[creditIndex]) ? "payment" : "credit"
                } else if field(amountIndex).uppercased().hasSuffix("CR") {
                    kind = "credit"
                }
            }
            if kind.isEmpty { kind = section ?? "" }
            if depositAccount, kind == "credit" { kind = "deposit" }
            let originalAmount = [debit, credit, field(amountIndex)].filter { !$0.isEmpty }.joined(separator: " / ")
            result.rows.append(CardStatementRow(id: location, date: day, merchant: description, amount: amount,
                evidence: "\(location) · \(field(dateIndex)) · \(originalAmount)",
                category: CardValues.category(merchant: description, type: kind, supplied: field(category),
                                               amount: amount, accountKind: statementKind),
                sourceID: field(id).isEmpty ? nil : field(id)))
        }
        result.checkPrintedBalances()
        return result
    }

    /// "Beginning balance as of 11/01/2026" is an opening line and "Ending balance" a closing one.
    static func balanceLine(_ text: String) -> (closing: Bool, date: String?)? {
        let key = CardValues.key(text)
        let closing: Bool
        if ["beginning balance", "opening balance", "previous balance"].contains(where: key.hasPrefix) { closing = false }
        else if ["ending balance", "closing balance", "new balance", "statement balance"].contains(where: key.hasPrefix) { closing = true }
        else { return nil }
        let date = text.range(of: #"\d{1,4}[/.-]\d{1,2}[/.-]\d{2,4}"#, options: .regularExpression).map { String(text[$0]) }
        return (closing, date)
    }

    /// A card's unsigned balance is the amount owed. Explicit ledger signs and
    /// CR/DR marks take precedence, independently of the purchase convention.
    private static func summary(_ rows: ArraySlice<[String]>, kind: AccountKind?, order: DateOrder, anchor: Date,
                                decimal: Character?, into result: inout CardStatementPreview) {
        var opening = Set<Decimal>(), closing = Set<Decimal>(), dates = Set<Date>()
        for row in rows {
            let cells = row.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard cells.count >= 2, let line = balanceLine(cells[0]), let raw = cells.last else { continue }
            let unsignedDebt = (kind == .credit || kind == .loan) && !CardPDF.explicitSign(raw)
            guard let value = CardValues.amount(raw, convention: unsignedDebt ? .chargesPositive : .signedLedger, decimal: decimal) else {
                result.issues.append("Check the printed balance amount.")
                continue
            }
            if line.closing {
                closing.insert(value)
                if let date = line.date, let day = CardValues.date(date, end: anchor, order: order) { dates.insert(day) }
            } else { opening.insert(value) }
        }
        if opening.count > 1 || closing.count > 1 || dates.count > 1 {
            result.issues.append("Conflicting statement balances or closing dates.")
        }
        if opening.count == 1 { result.detectedOpeningBalance = opening.first }
        if closing.count == 1 { result.detectedBalance = closing.first }
        if dates.count == 1 { result.detectedStatementEnd = dates.first }
    }

    /// Column roles for a file with no header row: one column of full dates, one of amounts with cents, and the longest text column.
    /// Two candidate date or amount columns, such as an amount beside a running balance, are not guessed.
    private static func unlabelled(_ table: [[String]], end: Date) -> (header: [String], date: Int, amount: Int, description: Int)? {
        let rows = table.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }.filter { !$0.allSatisfy(\.isEmpty) }
        guard let width = rows.map(\.count).max(), width >= 3 else { return nil }
        func cells(_ column: Int) -> [String] { rows.map { $0.indices.contains(column) ? $0[column] : "" } }
        let dates = (0..<width).filter { column in
            cells(column).allSatisfy { !CardValues.yearless($0) && (CardValues.date($0, end: end) ?? CardValues.date($0, end: end, order: .dayFirst)) != nil }
        }
        let money = (0..<width).filter { column in
            !dates.contains(column) && cells(column).allSatisfy {
                $0.range(of: #"^[-+(]?\s*\p{Sc}?\s*[-+]?\d[\d.,' ]*[.,]\d{2}\)?$"#, options: .regularExpression) != nil
            }
        }
        guard dates.count == 1, money.count == 1 else { return nil }
        let text = (0..<width).filter { $0 != dates[0] && $0 != money[0] }.map { column in
            (column, cells(column).filter { $0.contains(where: \.isLetter) }.reduce(0) { $0 + $1.count })
        }
        guard let description = text.max(by: { $0.1 < $1.1 }), description.1 > 0 else { return nil }
        var header = Array(repeating: "", count: width)
        header[dates[0]] = "date"; header[money[0]] = "amount"; header[description.0] = "description"
        return (header, dates[0], money[0], description.0)
    }
}
