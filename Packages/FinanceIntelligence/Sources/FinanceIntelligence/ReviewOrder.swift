import FinanceCore
import Foundation

/// Where one item stands in the review queue. What can't wait comes first. After that, what moves the most
/// money comes first, whatever kind of question it is, then what is newest.
public struct ReviewRank: Equatable, Sendable {
    public let id: String
    public let urgent: Bool
    /// How many typical transactions the money in question comes to. Amounts in two currencies are never compared.
    public let weight: Double
    public let date: Date

    /// `typical` is what `ReviewOrder.typical` found for the item's currency.
    public init(id: String, urgent: Bool = false, amount: Decimal, typical: Decimal?, date: Date) {
        self.id = id
        self.urgent = urgent
        self.date = date
        let size = NSDecimalNumber(decimal: abs(amount)).doubleValue
        let unit = typical.map { NSDecimalNumber(decimal: $0).doubleValue } ?? 0
        weight = unit > 0 && size.isFinite ? size / unit : 0
    }

    public static func precedes(_ first: Self, _ second: Self) -> Bool {
        if first.urgent != second.urgent { return first.urgent }
        if first.weight != second.weight { return first.weight > second.weight }
        if first.date != second.date { return first.date > second.date }
        return first.id < second.id
    }
}

public enum ReviewOrder {
    /// The middle size of a posted purchase or deposit in each currency.
    public static func typical(in ledger: LedgerSnapshot) -> [String: Decimal] {
        let currencies = Dictionary(ledger.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        var sizes: [String: [Decimal]] = [:]
        for row in ledger.transactions where !row.isPending && !row.isMovement && row.amount != 0 {
            if let currency = currencies[row.accountID] { sizes[currency, default: []].append(abs(row.amount)) }
        }
        return sizes.mapValues { $0.sorted()[$0.count / 2] }
    }
}

/// Finds the category someone means from a few letters.
public enum CategorySearch {
    /// Names starting with the text, then names with a word that does, then names that contain it. The order of
    /// `names` breaks ties. Empty text matches nothing.
    public static func matches(_ text: String, in names: [String], limit: Int = 5) -> [String] {
        let term = fold(text).trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty, limit > 0 else { return [] }
        let found = names.enumerated().compactMap { index, name -> (tier: Int, index: Int, name: String)? in
            let folded = fold(name)
            if folded.hasPrefix(term) { return (folded == term ? 0 : 1, index, name) }
            if folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(term) }) { return (2, index, name) }
            return folded.contains(term) ? (3, index, name) : nil
        }
        return found.sorted { ($0.tier, $0.index) < ($1.tier, $1.index) }.prefix(limit).map(\.name)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
