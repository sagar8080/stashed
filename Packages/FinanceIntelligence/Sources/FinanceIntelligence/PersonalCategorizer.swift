import Foundation
import FinanceCore

/// Learns how one person categorizes from their own ledger, and guesses a category for a
/// transaction that has none. It is plain arithmetic over the ledger: no model, no network.
/// Stashed builds it in memory while the ledger is open and drops it when the ledger locks,
/// so nothing it learned is ever written anywhere.
///
/// Two kinds of evidence, strongest first:
/// - **The same merchant.** "You put Blue Bottle Coffee in Dining 9 times."
/// - **Similar merchants.** A naive Bayes classifier over the words of the cleaned merchant
///   name, the money's direction and its amount band: "Merchants named “coffee” are in Dining."
///
/// It only suggests. A person's edit or rule always wins, and nothing is applied without them.
public struct PersonalCategorizer: Sendable {
    /// One categorized transaction to learn from.
    public struct Example: Sendable {
        public var merchant: String
        public var amount: Decimal
        public var category: String
        /// True when the person chose the category, by an edit or a rule, rather than the import.
        public var isPersonal: Bool

        public init(merchant: String, amount: Decimal, category: String, isPersonal: Bool) {
            self.merchant = merchant
            self.amount = amount
            self.category = category
            self.isPersonal = isPersonal
        }
    }

    public struct Guess: Equatable, Sendable {
        public enum Basis: Equatable, Sendable {
            /// Earlier transactions from the same merchant.
            case sameMerchant
            /// Merchants whose names share a word with this one.
            case similarMerchants
            /// A model, from the merchant's cleaned name.
            case model(Engine)
        }

        public var category: String
        /// From 0 to 1. The Review screen shows it in words, never as a percentage.
        public var confidence: Double
        public var basis: Basis
        /// Why, in a sentence a person can check against their own ledger.
        public var reason: String

        public var isConfident: Bool { confidence >= 0.75 }

        public init(category: String, confidence: Double, basis: Basis, reason: String) {
            self.category = category
            self.confidence = confidence
            self.basis = basis
            self.reason = reason
        }

        /// A model's suggestion, labelled with the engine that made it.
        public init(_ suggestion: ModelSuggestion) {
            let confidence = switch suggestion.confidence {
            case .high: 0.8
            case .medium: 0.6
            case .low: 0.4
            }
            self.init(category: suggestion.category, confidence: confidence, basis: .model(suggestion.engine),
                      reason: "Suggested by \(suggestion.engine.name) from the merchant’s name.")
        }
    }

    /// A choice the person made counts as much as three imported categories.
    static let personalWeight = 3.0
    /// Laplace smoothing for the word counts.
    private static let smoothing = 0.5
    /// Categories that say nothing about a merchant: no category yet, or a pairing Stashed computes.
    private static let ignored: Set<String> = ["", "uncategorized", "unassigned", "transfer", "transfers", "internal transfer"]

    private struct Tally: Sendable {
        var weight = 0.0
        var rows = 0
        var personalRows = 0
    }

    /// Merchant key → category key → what was seen.
    private var merchants: [String: [String: Tally]] = [:]
    /// Category key → the name to show, as the person last wrote it.
    private var names: [String: String] = [:]
    /// Category key → feature → weighted count.
    private var features: [String: [String: Double]] = [:]
    private var featureTotals: [String: Double] = [:]
    private var categoryWeights: [String: Double] = [:]
    private var vocabulary: Set<String> = []
    private var totalWeight = 0.0

    public init(_ examples: [Example]) {
        var keys: [String: String] = [:]
        for example in examples {
            let category = SpendingCategory.key(example.category)
            guard !Self.ignored.contains(category) else { continue }
            let merchant = keys[example.merchant] ?? MerchantName.key(example.merchant)
            keys[example.merchant] = merchant
            let weight = example.isPersonal ? Self.personalWeight : 1
            names[category] = example.isPersonal || names[category] == nil ? example.category : names[category]

            var tally = merchants[merchant, default: [:]][category, default: Tally()]
            tally.weight += weight
            tally.rows += 1
            if example.isPersonal { tally.personalRows += 1 }
            merchants[merchant, default: [:]][category] = tally

            for feature in Self.features(merchantKey: merchant, amount: example.amount) {
                features[category, default: [:]][feature, default: 0] += weight
                featureTotals[category, default: 0] += weight
                vocabulary.insert(feature)
            }
            categoryWeights[category, default: 0] += weight
            totalWeight += weight
        }
    }

    /// True when there was nothing to learn from.
    public var isEmpty: Bool { totalWeight == 0 }

    /// Up to `limit` guesses for a merchant and amount, most likely first. Empty when the
    /// ledger holds no evidence: Stashed would rather say nothing than guess from amounts alone.
    public func guesses(merchant: String, amount: Decimal, limit: Int = 2) -> [Guess] {
        guard !isEmpty, limit > 0 else { return [] }
        let key = MerchantName.key(merchant)
        let display = MerchantName.display(merchant)
        var result: [Guess] = []

        if let seen = merchants[key] {
            let total = seen.values.reduce(0) { $0 + $1.weight }
            // More evidence means more certainty: one choice the person made gives 0.875, one import 0.5.
            let certainty = 1 - pow(0.5, total)
            for (category, tally) in seen.sorted(by: { ($0.value.weight, $1.key) > ($1.value.weight, $0.key) }) {
                let name = names[category] ?? category
                let reason = tally.personalRows > 0
                    ? "You put \(display) in \(name) \(Self.times(tally.personalRows))."
                    : "\(Self.count(tally.rows, "other \(display) transaction")) \(tally.rows == 1 ? "is" : "are") in \(name)."
                result.append(Guess(category: name, confidence: tally.weight / total * certainty, basis: .sameMerchant, reason: reason))
            }
        }

        if result.count < limit {
            for guess in similar(merchantKey: key, amount: amount)
            where !result.contains(where: { SpendingCategory.key($0.category) == SpendingCategory.key(guess.category) }) {
                result.append(guess)
            }
        }
        return Array(result.sorted { $0.confidence > $1.confidence }.prefix(limit))
    }

    // MARK: Similar merchants

    private func similar(merchantKey: String, amount: Decimal) -> [Guess] {
        let all = Self.features(merchantKey: merchantKey, amount: amount)
        let words = all.filter { !$0.contains(":") && vocabulary.contains($0) }
        // Direction and size alone say too little to suggest anything.
        guard !words.isEmpty else { return [] }
        let known = all.filter(vocabulary.contains)
        let size = Double(vocabulary.count)
        var scores: [(category: String, log: Double)] = []
        for (category, weight) in categoryWeights {
            let counts = features[category] ?? [:]
            let denominator = (featureTotals[category] ?? 0) + Self.smoothing * size
            var log = Foundation.log(weight / totalWeight)
            for feature in known { log += Foundation.log(((counts[feature] ?? 0) + Self.smoothing) / denominator) }
            scores.append((category, log))
        }
        guard let best = scores.map(\.log).max() else { return [] }
        let exponentials = scores.map { exp($0.log - best) }
        let sum = exponentials.reduce(0, +)
        return zip(scores, exponentials).sorted { $0.1 > $1.1 }.prefix(2).compactMap { score, value in
            // A word that this category has seen and others mostly haven't is the reason to give.
            let counts = features[score.category] ?? [:]
            guard let word = words.max(by: { (counts[$0] ?? 0) < (counts[$1] ?? 0) }), (counts[word] ?? 0) > 0 else { return nil }
            let name = names[score.category] ?? score.category
            // Shared words are weaker evidence than the merchant itself, so cap the confidence below it.
            return Guess(category: name, confidence: value / sum * 0.8, basis: .similarMerchants,
                         reason: "Merchants named “\(word)” are in \(name).")
        }
    }

    /// The words of the cleaned merchant name, then its direction and amount band.
    static func features(merchantKey: String, amount: Decimal) -> [String] {
        let words = merchantKey.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "/" })
            .map(String.init)
            .filter { $0.count >= 2 && !$0.allSatisfy(\.isNumber) && !domainEndings.contains($0) && !fillers.contains($0) }
        return Array(Set(words)).sorted() + [amount < 0 ? "direction:out" : "direction:in", "band:\(AmountBand(amount).rawValue)"]
    }

    private static let domainEndings: Set<String> = ["com", "net", "org", "io", "co", "www"]
    private static let fillers: Set<String> = ["the", "and", "of", "inc", "llc", "ltd", "co", "corp"]

    private static func times(_ count: Int) -> String {
        switch count {
        case 1: "once"
        case 2: "twice"
        default: "\(count) times"
        }
    }

    private static func count(_ value: Int, _ noun: String) -> String {
        value == 1 ? "One " + noun : "\(value) \(noun)s"
    }
}

/// The size of an amount in five coarse bands. The categorizer learns from bands, and the
/// privacy gate sends a band instead of an exact amount.
public enum AmountBand: String, CaseIterable, Sendable, Codable {
    case under10 = "under 10"
    case under50 = "10 to 50"
    case under200 = "50 to 200"
    case under1000 = "200 to 1,000"
    case over1000 = "1,000 or more"

    public init(_ amount: Decimal) {
        let size = abs(amount)
        self = size < 10 ? .under10 : size < 50 ? .under50 : size < 200 ? .under200 : size < 1000 ? .under1000 : .over1000
    }
}
