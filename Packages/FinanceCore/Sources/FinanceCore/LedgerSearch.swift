import Foundation

/// Narrows the ledger. Every word of the text must match the merchant, category, note,
/// account name or, for a number, the amount's size.
public struct LedgerQuery: Equatable, Sendable {
    public var text: String
    public var accountIDs: Set<String>
    /// Matched by `SpendingCategory.key`.
    public var categories: Set<String>
    /// Inclusive start and exclusive end.
    public var start: Date?
    public var end: Date?
    /// Inclusive bounds on the amount's size, whatever its sign.
    public var minimum: Decimal?
    public var maximum: Decimal?
    public var direction: CategoryRule.Direction?
    public var includesPending: Bool

    public init(text: String = "", accountIDs: Set<String> = [], categories: Set<String> = [], start: Date? = nil, end: Date? = nil,
                minimum: Decimal? = nil, maximum: Decimal? = nil, direction: CategoryRule.Direction? = nil, includesPending: Bool = true) {
        self.text = text
        self.accountIDs = accountIDs
        self.categories = Set(categories.map(SpendingCategory.key))
        self.start = start
        self.end = end
        self.minimum = minimum
        self.maximum = maximum
        self.direction = direction
        self.includesPending = includesPending
    }

    public var isEmpty: Bool { self == LedgerQuery() }

    /// The matching rows, in the ledger's order.
    public func results(in ledger: LedgerSnapshot) -> [LedgerTransaction] {
        let names = Dictionary(ledger.accounts.map { ($0.id, MerchantText.normalized($0.name)) }, uniquingKeysWith: { first, _ in first })
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init).compactMap(Term.init)
        return ledger.transactions.filter { row in
            if !accountIDs.isEmpty, !accountIDs.contains(row.accountID) { return false }
            if !categories.isEmpty, !categories.contains(SpendingCategory.key(row.category)) { return false }
            if let start, row.date < start { return false }
            if let end, row.date >= end { return false }
            if !includesPending, row.isPending { return false }
            switch direction {
            case .outflow?: if row.amount >= 0 { return false }
            case .inflow?: if row.amount <= 0 { return false }
            case nil: break
            }
            let size = abs(row.amount)
            if let minimum, size < minimum { return false }
            if let maximum, size > maximum { return false }
            guard !terms.isEmpty else { return true }
            let haystack = [row.merchant, row.category, row.note ?? ""].map(MerchantText.normalized) + [names[row.accountID] ?? ""]
            return terms.allSatisfy { $0.matches(haystack, amount: size) }
        }
    }

    private struct Term {
        let words: String
        let amount: Decimal?

        init?(_ text: String) {
            words = MerchantText.normalized(text)
            var digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "$€£¥+-"))
            digits.removeAll { $0 == "," }
            let number = digits.allSatisfy { $0.isNumber || $0 == "." } ? Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) : nil
            amount = number.flatMap { $0.isNaN ? nil : $0 }
            if words.isEmpty && amount == nil { return nil }
        }

        func matches(_ haystack: [String], amount size: Decimal) -> Bool {
            if let amount, amount == size { return true }
            return !words.isEmpty && haystack.contains { $0.contains(words) }
        }
    }
}

/// Writes transactions as CSV that spreadsheets open safely.
public enum LedgerCSV {
    public static let header = ["Date", "Account", "Merchant", "Category", "Amount", "Currency", "Status", "Note", "Split of", "Transaction ID"]

    /// RFC 4180 text with CRLF line endings. Dates are local calendar days; amounts are plain numbers.
    /// With `tags`, names by `LedgerTransaction.ledgerKey`, a Tags column follows. Every part of a split has its transaction's tags.
    public static func text(_ rows: [LedgerTransaction], accounts: [FinancialAccount], tags: [TransactionKey: [String]] = [:],
                            calendar: Calendar = .current) -> String {
        let byID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let purpose = rows.contains { $0.economicKind != nil }
        let tagged = !tags.isEmpty
        var lines = [(header + (purpose ? ["Purpose"] : []) + (tagged ? ["Tags"] : [])).map(field).joined(separator: ",")]
        for row in rows {
            let account = byID[row.accountID]
            let day = calendar.dateComponents([.year, .month, .day], from: row.date)
            var amount = row.amount
            let cells = [
                String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0),
                text(account?.name ?? row.accountID), text(row.merchant), text(row.category),
                NSDecimalString(&amount, Locale(identifier: "en_US_POSIX")), account?.currency.uppercased() ?? "",
                row.isPending ? "Pending" : "Posted", text(row.note ?? ""), row.splitParentID ?? "", row.splitParentID == nil ? row.id : "",
            ]
            let names = tagged ? [text((tags[row.ledgerKey] ?? []).joined(separator: "; "))] : []
            lines.append((cells + (purpose ? [row.economicKind?.rawValue ?? ""] : []) + names).map(field).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// UTF-8 with a byte order mark, so spreadsheets don't misread accented names.
    public static func data(_ rows: [LedgerTransaction], accounts: [FinancialAccount], tags: [TransactionKey: [String]] = [:],
                            calendar: Calendar = .current) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(text(rows, accounts: accounts, tags: tags, calendar: calendar).utf8)
    }

    /// Text a spreadsheet could run as a formula starts with a quote instead.
    static func text(_ value: String) -> String {
        guard let first = value.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) else { return value }
        return "'" + value
    }

    static func field(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
