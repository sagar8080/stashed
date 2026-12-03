import Foundation

public enum MerchantCategorizer {
    // Apply rules in order. Token boundaries keep short names from matching
    // unrelated merchants, while allowing common bank statement suffixes.
    private static let rules: [(category: String, terms: [String])] = [
        ("Credit Card Payment", ["credit card payment", "autopay payment", "cardmember payment", "creditcard pmt"]),
        ("Transfer", ["internal transfer", "transfer to savings", "transfer from savings", "transfer to checking", "transfer from checking"]),
        ("Income", ["payroll", "direct deposit", "interest earned", "interest payment"]),
        ("Housing", ["rent payment", "apartments", "property management", "mortgage"]),
        ("Groceries", ["whole foods", "wholefds", "trader joe", "groceries", "grocery", "aldi", "lidl", "kroger", "safeway", "publix", "wegmans"]),
        ("Dining", ["cafe", "coffee", "restaurant", "pizza", "grill", "starbucks", "chipotle", "doordash", "uber eats", "bakery"]),
        ("Subscriptions", ["spotify", "netflix", "hulu", "apple tv", "disney plus", "youtube premium"]),
        ("Transport", ["uber", "lyft", "metro transit", "shell", "chevron", "parking", "subway fare"]),
        ("Utilities", ["electric", "internet", "comcast", "xfinity", "verizon", "water bill"]),
        ("Health", ["pharmacy", "walgreens", "cvs", "fitness", "dental"]),
        ("Shopping", ["amazon", "amzn", "target", "walmart", "best buy", "uniqlo", "everlane", "bookshop"])
    ]

    /// The categories Stashed knows without being told, in the order a picker lists them.
    public static let standardCategories = rules.map(\.category) + ["Other", "Uncategorized"]

    public static func category(merchant: String, amount: Decimal) -> String {
        let normalized = merchant.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let padded = " " + normalized + " "
        for rule in rules where rule.terms.contains(where: { padded.contains(" " + $0 + " ") }) {
            return rule.category
        }
        return amount > 0 ? "Income" : "Uncategorized"
    }
}
