import Foundation
import Testing
import FinanceCore
@testable import FinanceIntegrations

@Test func detailsUseResolvedAccountsAndNeverBookTradesAsIncome() throws {
    let raw = #"""
    {"incomplete":false,"terms":[{"account_id":"card","minimum_payment_amount":30,"aprs":[{"apr_type":"purchase_apr","apr_percentage":16.9}]}],
      "portfolio":{"holdings":[{"account_id":"broker","security_id":"fund","iso_currency_code":"USD","institution_price_as_of":"2026-01-15","quantity":10,"institution_price":9,"institution_value":90}],
      "securities":[{"security_id":"fund","ticker_symbol":"TEST"}]},
      "trades":[{"account_id":"broker","investment_transaction_id":"1","date":"2026-01-12","type":"cash","subtype":"dividend","iso_currency_code":"USD","amount":-2.03}]}
    """#
    let reply = try JSONDecoder().decode(DetailReply.self, from: Data(raw.utf8))
    let accounts = [FinancialAccount(id: "saved", name: "Fund", institution: "", kind: .investment, currency: "USD", balance: 90, asOf: .now),
                    FinancialAccount(id: "old", name: "Card", institution: "", kind: .credit, currency: "USD", balance: -55, asOf: .now)]
    let mapping = [ImportValue.id("plaid","one","broker"): "saved", ImportValue.id("plaid","one","card"): "old"]
    let mapped = try reply.project("one", mapping: mapping, accounts: accounts)
    #expect(mapped.positions["saved"]?.first?.value == 90)
    #expect(mapped.events["saved"]?.first?.cash == Decimal(string: "2.03"))
    #expect(mapped.terms.first?.accountID == "old")
    #expect(mapped.terms.first?.apr == 16.9)
    let foreign = try reply.project("two", mapping: [:], accounts: accounts)
    #expect(foreign.positions.isEmpty && foreign.terms.isEmpty && foreign.events.isEmpty)
}

@Test func priceHistoryRequiresExactDatesAndCurrency() throws {
    let header = "date,symbol,currency,close\n"
    let input = header + "2025-01-31,TEST,USD,100\n2025-02-28,TEST,USD,120"
    let prices = try MarketHistory.csv(Data(input.utf8), currency:"USD")
    let a = try #require(ImportValue.day("2025-01-31")), b = try #require(ImportValue.day("2025-02-28"))
    #expect(prices.returnRate(from:a, to:b, calendar:.current) == Decimal(string:"0.2"))
    #expect(prices.returnRate(from:a, to:b.addingTimeInterval(86400), calendar:.current) == nil)
    for bad in ["2025-01-31,TEST,USD,99", "2025-02-29,TEST,USD,90", "2025-01-02,TEST,CAD,90",
                "2025-01-02,NA,USD,91", "2025-01-02,TEST,USD,0", "2025-01-02,TEST,USD,9x"] {
        #expect(throws: MarketHistory.Failure.self) { try MarketHistory.csv(Data((input + "\n" + bad).utf8), currency:"USD") }
    }
    let response = Data(#"{"Meta Data":{"2. Symbol":"ABC","3. Last Refreshed":"2025-01-31"},"Time Series (Daily)":{"2025-01-31":{"4. close":"8.0001"}}}"#.utf8)
    #expect(try MarketHistory.daily(response,symbol:"ABC").prices.first?.price == Decimal(string:"8.0001"))
    #expect(throws: MarketHistory.Failure.self) { try MarketHistory.daily(response,symbol:"DEF") }
}

@Test func malformedHoldingsAndCancelledTradesCannotPolluteGoodRecords() throws {
    let raw = #"""
    {"incomplete":false,"portfolio":{"holdings":[
    {"account_id":"a","security_id":"x","iso_currency_code":"USD","institution_price_as_of":"2025-01-15","quantity":2,"institution_price":5,"institution_value":10},
    {"account_id":"a","security_id":"y","iso_currency_code":"EUR"}],
    "securities":[{"security_id":"x","ticker_symbol":"TEST"}]},
    "trades":[{"account_id":"a","investment_transaction_id":"1","date":"2025-01-12","type":"sell","security_id":"x","iso_currency_code":"USD","amount":-7},
    {"account_id":"a","investment_transaction_id":"2","date":"2025-01-13","type":"cash","iso_currency_code":"USD","amount":-2},
    {"account_id":"a","investment_transaction_id":"3","cancel_transaction_id":"2","date":"2025-01-13","type":"cash","iso_currency_code":"USD","amount":2}]}
    """#
    let reply = try JSONDecoder().decode(DetailReply.self, from:Data(raw.utf8))
    let owner = FinancialAccount(id:"stored",name:"Fund",institution:"",kind:.investment,currency:"USD",balance:10,asOf:.now)
    let mapped = try reply.project("one",mapping:[ImportValue.id("plaid","one","a"):"stored"],accounts:[owner])
    #expect(mapped.incomplete && mapped.positions["stored"]?.count == 1)
    #expect(mapped.events["stored"]?.count == 1 && mapped.events["stored"]?.first?.symbol == "TEST")
}

@Test func productUpdatesRequireForegroundProductionAndValidatedHostedURL() async throws {
    let id = String(repeating: "z", count: 43)
    let client = PlaidClient(profile:UUID(), environment:.production) { data in
        let fields = try JSONDecoder().decode([String:String].self,from:data)
        #expect(fields["handle"] == id && fields["interaction"] == "trialDetails")
        #expect(fields["clientID"] == nil && fields["secret"] == nil)
        return Data(#"{"url":"https://secure.plaid.com.example/hl/test"}"#.utf8)
    }
    await #expect(throws: ProviderError.self) { try await client.upgrade(linkID:id) }
    for mode in [PlaidEnvironment.sandbox, .production] {
        let restricted = PlaidClient(profile:UUID(),environment:mode,background:mode == .production) { _ in
            Issue.record("Restricted upgrade reached the helper")
            throw CancellationError()
        }
        await #expect(throws: ProviderError.self) { try await restricted.upgrade(linkID:id) }
        await #expect(throws: ProviderError.self) { try await restricted.confirmUpgrade(linkID:id) }
    }
    let reader = PlaidClient(profile:UUID(),environment:.production,background:true) { data in
        let fields = try JSONDecoder().decode([String:String].self,from:data)
        #expect(fields["action"] == "wealth" && fields["interaction"] == "silent")
        return Data(#"{"terms":[],"incomplete":false}"#.utf8)
    }
    let result = try await reader.details(linkID:id,mapping:[:],accounts:[])
    #expect(!result.incomplete)
}

@Test func bankUpdateDistinguishesLocalAndHostedFailuresWithoutExposingReplies() async throws {
    let handle = String(repeating: "z", count: 43)
    let valid = PlaidClient(profile: UUID(), environment: .production) { data in
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        #expect(fields["action"] == "upgrade" && fields["handle"] == handle)
        return Data(#"{"url":"https://secure.plaid.com/hl/demo"}"#.utf8)
    }
    #expect(try await valid.upgrade(linkID: handle) == .signIn(URL(string: "https://secure.plaid.com/hl/demo")!))
    let authorized = PlaidClient(profile: UUID(), environment: .production) { _ in Data(#"{"ready":true}"#.utf8) }
    #expect(try await authorized.upgrade(linkID: handle) == .ready)
    for invalid in [#"{"ready":false}"#, #"{}"#, #"{"ready":true,"url":"https://secure.plaid.com/hl/demo"}"#] {
        let client = PlaidClient(profile: UUID(), environment: .production) { _ in Data(invalid.utf8) }
        await #expect(throws: ProviderError.self) { try await client.upgrade(linkID: handle) }
    }
    let sentinel = UUID().uuidString
    for (code, phrase) in [
        ("BAD_REQUEST", "before contacting Plaid"),
        ("LINK_REQUEST_REJECTED", "No specific reason"),
        ("INVALID_REQUEST", "Stashed’s request"),
        ("INVALID_CONFIGURATION", "Link configuration"),
        ("INVALID_LINK_CUSTOMIZATION", "Link configuration"),
        ("UNAUTHORIZED_ENVIRONMENT", "environment"),
        ("UNAUTHORIZED_ROUTE_ACCESS", "team’s permissions"),
        ("INVALID_PRODUCT", "requested products"),
        ("ADDITIONAL_CONSENT_REQUIRED", "confirmed permission"),
        ("LINK_NOT_READY", "Finish signing in"),
        ("LINK_RESPONSE_INVALID", "No page was opened"),
        ("PRODUCTS_NOT_SUPPORTED", "still sync transactions"),
        ("UPSTREAM_ERROR", "still saved"),
        ("local", "No request was sent")
    ] {
        let client = PlaidClient(profile: UUID(), environment: .production) { _ in
            #expect(code != "local")
            return try JSONEncoder().encode(["error": code, "message": sentinel])
        }
        do {
            _ = try await client.upgrade(linkID: code == "local" ? "invalid" : handle)
            Issue.record("Unexpected bank update")
        } catch {
            #expect(error.localizedDescription.contains(phrase))
            #expect(!error.localizedDescription.contains(sentinel))
        }
    }
}
