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
    public internal(set) var issues: [String] = []
    public internal(set) var detectedOpeningBalance: Decimal?
    /// Signed from the account holder's perspective, including card debt and overdrafts.
    public internal(set) var detectedBalance: Decimal?
    public internal(set) var detectedStatementEnd: Date?
    public internal(set) var detectedAccountKind: AccountKind?
    /// Last four digits only, when the PDF explicitly labels or masks the account number.
    public internal(set) var detectedAccountSuffix: String?
    /// A yearless posting needs either a printed period or a user-confirmed closing date.
    public internal(set) var requiresStatementEnd = false
    internal var matchedPrintedBalances = false
    internal var explicitNoActivity = false
    /// A printed closing date and both signed balances support the result.
    public var reconcilesPrintedBalances: Bool { matchedPrintedBalances && issues.isEmpty && !requiresStatementEnd }
    public internal(set) var detectedCurrency: String?
    public internal(set) var usedOCR = false
    public var charges: Decimal { rows.reduce(0) { $0 - min(0, $1.amount) } }
    /// All positive postings, including merchant credits and payments.
    public var payments: Decimal { rows.reduce(0) { $0 + max(0, $1.amount) } }
    public var canImport: Bool { issues.isEmpty && (!rows.isEmpty || (explicitNoActivity && reconcilesPrintedBalances)) }

    public func snapshot(account: FinancialAccount, closingBalance: Decimal, balanceDate: Date) throws -> LedgerSnapshot {
        guard canImport else { throw ProviderError.invalidStatement(issues.first ?? "No transactions to import.") }
        guard !account.id.isEmpty, !account.name.isEmpty, !account.currency.isEmpty, !closingBalance.isNaN else {
            throw ProviderError.invalidStatement("Choose an account, currency and statement closing balance.")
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
            result = try CardWorkbook.read(data, convention: convention, end: statementEnd)
        case "csv":
            let rows = try CSVImportProvider.rows(ImportValue.statementText(data))
            result = try CardTable.read(rows, source: "CSV", convention: convention, end: statementEnd)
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
        value.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static let monthName = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\.?"#
    static let namedDay = monthName + #"\s+\d{1,2}"#
    static let reversedNamedDay = #"\d{1,2}\s+"# + monthName
    private static let named = try! NSRegularExpression(pattern: "^(" + monthName + #")\s+(\d{1,2})(?:,?\s+(\d{4}))?$"#, options: .caseInsensitive)
    private static let reversed = try! NSRegularExpression(pattern: #"^(\d{1,2})\s+("# + monthName + #")(?:\s+(\d{4}))?$"#, options: .caseInsensitive)

    static func yearless(_ input: String) -> Bool {
        let parts = input.split(whereSeparator: { $0 == "/" || $0 == "-" })
        if parts.count == 2, parts[0].count <= 2, Int(parts[0]) != nil, Int(parts[1]) != nil { return true }
        guard let named = namedParts(input) else { return false }
        return named.year == nil
    }

    private static func namedParts(_ text: String) -> (month: Int, day: Int, year: Int?)? {
        guard text.utf8.count <= 40, text.contains(where: \.isLetter) else { return nil }
        let s = text as NSString
        let range = NSRange(location: 0, length: s.length)
        let m: NSTextCheckingResult
        let dayIndex: Int, monthIndex: Int
        if let match = named.firstMatch(in: text, range: range) { m = match; monthIndex = 1; dayIndex = 2 }
        else if let match = reversed.firstMatch(in: text, range: range) { m = match; monthIndex = 2; dayIndex = 1 }
        else { return nil }
        let shortMonth = s.substring(with: m.range(at: monthIndex)).prefix(3).lowercased()
        let months = ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"]
        guard let i = months.firstIndex(of: shortMonth), let day = Int(s.substring(with: m.range(at: dayIndex))) else { return nil }
        let year = m.range(at: 3).location == NSNotFound ? nil : Int(s.substring(with: m.range(at: 3)))
        return (i + 1, day, year)
    }

    static func date(_ input: String, end: Date) -> Date? {
        guard !input.isEmpty, input.utf8.count <= 40 else { return nil }
        if let day = ImportValue.day(input) { return day }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let parts = input.split(whereSeparator: { $0 == "/" || $0 == "-" })
        let year = cal.component(.year, from: end)
        if (2...3).contains(parts.count), let month = Int(parts[0]), let day = Int(parts[1]), parts[0].count <= 2 {
            var stampYear = year
            if parts.count == 3 {
                guard let number = Int(parts[2]), parts[2].count == 2 || parts[2].count == 4 else { return nil }
                stampYear = parts[2].count == 4 ? number : (year / 100 * 100) + number
                if parts[2].count == 2 && stampYear > year + 50 { stampYear -= 100 }
            } else if month > cal.component(.month, from: end) || (month == cal.component(.month, from: end) && day > cal.component(.day, from: end)) {
                stampYear -= 1
            }
            return ImportValue.day("\(month)/\(day)/\(stampYear)")
        }
        guard let named = namedParts(input) else { return nil }
        if let year = named.year { return ImportValue.day("\(named.month)/\(named.day)/\(year)") }
        return date("\(named.month)/\(named.day)", end: end)
    }

    static func amount(_ input: String, convention: CardAmountConvention) -> Decimal? {
        guard input.utf8.count <= 128 else { return nil }
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: "−", with: "-")
        var polarity: Int?
        for (suffix, sign) in [("CR", 1), ("DR", -1)] where text.hasSuffix(suffix) {
            polarity = sign
            text = String(text.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        if text.last == "-" || text.last == "+" {
            let sign = text.removeLast()
            guard text.first != "-", text.first != "+", text.first != "(" else { return nil }
            text = String(sign) + text
        }
        text = text.replacingOccurrences(of: #"^([+(\-]?)(?:\$|£|€|USD\s+|CAD\s+|GBP\s+|EUR\s+)"#, with: "$1", options: .regularExpression)
        guard let value = ImportValue.statementAmount(text) else { return nil }
        if let polarity { return polarity > 0 ? abs(value) : -abs(value) }
        return convention == .chargesPositive ? -value : value
    }

    static func category(merchant: String, type: String, supplied: String, amount: Decimal) -> String {
        let label = key(merchant)
        let type = key(type)
        if ["payment", "payments", "card payment", "payment received"].contains(type) ||
            (amount > 0 && ["payment received", "payment thank you", "automatic payment", "autopay payment", "online payment", "payment payment", "payment from", "payment received thank you"].contains(where: { label == $0 || label.hasPrefix($0 + " ") })) {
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
    static let dates = ["transaction date", "trans date", "date", "posting date", "posted date", "post date", "posted"]
    static let merchants = ["merchant", "description", "transaction description", "payee", "name", "memo", "details"]
    static let amounts = ["amount", "transaction amount", "net amount", "amount usd"]
    static let debits = ["debit", "debits", "charge", "charges", "withdrawal", "withdrawals", "purchase", "purchases", "debit amount"]
    static let credits = ["credit", "credits", "payment", "payments", "deposit", "deposits", "credit amount", "payments credits"]
    static func isHeader(_ row: [String]) -> Bool {
        let keys = Set(row.map(CardValues.key))
        return !keys.isDisjoint(with: dates) && !keys.isDisjoint(with: merchants) && !keys.isDisjoint(with: amounts + credits + debits)
    }

    static func location(source: String, rowIndex: Int) -> String { "\(source) row \(rowIndex + 1)" }

    static func read(_ table: [[String]], source: String, convention: CardAmountConvention, end: Date?,
                     excelEpoch: Date? = nil, section: String? = nil, accountKind: AccountKind? = nil) throws -> CardStatementPreview {
        var result = CardStatementPreview()
        guard let header = table.firstIndex(where: isHeader) else {
            result.issues.append("\(source): expected date, merchant or description, and amount or debit/credit columns.")
            return result
        }
        let keys = table[header].map(CardValues.key)
        func index(_ names: [String]) -> Int? { names.compactMap { keys.firstIndex(of: $0) }.first }
        let dateIndex = index(dates)!, merchantIndex = index(merchants)!
        let debitIndex = index(debits), creditIndex = index(credits), amountIndex = index(amounts)
        let category = index(["category", "transaction category"]), id = index(["id", "transaction id", "reference number", "reference id", "fitid"])
        let type = index(["type", "transaction type", "debit credit", "credit debit"]), currency = index(["currency", "currency code"])
        guard Set(keys.filter { !$0.isEmpty }).count == keys.filter({ !$0.isEmpty }).count else {
            result.issues.append("\(source): more than one column has the same header.")
            return result
        }
        // Pre-header titles and account metadata are common. Potential unlabelled postings must be reviewed.
        let anchor = end ?? Date()
        for i in 0..<header where table[i].contains(where: { CardValues.date($0, end: anchor) != nil }) &&
            table[i].contains(where: { CardValues.amount($0, convention: convention) != nil }) {
            result.issues.append("\(source) row \(i+1): possible transaction before the column headers.")
        }
        for i in table.indices where i > header {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            let row = table[i].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            func field(_ index: Int?) -> String { guard let index, row.indices.contains(index) else { return "" }; return row[index] }
            if row.allSatisfy(\.isEmpty) || row.map(CardValues.key) == keys { continue }
            let location = location(source: source, rowIndex: i)
            if end == nil && CardValues.yearless(field(dateIndex)) {
                result.requiresStatementEnd = true
                continue
            }
            var day = CardValues.date(field(dateIndex), end: anchor)
            if day == nil, let excelEpoch, let serial = Double(field(dateIndex)), serial.isFinite, serial >= 61, serial < 200_000 {
                day = Calendar(identifier: .gregorian).date(byAdding: .day, value: Int(serial.rounded(.down)), to: excelEpoch)
            }
            let description = field(merchantIndex)
            let hint = CardValues.key(field(type))
            let debit = field(debitIndex), credit = field(creditIndex)
            var amount: Decimal?
            if !debit.isEmpty || !credit.isEmpty {
                let d = debit.isEmpty ? 0 : CardValues.amount(debit, convention: .signedLedger)
                let c = credit.isEmpty ? 0 : CardValues.amount(credit, convention: .signedLedger)
                if let d, let c, d == 0 || c == 0 { amount = abs(c) - abs(d) }
            } else if let value = CardValues.amount(field(amountIndex), convention: convention) {
                let raw = field(amountIndex).uppercased()
                let debitType = ["debit", "dr", "d", "purchase", "sale", "charge", "fee", "interest charge"].contains(hint)
                let creditType = ["credit", "cr", "c", "payment", "refund", "return", "payment received"].contains(hint)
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
                let code = field(currency).uppercased()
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
            if (accountKind == .checking || accountKind == .savings), kind == "credit" { kind = "deposit" }
            let originalAmount = [debit, credit, field(amountIndex)].filter { !$0.isEmpty }.joined(separator: " / ")
            result.rows.append(CardStatementRow(id: location, date: day, merchant: description, amount: amount,
                evidence: "\(location) · \(field(dateIndex)) · \(originalAmount)",
                category: CardValues.category(merchant: description, type: kind, supplied: field(category), amount: amount),
                sourceID: field(id).isEmpty ? nil : field(id)))
        }
        return result
    }
}
