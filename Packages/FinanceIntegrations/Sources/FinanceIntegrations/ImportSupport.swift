import Foundation
import CryptoKit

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

enum ImportValue {
    static let locale = Locale(identifier: "en_US_POSIX")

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

    static func statementAmount(_ input: String) -> Decimal? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.first == "(", value.last == ")" {
            value = "-" + value.dropFirst().dropLast()
        }
        // Only remove commas when they form thousands groups. A decimal comma is ambiguous.
        if value.contains(",") {
            guard value.range(of: #"^[+-]?[0-9]{1,3}(,[0-9]{3})+(\.[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
            value.removeAll { $0 == "," }
        }
        return decimal(value)
    }

    static func dayString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return String(format: "%04d-%02d-%02d", calendar.component(.year, from: date),
                      calendar.component(.month, from: date), calendar.component(.day, from: date))
    }

    static func day(_ value: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let pieces: [Int]
        if value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil {
            pieces = value.split(separator: "-").compactMap { Int($0) }
        } else if value.range(of: #"^[0-9]{1,2}/[0-9]{1,2}/[0-9]{4}$"#, options: .regularExpression) != nil {
            let us = value.split(separator: "/").compactMap { Int($0) }
            pieces = [us[2], us[0], us[1]]
        } else {
            return nil
        }
        let components = DateComponents(year: pieces[0], month: pieces[1], day: pieces[2], hour: 12)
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
