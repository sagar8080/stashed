import Foundation

/// What Stashed reads from a receipt's text. Receipt text is untrusted: item lines require exact reconciliation to a printed total.
public struct Receipt: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public let name: String
        public let amount: Decimal
        public var category: String?
        public init(name: String, amount: Decimal, category: String? = nil) {
            self.name = name
            self.amount = amount
            self.category = category
        }
    }
    public func reviewed(_ lines: [Item], currency: String) -> Receipt? {
        guard let total, total > 0, (1...200).contains(lines.count),
              lines.allSatisfy({ line in
                  !line.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && line.name.count <= 80 &&
                  line.amount > 0 && line.amount <= total && CurrencyPrecision.isExact(line.amount, currency: currency) &&
                  !(line.category ?? "").isEmpty && (line.category ?? "").count <= 80
              }), lines.reduce(Decimal.zero, { $0 + $1.amount }) == total else { return nil }
        var result = self
        result.items = lines
        return result
    }

    public func split(for charge: Decimal, currency: String) -> [SplitLine]? {
        guard let items, reviewed(items, currency: currency) != nil, total == -charge else { return nil }
        let lines = items.map { SplitLine(category: $0.category ?? "", amount: -$0.amount) }
        return SplitLine.isValid(lines, total: charge, currency: currency) ? lines : nil
    }

    public var items: [Item]?
    public var merchant: String?
    public var total: Decimal?
    public var date: Date?

    public init(merchant: String? = nil, total: Decimal? = nil, date: Date? = nil) {
        self.merchant = merchant
        self.total = total
        self.date = date
    }
}

public enum ReceiptParser {
    /// Reads recognized lines, top to bottom. Slashed dates are read month first unless the
    /// first number can only be a day.
    public static func parse(lines: [String], calendar: Calendar = .current) -> Receipt {
        let lines = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var receipt = Receipt(merchant: merchant(lines), total: total(lines), date: lines.lazy.compactMap { date(in: $0, calendar: calendar) }.first)
        if let total = receipt.total, total > 0 {
            var items = [Receipt.Item]()
            for line in lines.prefix(200) where line.utf8.count <= 160 {
                let upper = line.uppercased()
                if upper.range(of: #"^(GRAND TOTAL|TOTAL|AMOUNT DUE|AMOUNT PAID)\b"#, options: .regularExpression) != nil {
                    if amounts(in: line).last == total, !items.isEmpty, items.reduce(Decimal.zero, { $0 + $1.amount }) == total {
                        receipt.items = items
                    }
                    break
                }
                guard upper.range(of: #"SUB[ -]?TOTAL|CASH|CARD|CREDIT|DEBIT|CHANGE|TENDER|VISA|AUTH|BALANCE|ACCOUNT|[0-9]{4}|[@*]"#, options: .regularExpression) == nil,
                      let price = line.range(of: #"\s+[$€£]?[0-9]{1,3}\.[0-9]{2}$"#, options: .regularExpression),
                      let amount = amounts(in: String(line[price])).first, amount > 0 else { continue }
                let name = String(line[..<price.lowerBound])
                guard name.count <= 60, name.contains(where: \.isLetter),
                      name.allSatisfy({ $0.isLetter || $0.isNumber || " &'-".contains($0) }), !name.hasSuffix("-") else { continue }
                items.append(.init(name: name, amount: amount))
            }
        }
        return receipt
    }

    static let amountPattern = #"(?<![\d.,])(\d{1,3}(,\d{3})+|\d+)\.\d{2}(?!\d)"#

    static func amounts(in line: String) -> [Decimal] {
        var found: [Decimal] = []
        var range = line.startIndex..<line.endIndex
        while let match = line.range(of: amountPattern, options: .regularExpression, range: range) {
            if let value = Decimal(string: line[match].replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")) {
                found.append(value)
            }
            range = match.upperBound..<line.endIndex
        }
        return found
    }

    /// The amount paid: the last line that names a total or an amount due, and otherwise the
    /// largest amount printed. Subtotals, tax, savings and change are passed over.
    static func total(_ lines: [String]) -> Decimal? {
        func labelled(_ pattern: String) -> Decimal? {
            lines.reversed().lazy.compactMap { line -> Decimal? in
                let upper = line.uppercased()
                guard upper.range(of: pattern, options: .regularExpression) != nil,
                      upper.range(of: #"SUB ?-?TOTAL|TOTAL (TAX|SAVINGS|ITEMS|DISCOUNT|POINTS)|TAX TOTAL|CHANGE|YOU SAVED"#, options: .regularExpression) == nil
                else { return nil }
                return amounts(in: line).last
            }.first
        }
        if let due = labelled(#"\b(GRAND TOTAL|AMOUNT DUE|BALANCE DUE|TOTAL DUE|AMOUNT PAID|TOTAL PAID)\b"#) { return due }
        if let total = labelled(#"\bTOTAL\b"#) { return total }
        let spoken = lines.filter { $0.uppercased().range(of: #"CHANGE|CASH|TENDER"#, options: .regularExpression) == nil }
        return spoken.flatMap(amounts).max()
    }

    static let months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

    static func date(in line: String, calendar: Calendar) -> Date? {
        let upper = line.uppercased()
        func groups(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)) else { return nil }
            return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: upper).map { String(upper[$0]) } }
        }
        func make(_ year: Int, _ month: Int, _ day: Int) -> Date? {
            let year = year < 100 ? 2000 + year : year
            guard (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
            let components = DateComponents(year: year, month: month, day: day)
            guard let date = calendar.date(from: components), calendar.component(.day, from: date) == day else { return nil }
            return date
        }
        if let parts = groups(#"\b(\d{4})-(\d{1,2})-(\d{1,2})\b"#)?.compactMap({ Int($0) }), parts.count == 3 {
            return make(parts[0], parts[1], parts[2])
        }
        if let parts = groups(#"(?<!\d)(\d{1,2})[/.-](\d{1,2})[/.-](\d{4}|\d{2})(?!\d)"#)?.compactMap({ Int($0) }), parts.count == 3 {
            return parts[0] > 12 ? make(parts[2], parts[1], parts[0]) : make(parts[2], parts[0], parts[1])
        }
        let names = months.joined(separator: "|")
        if let parts = groups(#"\b(\#(names))[A-Z]*\.?\s+(\d{1,2}),?\s+(\d{4})\b"#), parts.count == 3,
           let month = months.firstIndex(of: parts[0]), let day = Int(parts[1]), let year = Int(parts[2]) {
            return make(year, month + 1, day)
        }
        if let parts = groups(#"\b(\d{1,2})\s+(\#(names))[A-Z]*\.?,?\s+(\d{4})\b"#), parts.count == 3,
           let day = Int(parts[0]), let month = months.firstIndex(of: parts[1]), let year = Int(parts[2]) {
            return make(year, month + 1, day)
        }
        return nil
    }

    /// The first line that reads as a name: mostly letters, no amount, not an address or a heading.
    static func merchant(_ lines: [String]) -> String? {
        lines.prefix(6).first { line in
            let letters = line.filter(\.isLetter).count
            return letters >= 3 && letters * 2 >= line.count && amounts(in: line).isEmpty &&
                line.uppercased().range(of: #"\b(RECEIPT|INVOICE|WELCOME|THANK|ORDER|STORE|TEL|PHONE|WWW|HTTP)\b|@"#, options: .regularExpression) == nil
        }.map { String(MerchantName.display($0).prefix(60)) }
    }
}

/// A transaction a receipt may belong to.
public struct ReceiptMatch: Identifiable, Equatable, Sendable {
    public var id: String { TransactionKey(row).rowKey }
    public let row: LedgerTransaction
    /// The charge equals the receipt's total. Otherwise it is up to 30% more, as a tip adds.
    public let exact: Bool
    /// Words the receipt's merchant shares with the charge's.
    public let sharedWords: Int
}

public enum ReceiptMatcher {
    /// Purchases the receipt could be, best first. A charge posts from a day before the
    /// receipt's date to five days after; without a date, the last 90 days before `asOf` count.
    public static func matches(for receipt: Receipt, in snapshot: LedgerSnapshot, asOf: Date, calendar: Calendar = .current) -> [ReceiptMatch] {
        guard let total = receipt.total, total > 0 else { return [] }
        let window: ClosedRange<Date>
        if let date = receipt.date, let start = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: date)),
           let end = calendar.date(byAdding: .day, value: 6, to: calendar.startOfDay(for: date)) {
            window = start...end
        } else if let start = calendar.date(byAdding: .day, value: -90, to: asOf) {
            window = start...asOf
        } else { return [] }
        let words = Set(MerchantName.key(receipt.merchant ?? "").split(separator: " ").map(String.init).filter { $0.count >= 3 })
        let found: [ReceiptMatch] = snapshot.transactions.compactMap { row in
            let paid = -row.amount
            guard !row.isPending, row.date <= asOf, row.contributesToEarningsOrSpending, !CashTotals.isIncome(row), row.splitParentID == nil, window.contains(row.date), paid >= total, paid <= total * 13 / 10 else { return nil }
            let shared = words.intersection(MerchantName.key(row.merchant).split(separator: " ").map(String.init)).count
            return ReceiptMatch(row: row, exact: paid == total, sharedWords: shared)
        }
        // A charge above the total is offered only when its merchant agrees with the receipt.
        return found.filter { $0.exact || $0.sharedWords > 0 }.sorted { a, b in
            if a.exact != b.exact { return a.exact }
            if a.sharedWords != b.sharedWords { return a.sharedWords > b.sharedWords }
            return ledgerRowOrder(a.row, b.row)
        }
    }
}
