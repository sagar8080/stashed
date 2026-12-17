import Foundation
import FinanceCore
import NaturalLanguage

/// Turns text into a vector on the Mac. Nil when it has nothing for the text.
public protocol TextEmbedding: Sendable {
    func vector(for text: String) -> [Double]?
}

/// Apple's sentence embedding. It ships with the system and runs on the Mac, so nothing
/// about a search leaves it. Unavailable when the system hasn't the English model.
public struct AppleSentenceEmbedding: TextEmbedding, @unchecked Sendable {
    private let embedding: NLEmbedding

    public init?() {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: .english) else { return nil }
        self.embedding = embedding
    }

    public func vector(for text: String) -> [Double]? { embedding.vector(for: text.lowercased()) }
}

/// Search by meaning: "streaming" finds Netflix and Hulu, "eating out" finds restaurants.
/// It ranks the ledger's merchants three ways, strongest first: the words themselves, a list of
/// everyday ideas and the brands and words that belong to them, and an embedding when there is
/// one. Without an embedding the first two still work.
public struct MeaningSearch: Sendable {
    public struct Match: Identifiable, Equatable, Sendable {
        public enum Reason: String, Sendable { case words, idea, meaning }

        public var id: String { merchantKey }
        public let merchantKey: String
        public let merchant: String
        public let category: String
        public let score: Double
        public let reason: Reason
    }

    struct Entry: Sendable {
        let key: String
        let name: String
        let category: String
        let vector: [Double]?
    }

    let entries: [Entry]
    let embedding: (any TextEmbedding)?

    /// Indexes each merchant once, by its cleaned name and most recent category.
    public init(snapshot: LedgerSnapshot, embedding: (any TextEmbedding)? = AppleSentenceEmbedding()) {
        var latest: [String: LedgerTransaction] = [:]
        for row in snapshot.transactions where row.contributesToEarningsOrSpending {
            let key = MerchantName.key(row.merchant)
            if let seen = latest[key], seen.date >= row.date { continue }
            latest[key] = row
        }
        self.embedding = embedding
        entries = latest.sorted { $0.key < $1.key }.map { key, row in
            let name = MerchantName.display(row.merchant)
            return Entry(key: key, name: name, category: row.category, vector: embedding?.vector(for: name + ", " + row.category))
        }
    }

    /// Merchants that fit the query, best first. An embedding match needs a similarity of `floor`.
    public func merchants(matching query: String, limit: Int = 25, floor: Double = 0.45) -> [Match] {
        let words = Self.words(query)
        guard !words.isEmpty else { return [] }
        let phrase = words.joined(separator: " ")
        let ideas = Self.ideas.filter { idea in idea.names.contains { phrase.contains($0) } }
        let vector = embedding?.vector(for: phrase)
        let matches: [Match] = entries.compactMap { entry in
            let haystack = " " + entry.key + " " + SpendingCategory.key(entry.category) + " "
            func match(_ score: Double, _ reason: Match.Reason) -> Match {
                Match(merchantKey: entry.key, merchant: entry.name, category: entry.category, score: score, reason: reason)
            }
            if words.allSatisfy({ haystack.contains($0) }) { return match(3, .words) }
            if ideas.contains(where: { idea in idea.terms.contains { haystack.contains(" " + $0 + " ") || (!$0.contains(" ") && $0.count >= 5 && haystack.contains($0)) } }) {
                return match(2, .idea)
            }
            if let vector, let other = entry.vector {
                let similarity = Self.cosine(vector, other)
                if similarity >= floor { return match(similarity, .meaning) }
            }
            return nil
        }
        return Array(matches.sorted { ($1.score, $0.merchantKey) < ($0.score, $1.merchantKey) }.prefix(limit))
    }

    /// The rows of every matching merchant that also pass `query`, in the ledger's order.
    public func transactions(matching text: String, in snapshot: LedgerSnapshot, query: LedgerQuery = LedgerQuery()) -> [LedgerTransaction] {
        let keys = Set(merchants(matching: text, limit: .max).map(\.merchantKey))
        return query.results(in: snapshot).filter { keys.contains(MerchantName.key($0.merchant)) }
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "&")).inverted)
            .filter { !$0.isEmpty && !stopWords.contains($0) }
    }

    static let stopWords: Set<String> = ["a", "an", "the", "my", "on", "for", "of", "and", "at", "in", "to", "i", "did", "how", "much", "spend", "spent", "all"]

    static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, lengthA = 0.0, lengthB = 0.0
        for index in a.indices {
            dot += a[index] * b[index]
            lengthA += a[index] * a[index]
            lengthB += b[index] * b[index]
        }
        return lengthA > 0 && lengthB > 0 ? dot / (lengthA.squareRoot() * lengthB.squareRoot()) : 0
    }

    /// Everyday ideas, the ways people name them, and the merchant words that belong to them.
    /// Terms match `MerchantName.key` and category names, as whole words.
    static let ideas: [(names: [String], terms: [String])] = [
        (["streaming", "tv", "shows", "movies online"], ["netflix", "hulu", "disney", "disneyplus", "hbo", "max", "peacock", "paramount", "apple tv", "youtube", "prime video", "crunchyroll", "espn"]),
        (["music", "songs", "audio"], ["spotify", "apple music", "tidal", "pandora", "audible", "soundcloud", "siriusxm"]),
        (["coffee", "cafe", "caffeine"], ["coffee", "cafe", "espresso", "starbucks", "dunkin", "peet s", "philz", "blue bottle", "roasters"]),
        (["eating out", "restaurants", "takeout", "take out", "delivery food", "food delivery", "dining"], ["dining", "restaurants", "restaurant", "grill", "pizza", "sushi", "taqueria", "bistro", "kitchen", "diner", "doordash", "uber eats", "grubhub", "chipotle", "mcdonald s", "burger"]),
        (["groceries", "supermarket", "food shopping"], ["groceries", "grocery", "market", "whole foods", "trader joe s", "safeway", "kroger", "aldi", "costco", "publix", "wegmans", "instacart"]),
        (["rides", "ride share", "rideshare", "taxi", "cab"], ["uber", "lyft", "taxi", "cab"]),
        (["gas", "fuel", "petrol"], ["shell", "chevron", "exxon", "mobil", "bp", "arco", "76", "fuel", "gas"]),
        (["commute", "transit", "public transport"], ["transit", "metro", "mta", "bart", "clipper", "caltrain", "amtrak", "parking", "toll"]),
        (["travel", "trips", "flights", "hotels", "vacation", "holiday"], ["travel", "airlines", "airways", "delta", "united", "southwest", "jetblue", "hotel", "marriott", "hilton", "hyatt", "airbnb", "expedia", "booking.com"]),
        (["subscriptions", "memberships"], ["subscriptions", "subscription", "membership", "patreon", "substack", "icloud", "dropbox", "adobe", "microsoft", "openai", "claude.ai", "github", "notion"]),
        (["software", "apps", "cloud"], ["apple.com", "google", "icloud", "dropbox", "adobe", "microsoft", "github", "notion", "openai", "aws", "digitalocean"]),
        (["fitness", "gym", "exercise", "workout"], ["fitness", "gym", "yoga", "pilates", "peloton", "equinox", "crossfit", "climbing", "strava"]),
        (["health", "medical", "doctor", "pharmacy", "medicine"], ["health", "pharmacy", "cvs", "walgreens", "clinic", "dental", "medical", "hospital", "optometry", "labcorp"]),
        (["utilities", "bills", "power", "internet", "phone"], ["utilities", "electric", "energy", "water", "comcast", "xfinity", "verizon", "at&t", "t mobile", "spectrum", "internet", "pg&e"]),
        (["shopping", "online shopping", "clothes", "clothing"], ["shopping", "amazon.com", "amazon", "amzn", "target", "walmart", "etsy", "ebay", "uniqlo", "nike", "zara", "h&m", "nordstrom"]),
        (["pets", "pet", "vet"], ["pet", "pets", "petco", "petsmart", "chewy", "veterinary", "vet"]),
        (["kids", "children", "childcare", "school"], ["daycare", "childcare", "school", "tuition", "preschool"]),
        (["insurance"], ["insurance", "geico", "progressive", "allstate", "state farm", "lemonade"]),
        (["rent", "housing", "mortgage", "home"], ["housing", "rent", "mortgage", "apartments", "property", "hoa"]),
        (["alcohol", "drinks", "bars"], ["bar", "pub", "brewery", "brewing", "wine", "liquor", "taproom", "cocktail"]),
        (["fees", "interest", "charges"], ["fee", "fees", "interest", "overdraft", "finance charge"]),
        (["charity", "donations", "giving"], ["donation", "charity", "foundation", "gofundme", "red cross", "unicef"]),
    ]
}
