import Foundation

/// The only purchase context passed between the Safari toolbar and the app.
/// Prices in this handoff are USD. The optional merchant is a bare ASCII hostname.
public struct ShoppingHandoff: Equatable, Sendable {
    public let amount: String
    public let category: String
    public let merchant: String

    public init?(message: [String: String]) {
        guard message.count == 4, message["action"] == "compare",
              let amount = message["amount"], let category = message["category"],
              let merchant = message["merchant"], !merchant.isEmpty else { return nil }
        self.init(amount: amount, category: category, merchant: merchant)
    }

    public init?(url: URL) {
        guard url.absoluteString.utf8.count <= 1024, url.baseURL == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "stashed", parts.host?.lowercased() == "shopping",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              let items = parts.queryItems, (2...3).contains(items.count) else { return nil }
        var fields: [String: String] = [:]
        for item in items {
            guard ["amount", "category", "merchant"].contains(item.name),
                  fields[item.name] == nil, let value = item.value else { return nil }
            fields[item.name] = value
        }
        guard let amount = fields["amount"], let category = fields["category"] else { return nil }
        self.init(amount: amount, category: category, merchant: fields["merchant"] ?? "")
    }

    private init?(amount: String, category: String, merchant: String) {
        let digits: ClosedRange<UInt8> = 48...57
        guard (1...12).contains(amount.utf8.count), category.utf8.count <= 12,
              ["Groceries", "Dining", "Shopping", "Transport", "Other"].contains(category),
              merchant.utf8.count <= 253 else { return nil }
        let price = amount.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(price.count), (1...9).contains(price[0].utf8.count),
              price.allSatisfy({ $0.utf8.allSatisfy(digits.contains) }),
              price.count == 1 || (1...2).contains(price[1].utf8.count),
              let value = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")), value > 0 else { return nil }
        if !merchant.isEmpty {
            let labels = merchant.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                    label.utf8.allSatisfy { byte in
                        (65...90).contains(byte) || (97...122).contains(byte) || digits.contains(byte) || byte == 45
                    }
            }) else { return nil }
        }
        self.amount = NSDecimalNumber(decimal: value).stringValue
        self.category = category
        self.merchant = merchant.lowercased()
    }

    public var url: URL {
        var parts = URLComponents()
        parts.scheme = "stashed"
        parts.host = "shopping"
        parts.queryItems = [URLQueryItem(name: "amount", value: amount), URLQueryItem(name: "category", value: category)]
        if !merchant.isEmpty { parts.queryItems?.append(URLQueryItem(name: "merchant", value: merchant)) }
        return parts.url! // All components were validated at initialization.
    }
}
