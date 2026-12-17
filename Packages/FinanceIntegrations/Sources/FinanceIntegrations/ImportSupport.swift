import Foundation
import CryptoKit
import FinanceCore

public enum ProviderError: Error, LocalizedError, Sendable {
    case invalidStatement(String)
    case invalidToken
    case claimFailed
    case invalidCredentials
    case paymentRequired
    case rateLimited
    case network
    case badResponse
    case invalidWindow
    case plaidNotReady
    case providerMessage(String)

    public var errorDescription: String? {
        switch self {
        case .invalidStatement(let message), .providerMessage(let message): message
        case .invalidToken: "Enter the full setup token from your SimpleFIN provider."
        case .claimFailed: "The setup token could not be claimed. It may have already been used. Check your SimpleFIN connections, revoke the token if needed, and create a new one."
        case .invalidCredentials: "SimpleFIN access is invalid or has been revoked. Reconnect using a new setup token."
        case .paymentRequired: "Your SimpleFIN provider requires payment before it can sync."
        case .rateLimited: "Your SimpleFIN provider has reached its request limit. Try again later."
        case .network: "Stashed could not reach SimpleFIN. Check your connection and try again."
        case .badResponse: "SimpleFIN returned an unrecognized response."
        case .invalidWindow: "Choose a SimpleFIN date range of up to 90 days."
        case .plaidNotReady: "Plaid is still collecting transactions. Check again in a few minutes."
        }
    }
}

enum StatementLimits {
    static let fileBytes = 64 * 1024 * 1024
    static let rows = 70_000
    static let columns = 512
    static let cells = 2_000_000
    static let fieldBytes = 128 * 1024
    static let xmlElements = 300_000
    static let tableError = ProviderError.invalidStatement("The statement table is too large to import. Export a shorter period or fewer columns.")

    static func checkSize(_ data: Data) throws {
        guard data.count <= fileBytes else { throw ProviderError.invalidStatement("Choose a statement smaller than 64 MB.") }
        try Task.checkCancellation()
    }
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

/// The order of the day and month in a numeric date such as 03/04/2026.
enum DateOrder: Sendable {
    case monthFirst, dayFirst

    var label: String { self == .dayFirst ? "day/month" : "month/day" }

    /// Year-first regions such as ja_JP print the month before the day.
    static var region: DateOrder {
        let pattern = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: ImportValue.region) ?? "M/d/y"
        guard let day = pattern.firstIndex(of: "d"), let month = pattern.firstIndex(of: "M") else { return .monthFirst }
        return day < month ? .dayFirst : .monthFirst
    }

    /// Chooses one order for every numeric date in a file, never one per row. A number above 12
    /// must be the day; then a statement window can rule an order out; then the order of written
    /// dates (“31 Jan 2026” or “Jan 31, 2026”) applies; finally the Mac's region breaks the tie.
    /// Mixed orders are an `issue`, which blocks the import. A region tiebreak is a `notice`: the
    /// file imports, the review shows the assumption, and the import can be undone.
    static func decide(_ values: [String], source: String, fits: (DateOrder) -> Bool = { _ in true }) -> (order: DateOrder, issue: String?, notice: String?) {
        var proven: [DateOrder: Int] = [:], written: Set<DateOrder> = []
        var ambiguous = false
        for value in values {
            if let fits = CardValues.orders(value) {
                switch fits {
                case (true, true): ambiguous = true
                case (true, false): proven[.monthFirst, default: 0] += 1
                case (false, true): proven[.dayFirst, default: 0] += 1
                case (false, false): break
                }
            } else if let order = CardValues.writtenOrder(value) { written.insert(order) }
        }
        let month = proven[.monthFirst] ?? 0, day = proven[.dayFirst] ?? 0
        if month > 0 && day > 0 {
            return (month == day ? region : month > day ? .monthFirst : .dayFirst,
                    "\(source): some dates are day/month and others month/day. Export the statement with one date format.", nil)
        }
        if month + day > 0 { return (day > 0 ? .dayFirst : .monthFirst, nil, nil) }
        guard ambiguous else { return (region, nil, nil) }
        let fitting = [DateOrder.monthFirst, .dayFirst].filter(fits)
        if fitting.count == 1 { return (fitting[0], nil, nil) }
        if written.count == 1, let order = written.first { return (order, nil, nil) }
        let order = region
        return (order, nil, "\(source): every date reads as either day/month or month/day. Stashed used \(order.label) from this Mac's region; check the dates or export them as YYYY-MM-DD.")
    }
}

enum ImportValue {
    static let locale = Locale(identifier: "en_US_POSIX")
    /// The Mac's region settles dates and amounts that a file leaves ambiguous. Tests substitute one.
    @TaskLocal static var region: Locale = .autoupdatingCurrent
    static var regionDecimal: Character { region.decimalSeparator == "," ? "," : "." }

    enum DecimalEvidence: Equatable { case none, ambiguous, mark(Character) }
    static let groupMarks: Set<Character> = [",", ".", "'", "’", " ", "\u{00A0}", "\u{202F}", "\u{2009}"]

    // Length-prefix each part so account names and bank IDs may contain any delimiter.
    static func id(_ namespace: String, _ parts: String...) -> String {
        let input = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return namespace + ":" + SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func statementID(accountID: String, date: Date, merchant: String, amount: Decimal,
                            sourceID: String?, occurrences: inout [String: Int]) -> String {
        if let sourceID, !sourceID.isEmpty { return id("csv-tx", accountID, sourceID) }
        // Local calendar days keep imported identities stable across time zones.
        let identity = id("csv-row", accountID, dayString(date), merchant, NSDecimalNumber(decimal: amount).stringValue)
        let occurrence = occurrences[identity, default: 0] + 1
        occurrences[identity] = occurrence
        return id("csv-tx", identity, String(occurrence))
    }

    static func decimal(_ input: String) -> Decimal? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
              value.filter(\.isNumber).count <= 38,
              let result = Decimal(string: value, locale: locale), !result.isNaN else { return nil }
        return result
    }

    /// A bank page is committed as a unit. Never round an invalid posting
    /// or advance the cursor past it. Other assets can use different scales.
    static func checkBankAmount(_ amount: Decimal, currency: String, kind: AccountKind) throws {
        guard kind == .checking || kind == .savings || kind == .credit,
              CurrencyPrecision.isValid(currency) else { return }
        guard CurrencyPrecision.isExact(amount, currency: currency) else {
            throw ProviderError.providerMessage("A bank amount doesn’t fit the account currency’s precision or supported range. No amounts were rounded. Check the statement and retry the update.")
        }
    }

    /// What one unsigned printed number proves about its decimal mark. With both marks, or with
    /// another grouping mark, the last mark is the decimal point. A repeated mark groups digits.
    /// A lone mark before exactly three digits (1.234 or 1,234) could be either.
    static func decimalEvidence(_ body: String) -> DecimalEvidence {
        let marks = body.filter { $0 == "." || $0 == "," }
        guard let last = marks.last else { return .none }
        if marks.contains(where: { $0 != last }) { return .mark(last) }
        if marks.count > 1 { return .mark(last == "." ? "," : ".") }
        if body.contains(where: { !$0.isASCIIDigit && $0 != last }) { return .mark(last) }
        let parts = body.split(separator: last, omittingEmptySubsequences: false)
        if parts[1].count != 3 || parts[0].isEmpty || parts[0].count > 3 || parts[0].allSatisfy({ $0 == "0" }) { return .mark(last) }
        return .ambiguous
    }

    /// Reads digits with consistent thousands groups (including Indian 1,23,456) and the given decimal mark.
    static func number(_ body: String, mark: Character) -> Decimal? {
        let parts = body.split(separator: mark, omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.count == 1 || parts[1].allSatisfy(\.isASCIIDigit) else { return nil }
        let separators = Set(parts[0].filter { !$0.isASCIIDigit })
        guard separators.count <= 1, separators.allSatisfy({ groupMarks.contains($0) }) else { return nil }
        let groups = parts[0].split(omittingEmptySubsequences: false) { separators.contains($0) }
        if groups.count > 1 {
            let middle = groups.dropFirst().dropLast()
            guard (1...3).contains(groups[0].count), groups[groups.count - 1].count == 3,
                  middle.allSatisfy({ $0.count == 3 }) || (groups[0].count <= 2 && middle.allSatisfy({ $0.count == 2 })) else { return nil }
        }
        let whole = groups.joined()
        let fraction = parts.count == 2 ? "." + parts[1] : ""
        guard !whole.isEmpty || fraction.count > 1 else { return nil }
        return decimal(whole + fraction)
    }

    static func dayString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return String(format: "%04d-%02d-%02d", calendar.component(.year, from: date),
                      calendar.component(.month, from: date), calendar.component(.day, from: date))
    }

    static func day(_ value: String) -> Date? {
        let pieces: [Int]
        if value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil {
            pieces = value.split(separator: "-").compactMap { Int($0) }
        } else if value.range(of: #"^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$"#, options: .regularExpression) != nil {
            let us = value.split(separator: "/").compactMap { Int($0) }
            pieces = [us[2], us[0], us[1]]
        } else {
            return nil
        }
        return day(year: pieces[0], month: pieces[1], day: pieces[2])
    }

    static func day(year: Int, month: Int, day: Int) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = DateComponents(year: year, month: month, day: day, hour: 12)
        guard let result = calendar.date(from: components),
              components.isValidDate(in: calendar) else { return nil }
        return result
    }

    static func statementText(_ data: Data) throws -> String {
        try StatementLimits.checkSize(data)
        if let text = String(data: data, encoding: .utf8) { return text.trimmingPrefix("\u{FEFF}").description }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        throw ProviderError.invalidStatement("Save your statement as UTF-8 or Windows-1252 text.")
    }
}
