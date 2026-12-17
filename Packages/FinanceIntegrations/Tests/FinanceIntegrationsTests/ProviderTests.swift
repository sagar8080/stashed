import Foundation
import FinanceCore
import Testing
@testable import FinanceIntegrations

@Test func csvKeepsIdenticalPurchasesAndStableIDs() throws {
    let text = "date,description,amount,category\r\n2026-11-05,\"Cafe, Inc.\",\"(1,200.55)\",Dining\r\n11/5/2026,\"Cafe, Inc.\",-1200.55,Dining\r\n"
    let make = { try CSVImportProvider(data: Data(text.utf8), accountName: "Checking", closingBalance: 990) }
    let imported = try make().snapshot
    let repeated = try make().snapshot
    #expect(imported == repeated)
    #expect(imported.transactions.count == 2)
    #expect(Set(imported.transactions.map(\.id)).count == 2)
    #expect(imported.transactions[0].amount == Decimal(string: "-1200.55"))
    #expect(imported.transactions[0].merchant == "Cafe, Inc.")
    #expect(imported.accounts.first?.balance == 990)
}

@Test func csvRejectsInvalidRowsWithoutPartialImport() {
    for row in ["2026-02-30,Cafe,-2", "2026-02-03,Cafe,-4x", "2026-02-03,\"Cafe,-5"] {
        let text = "date,merchant,amount\n2026-02-02,First,-6\n" + row
        #expect(throws: ProviderError.self) { try CSVImportProvider(data: Data(text.utf8), accountName: "Checking", closingBalance: 4) }
    }
}

@Test func ofxParsesBothSGMLAndXMLWithoutUsingAvailableBalance() throws {
    let body = """
    <OFX><CREDITCARDMSGSRSV1><CCSTMTTRNRS><CCSTMTRS>
    <CURDEF>USD</CURDEF><CCACCTFROM><ACCTID>12345678</ACCTID></CCACCTFROM>
    <BANKTRANLIST><STMTTRN><FITID>bank-tx</FITID><TRNAMT>-8.92</TRNAMT>
    <DTPOSTED>20261101140000[-5:EST]</DTPOSTED><NAME>Cafe &amp; Bakery</NAME></STMTTRN></BANKTRANLIST>
    <LEDGERBAL><BALAMT>-105.30</BALAMT><DTASOF>20261130</DTASOF></LEDGERBAL>
    <AVAILBAL><BALAMT>1300</BALAMT><DTASOF>20261101</DTASOF></AVAILBAL>
    </CCSTMTRS></CCSTMTTRNRS></CREDITCARDMSGSRSV1></OFX>
    """
    let xml = try OFXImportProvider(data: Data(body.utf8)).snapshot
    let sgml = body.replacingOccurrences(of: #"</(CURDEF|ACCTID|FITID|TRNAMT|DTPOSTED|NAME|BALAMT|DTASOF)>"#, with: "", options: .regularExpression)
    let legacy = try OFXImportProvider(data: Data(("OFXHEADER:100\r\n\r\n" + sgml).utf8)).snapshot
    #expect(xml == legacy)
    #expect(xml.accounts.first?.kind == .credit)
    #expect(xml.balances.first?.amount == Decimal(string: "-105.30"))
    #expect(xml.transactions.first?.merchant == "Cafe & Bakery")
    #expect(xml.transactions.first?.category == "Dining")
    // A posting date is the day as written, at local noon, whatever zone the file names.
    #expect(xml.balances.first?.date == ImportValue.day(year: 2026, month: 11, day: 30))
    #expect(xml.transactions.first?.date == ImportValue.day(year: 2026, month: 11, day: 1))
}

@Test func ofxPreservesConvertedAmountsAndRejectsUnconvertedBalanceScopes() throws {
    let template = """
    <OFX><STMTRS><CURDEF>USD</CURDEF><BANKACCTFROM><BANKID>Bank</BANKID><ACCTID>account</ACCTID></BANKACCTFROM>
    <BANKTRANLIST><STMTTRN><FITID>test1</FITID><TRNAMT>-11.41</TRNAMT><DTPOSTED>20260115</DTPOSTED>
    <ORIGCURRENCY><CURRATE>1.141</CURRATE><CURSYM>EUR</CURSYM></ORIGCURRENCY></STMTTRN></BANKTRANLIST>
    <LEDGERBAL><DTASOF>20260131</DTASOF><BALAMT>150.15</BALAMT></LEDGERBAL></STMTRS></OFX>
    """
    #expect(try OFXImportProvider(data: Data(template.utf8)).snapshot.transactions.first?.amount == Decimal(string: "-11.41"))
    let foreign = "<CURRENCY><CURRATE>1.141</CURRATE><CURSYM>EUR</CURSYM></CURRENCY>"
    let local = "<CURRENCY><CURRATE>1</CURRATE><CURSYM>USD</CURSYM></CURRENCY>"
    for end in ["</STMTRS>", "</BANKTRANLIST>", "</STMTTRN>", "</LEDGERBAL>"] {
        #expect(throws: ProviderError.self) {
            try OFXImportProvider(data: Data(template.replacingOccurrences(of: end, with: foreign + end).utf8))
        }
        #expect(try OFXImportProvider(data: Data(template.replacingOccurrences(of: end, with: local + end).utf8)).snapshot.balances.first?.amount == Decimal(string: "150.15"))
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let status: Int
        let body: String
        switch url.path {
        case "/claim/new" where request.httpMethod == "POST":
            status = 200
            body = "https://name:p%40ss@simplefin.example/feed"
        case "/feed/accounts" where request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("name:p@ss".utf8).base64EncodedString()
            && url.user == nil && url.password == nil && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "version", value: "2")) == true:
            status = 200
            body = """
            {"errlist":[],"connections":[{"conn_id":"abc","name":"My bank"}],"accounts":[
              {"id":"a","name":"Checking","conn_id":"abc","currency":"USD","balance":"956.58","balance-date":200000,
               "transactions":[{"id":"t","posted":150000,"amount":"-43.42","description":"Whole Foods"},
                               {"id":"p","posted":0,"amount":"-10","description":"Pending","pending":true}]},
              {"id":"b","name":"Savings","conn_id":"abc","currency":"USD","balance":"10.23","balance-date":200000,
               "transactions":[{"id":"t","posted":150000,"amount":"10.23","description":"Interest earned"}]}]}
            """
        case "/range/accounts":
            let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let start = Int(parameters.first { $0.name == "start-date" }?.value ?? "")
            let end = Int(parameters.first { $0.name == "end-date" }?.value ?? "")
            if let start, let end, end - start <= 45 * 86_400, end > start {
                status = 200
                body = """
                {"accounts":[{"id":"a","name":"Checking","currency":"USD","balance":"3","balance-date":\(end),
                "transactions":[{"id":"t\(start)","posted":\(start + 1),"amount":"-1","description":"Coffee"}]}]}
                """
            } else {
                status = 400
                body = ""
            }
        case "/precision/accounts", "/subcent/accounts", "/balance-scale/accounts":
            status = 200
            let amount = url.path == "/subcent/accounts" ? "-0.005" : "-90071992547409.93"
            let balance = url.path == "/balance-scale/accounts" ? "0.005" : "-0.01"
            body = """
                {"accounts":[{"id":"fixture","name":"Credit card","currency":"USD","balance":"\(balance)","balance-date":200000,
                  "transactions":[{"id":"debit","posted":150000,"amount":"\(amount)","description":"Shop"}]}]}
                """
        case "/partial/accounts":
            status = 200
            body = #"{"accounts":[],"errlist":[{"code":"con.auth","msg":"Reconnect. Sample private service note."}]}"#
        default: status = 403; body = ""
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func stubSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: config)
}

@Test func simpleFINClaimsAndFetchesOneReadOnlyBatch() async throws {
    let session = stubSession()
    let token = Data("https://simplefin.example/claim/new".utf8).base64EncodedString()
    let access = try await SimpleFINProvider.claim(setupToken: token, session: session)
    let provider = try SimpleFINProvider(accessURL: access, session: session)
    let result = try await provider.fetchSnapshot(from: Date(timeIntervalSince1970: 100000), to: Date(timeIntervalSince1970: 200000))
    #expect(result.accounts.count == 2)
    #expect(result.accounts.first?.institution == "My bank")
    #expect(result.balances.contains { $0.amount == Decimal(string: "956.58") })
    #expect(result.transactions.count == 2)
    #expect(Set(result.transactions.map(\.id)).count == 2)
    #expect(result.transactions.contains { $0.category == "Groceries" })
}

@Test func simpleFINBackfillsUsingBoundedWindows() async throws {
    let provider = try SimpleFINProvider(accessURL: "https://name:pass@simplefin.example/range", session: stubSession())
    let start = Date(timeIntervalSince1970: 86_400)
    let snapshot = try await provider.fetchSnapshot(from: start, to: start.addingTimeInterval(90 * 86_400))
    #expect(snapshot.accounts.count == 1)
    #expect(snapshot.transactions.count == 2)
    #expect(snapshot.balances.count == 2)
    #expect(snapshot.accounts.first?.asOf == snapshot.balances.last?.date)
}

@Test func simpleFINPreservesLedgerSignsAndExactCentsAndRejectsSubcentCash() async throws {
    func read(_ path: String) async throws -> LedgerSnapshot {
        let provider = try SimpleFINProvider(accessURL: "https://name:pass@simplefin.example/" + path, session: stubSession())
        return try await provider.fetchSnapshot(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 300_000))
    }
    let exact = try await read("precision")
    #expect(exact.accounts.first?.balance == Decimal(string: "-0.01"))
    #expect(exact.transactions.first?.amount == Decimal(string: "-90071992547409.93"))
    await #expect(throws: ProviderError.self) { try await read("subcent") }
    await #expect(throws: ProviderError.self) { try await read("balance-scale") }
}

@Test func simpleFINErrorsAreVisibleAndRedacted() async throws {
    let provider = try SimpleFINProvider(accessURL: "https://u:p@simplefin.example/partial", session: stubSession())
    do {
        _ = try await provider.fetchAccounts()
        Issue.record("Expected a provider warning.")
    } catch {
        #expect(error.localizedDescription == "A bank connection needs attention. Check your connections with your SimpleFIN provider.")
    }
    #expect(throws: ProviderError.self) { try SimpleFINProvider(accessURL: "http://u:p@example.org") }
}

@Test func simpleFINRequestsStayOnTheAuthorizedEndpoint() throws {
    let base = try #require(URL(string: "https://bank.example/finance/accounts?version=2"))
    var original = URLRequest(url: base)
    original.setValue("Basic fixture", forHTTPHeaderField: "Authorization")
    func redirected(_ url: String, method: String = "GET") -> URLRequest? {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        return SimpleFINRedirectPolicy.redirected(original: original, proposed: request)
    }
    let canonical = try #require(redirected("https://bank.example:443/finance/accounts/?version=2"))
    #expect(canonical.value(forHTTPHeaderField: "Authorization") == "Basic fixture")
    #expect(redirected("https://bank.example/help?version=2") == nil)
    #expect(redirected("https://other.example/finance/accounts?version=2") == nil)
    #expect(redirected("https://bank.example:8443/finance/accounts?version=2") == nil)
    #expect(redirected("http://bank.example/finance/accounts?version=2") == nil)
    #expect(redirected("https://bank.example/finance/accounts?version=1") == nil)
    original = URLRequest(url: URL(string: "https://bank.example/claim/sample")!)
    original.httpMethod = "POST"
    #expect(redirected("https://bank.example/claim/sample/") == nil)
    #expect(redirected("https://bank.example/claim/sample/", method: "POST")?.httpMethod == "POST")
}

@Test func simpleFINDescriptionsAndReflectionContainNoCredentials() throws {
    let provider = try SimpleFINProvider(accessURL: "https://sample:private-value@bank.example/private-route", session: stubSession())
    #expect(String(describing: provider) == "SimpleFINProvider")
    #expect(String(reflecting: provider) == "SimpleFINProvider")
    #expect(Mirror(reflecting: provider).children.compactMap(\.label) == ["id"])
}

@Test func simpleFINHonorsResponseLimitWithoutAContentLength() async throws {
    let url = try #require(URL(string: "https://simplefin.example/partial/accounts"))
    let request = URLRequest(url: url)
    await #expect(throws: ProviderError.self) {
        _ = try await SimpleFINProvider.send(request, session: stubSession(), limit: 16)
    }
    let (_, status) = try await SimpleFINProvider.send(request, session: stubSession(), limit: 1024)
    #expect(status == 200)
}

@Test func ofxBudgetRejectsPartialSnapshots() throws {
    let data = Data("""
    <OFX><STMTRS><CURDEF>USD</CURDEF><BANKACCTFROM><BANKID>Bank</BANKID><ACCTID>Sample</ACCTID></BANKACCTFROM>
    <LEDGERBAL><BALAMT>15.50</BALAMT><DTASOF>20261201</DTASOF></LEDGERBAL></STMTRS></OFX>
    """.utf8)
    #expect(try OFXImportProvider(data: data).snapshot.accounts.count == 1)
    #expect(throws: ProviderError.self) { try OFXImportProvider(data: data, elementLimit: 5) }
}
