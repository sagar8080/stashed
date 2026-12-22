import Foundation
import Synchronization

/// Bank descriptors carry noise: a payment processor's prefix, a store number, a phone number,
/// the city and state. `MerchantName` finds the merchant inside them, for people to read
/// (`display`) and for Stashed to group by (`key`), so "NETFLIX.COM 866-579-7172" and
/// "NETFLIX.COM LOS GATOS CA" are one merchant. The raw text is never changed in the ledger.
public enum MerchantName {
    /// A readable name: "SQ *BLUE BOTTLE COFFEE #0423 OAKLAND CA" becomes "Blue Bottle Coffee".
    public static func display(_ raw: String) -> String {
        let words = core(raw)
        guard !words.isEmpty else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        return words.map(titleCase).joined(separator: " ")
    }

    /// One or two letters for a merchant's mark: "Blue Bottle Coffee" is "BB", "Netflix" is "N". Nil when the name has none.
    public static func initials(_ name: String) -> String? {
        var words = name.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }
        if words.count > 1, let first = words.first, ["the", "a", "an"].contains(first.lowercased()) { words.removeFirst() }
        let letters = words.prefix(2).compactMap(\.first)
        return letters.isEmpty ? nil : String(letters).uppercased()
    }

    /// The name as given, without the codes banks wrap around it: "ACME CORP DES:PAYROLL ID:4471 INDN:JANE DOE CO ID:9001 PPD"
    /// becomes "Acme Corp Payroll". Anything without such codes, including a name someone typed, is returned as it is.
    public static func readable(_ raw: String) -> String {
        guard raw.contains(":"), raw.range(of: #"\b(DES|INDN|ID)\s*:"#, options: [.regularExpression, .caseInsensitive]) != nil else { return raw }
        var text = raw
        for pattern in codes { text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive]) }
        let name = display(text)
        return name.isEmpty ? raw : name
    }

    /// In removal order. The recipient's name ends where the next code begins.
    private static let codes = [
        #"\bINDN\s*:.*?(?=\b((CO|ORIG|IND|PPD|WEB|CCD)\s+)?ID\s*:|\bDES\s*:|\b(PPD|CCD|WEB|TEL|TRACE)\b|$)"#,
        #"\b((CO|ORIG|IND|PPD|WEB|CCD)\s+)?ID\s*:\s*[A-Z0-9*-]*"#,
        #"\bDES\s*:"#,
        #"\b(PPD|CCD|WEB|TEL)\s*$"#,
    ]

    /// The grouping key: lowercased, punctuation folded. An online merchant groups by its
    /// domain, which is the one part of its descriptor that never changes.
    public static func key(_ raw: String) -> String {
        if let known = keys.withLock({ $0[raw] }) { return known }
        let key = makeKey(raw)
        keys.withLock { cache in
            // A ledger has a few thousand distinct descriptors; start over rather than grow without end.
            if cache.count >= 50_000 { cache.removeAll(keepingCapacity: true) }
            cache[raw] = key
        }
        return key
    }

    /// Keys already worked out. Reading a descriptor runs a dozen regular expressions, and every
    /// scan of the ledger asks for the same descriptors again.
    private static let keys = Mutex<[String: String]>([:])

    private static func makeKey(_ raw: String) -> String {
        let words = core(raw)
        if let first = words.first, let domain = domainName(first) { return domain }
        let key = words.joined(separator: " ").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "&")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return key.isEmpty ? raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) : key
    }

    /// The words that name the merchant, in order, without processor prefixes, reference
    /// numbers, phone numbers or a trailing location. Words keep the bank's capitalization.
    public static func core(_ raw: String) -> [String] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in noise { text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive]) }
        // A processor's prefix ends at its asterisk: "SQ *", "TST* ", "PAYPAL *".
        if let star = text.range(of: #"^\s*([A-Za-z]{2,8})\s*\*\s*"#, options: .regularExpression) {
            let prefix = text[star].trimmingCharacters(in: CharacterSet(charactersIn: " *")).uppercased()
            if processors.contains(prefix) { text.removeSubrange(star) }
        }
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        // "*TRIP" loses its star; "US*2K4L7" loses its order code.
        words = words.map { word in
            let trimmed = word.drop { $0 == "*" }
            guard let star = trimmed.firstIndex(of: "*") else { return String(trimmed) }
            return String(trimmed[..<star])
        }.filter { !$0.isEmpty }
        // A web address after the name is a support line, not the merchant: "UBER TRIP HELP.UBER.COM".
        words = words.enumerated().filter { $0.offset == 0 || domainName($0.element) == nil }.map(\.element)
        // Everything from a store number onward is location: "TARGET T-1234 SAN JOSE CA".
        if let store = words.indices.dropFirst().first(where: { isStoreNumber(words[$0]) }) {
            words = Array(words[..<store])
        }
        words.removeAll(where: isReference)
        // "… OAKLAND CA": with a state code at the end and at least two words of name before
        // the city, drop the state and the city.
        if let last = words.last, states.contains(last.uppercased()), last == last.uppercased() {
            words.removeLast()
            if words.count >= 3 { words.removeLast() }
            // A two-word city: "NEW YORK", "SAN JOSE", "ST LOUIS".
            if words.count >= 3, let prefix = words.last, cityPrefixes.contains(prefix.uppercased()) { words.removeLast() }
        }
        return words
    }

    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Phrases banks put around the merchant, in the order they are removed.
    private static let noise = [
        // ACH addenda: the receiving person's name, then the originator's and trace IDs.
        #"\bINDN\s*:.*?(?=\b(CO ID|ID|PPD|CCD|WEB ID|TRACE|DES)\b|$)"#,
        #"\b(CO ID|ORIG ID|IND ID|PPD ID|WEB ID|CCD ID|TRACE( NO| #)?|TRN|REF( NO| #)?|CONF( NO| #)?)\s*[:#]?\s*[A-Z0-9-]+"#,
        #"\b(PPD|CCD)\b"#,
        #"\bPURCHASE AUTHORI[SZ]ED ON\s+\d{1,2}/\d{1,2}\b"#,
        #"^\s*(CHECK ?CARD|POS|DBT|DEBIT CARD|DEBIT|PURCHASE|RECURRING|VISA|MASTERCARD)\b(\s+(PURCHASE|DEBIT|PAYMENT|TRANSACTION))?(\s+\d{4}\b)?"#,
        #"\b\d{1,2}/\d{1,2}(/\d{2,4})?\b"#,
        // A ride's or order's time: "TUE 8PM", "10:42 AM".
        #"\b(MON|TUE|WED|THU|FRI|SAT|SUN)\s+\d{1,2}(:\d{2})?\s?(AM|PM)\b"#,
        #"\b\d{1,2}:\d{2}(\s?(AM|PM))?\b"#,
        #"\(?\b\d{3}\)?[-. ]?\d{3}[-. ]\d{4}\b"#,
        #"\b[X*]{2,}\d{2,4}\b"#,
    ]

    /// Payment processors whose name comes before the merchant's.
    private static let processors: Set<String> = [
        "SQ", "TST", "SP", "PP", "PAYPAL", "IC", "CKO", "FS", "GOOGLE", "GGL", "DNH", "SMK", "BT", "PY"
    ]

    private static let states: Set<String> = [
        "AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY",
        "LA", "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH",
        "OK", "OR", "PA", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY"
    ]

    /// First words of two-word city names, dropped with the city.
    private static let cityPrefixes: Set<String> = [
        "NEW", "SAN", "SANTA", "LOS", "LAS", "ST", "SAINT", "FT", "FORT", "EL", "PALO", "SALT", "KANSAS", "BATON",
        "CORPUS", "PORT", "MT", "MOUNT", "LONG", "DALY", "NORTH", "SOUTH", "EAST", "WEST", "GRAND", "CEDAR", "COLORADO",
        "VIRGINIA", "OKLAHOMA", "JERSEY", "SIOUX", "ANN", "BEVERLY", "CULVER", "MOUNTAIN", "REDWOOD", "WALNUT", "SILVER"
    ]

    /// Short all-capital names people read as letters.
    private static let acronyms: Set<String> = ["CVS", "BP", "H&M", "AT&T", "IKEA", "USPS", "UPS", "DMV", "HBO", "KFC", "REI", "TJ", "TJX", "AMC", "IHOP", "ATM", "TV", "LLC", "USA", "US", "NYC"]

    private static func isStoreNumber(_ word: String) -> Bool {
        word.range(of: #"^(#\d+|[A-Z]?-?\d{3,}|NO\.?\d+|STORE)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Digit runs and codes that identify a transaction, not a merchant.
    private static func isReference(_ word: String) -> Bool {
        let digits = word.filter(\.isNumber).count
        return digits >= 4 || (digits >= 3 && digits * 2 >= word.count) || word.hasPrefix("#")
    }

    private static func domainName(_ word: String) -> String? {
        let lower = word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,/"))
        guard let match = lower.range(of: #"^(www\.)?([a-z0-9-]+\.)+(com|net|org|io|tv|co|app|ai|us|uk|fm|me)\b"#, options: .regularExpression) else { return nil }
        let domain = String(lower[match])
        return domain.hasPrefix("www.") ? String(domain.dropFirst(4)) : domain
    }

    private static func titleCase(_ word: String) -> String {
        // Leave names that already have their own capitalization alone: "eBay", "iCloud".
        guard word == word.uppercased(), word.contains(where: \.isLetter) else { return word }
        // "TV+" is "TV" with a mark after it.
        if acronyms.contains(word.hasSuffix("+") ? String(word.dropLast()) : word) { return word }
        if let domain = domainName(word) { return domain.prefix(1).uppercased() + domain.dropFirst() }
        for separator in ["/", "-"] where word.contains(separator) {
            return word.components(separatedBy: separator).map(titleCase).joined(separator: separator)
        }
        return word.lowercased().split(separator: "'", omittingEmptySubsequences: false).enumerated().map { index, part in
            // "JOE'S" reads "Joe's", not "Joe'S".
            index == 0 ? part.prefix(1).uppercased() + part.dropFirst() : String(part)
        }.joined(separator: "'")
    }
}

extension LedgerTransaction {
    /// The merchant as people should read it. `merchant` keeps the bank's text or the person's own name.
    public var displayName: String { MerchantName.readable(merchant) }
}
