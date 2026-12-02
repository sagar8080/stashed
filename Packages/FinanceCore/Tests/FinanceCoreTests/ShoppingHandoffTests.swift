import FinanceCore
import Foundation
import Testing

private let fields = ["action": "compare", "amount": "024.50", "category": "Shopping", "merchant": "MARKET.example"]

@Test func shoppingHandoffRoundTripsTheFourToolbarFields() throws {
    let purchase = try #require(ShoppingHandoff(message: fields))
    #expect(purchase.merchant == "market.example")
    #expect(purchase.amount == "24.5")
    #expect(ShoppingHandoff(url: purchase.url) == purchase)
    let manual = try #require(URL(string: "stashed://shopping?amount=0.01&category=Other"))
    #expect(ShoppingHandoff(url: manual)?.merchant == "")
}

@Test func shoppingHandoffValidatesDecimalAndHostBoundaries() {
    for invalid in ["", "0.00", "1000000000", "-4", "12.345", "2E2", "2\n"] {
        var message = fields
        message["amount"] = invalid
        #expect(ShoppingHandoff(message: message) == nil)
    }
    for invalid in ["", String(repeating: "a", count: 64), "-store.example", "store.example/path", "a..example", "local test", "a.example\n"] {
        var message = fields
        message["merchant"] = invalid
        #expect(ShoppingHandoff(message: message) == nil)
    }
    var maximum = fields
    maximum["amount"] = "999999999.99"
    maximum["merchant"] = "xn--bcher-kva.example"
    #expect(ShoppingHandoff(message: maximum) != nil)
}

@Test func shoppingHandoffRejectsAmbiguousRoutes() throws {
    let query = "?amount=10&category=Dining"
    for raw in ["stashed://other" + query, "stashed://shopping/receipt" + query, "stashed://shopping:81" + query,
                "stashed://account@shopping" + query, "stashed://shopping" + query + "#fragment",
                "stashed://shopping" + query + "&amount=8", "stashed://shopping" + query + "&source=other",
                "stashed://shopping" + query + "&merchant=example.test%2Fprivate"] {
        let url = try #require(URL(string: raw))
        #expect(ShoppingHandoff(url: url) == nil)
    }
}
