import Foundation
import FinanceCore
import Synchronization
import Testing
@testable import FinanceIntegrations

// Synthetic responses from a developer-run server, with no Plaid credentials.
private let handle = String(repeating: "h", count: 43)
private let serverKey = String(repeating: "k", count: 43)
private let signIn = "https://secure.plaid.com/hl/example"
private func fixture(_ name: String) -> String {
    let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/plaid")!
    return try! String(contentsOf: url, encoding: .utf8)
}

private struct Seen: Sendable {
    let url: URL
    let method: String?
    let authorization: String?
    let body: [String: String]
}

private final class PlaidStub: URLProtocol, @unchecked Sendable {
    private static let seen = Mutex<[String: [Seen]]>([:])
    static func requests(_ name: String) -> [Seen] { seen.withLock { $0[name] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let scenario = String(url.host!.prefix { $0 != "." })
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                bytes.append(buffer, count: count)
            }
        }
        let fields = (try? JSONDecoder().decode([String: String].self, from: bytes)) ?? [:]
        let seen = Seen(url: url, method: request.httpMethod,
                        authorization: request.value(forHTTPHeaderField: "Authorization"), body: fields)
        let calls = Self.seen.withLock { all in
            all[scenario, default: []].append(seen)
            return all[scenario]!.filter { $0.url.path == url.path }.count
        }
        if scenario == "redirect" {
            let other = URL(string: "https://offsite.example/")!
            let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": other.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: other), redirectResponse: response)
            send(response, "")
            return
        }
        let (status, body) = response(scenario: scenario, endpoint: url.lastPathComponent, calls: calls)
        send(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!, body)
    }

    private func send(_ response: HTTPURLResponse, _ text: String) {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func response(scenario: String, endpoint: String, calls: Int) -> (Int, String) {
        let finished = """
        {"added":[],"modified":[],"removed":[],"has_more":false,"next_cursor":"saved",
         "transactions_update_status":"HISTORICAL_UPDATE_COMPLETE"}
        """
        switch endpoint {
        case "start":
            if scenario == "unauthorized" { return (401, #"{"error":"UNAUTHORIZED","echo":"private"}"#) }
            if scenario == "remote-keychain" { return (403, #"{"error":"KEYCHAIN_DENIED"}"#) }
            if scenario == "unknown" { return (409, #"{"error":"PRIVATE_VALUE"}"#) }
            if scenario == "badreply" { return (200, #"{"url":"private"}"#) }
            let url = scenario == "phish" ? "https://secure.plaid.com.other.example/hl/test" : signIn
            return (200, #"{"link_id":"\#(handle)","url":"\#(url)"}"#)
        case "finish":
            return calls == 1 ? (200, #"{"ready":false}"#) : (200, #"{"ready":true}"#)
        case "remove": return (200, "{}")
        case "accounts":
            let accounts = fixture("accounts")
            if scenario == "duplicate" { return (200, accounts.replacingOccurrences(of: "checking", with: "card")) }
            if scenario == "nobalance" { return (200, accounts.replacingOccurrences(of: "42.15", with: "null")) }
            return (200, accounts)
        case "sync":
            let first = fixture("sync")
            switch scenario {
            case "idle": return (200, finished)
            case "earlystatus", "resetstatus", "newstatus":
                if calls == 1 { return (200, first.replacingOccurrences(of: "INITIAL", with: "HISTORICAL")) }
                if scenario == "newstatus" { return (200, finished.replacingOccurrences(of: "HISTORICAL", with: "INITIAL")) }
                if scenario == "resetstatus" && calls == 2 {
                    return (409, #"{"error":"TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"}"#)
                }
                return (200, #"{"added":[],"modified":[],"removed":[],"has_more":false,"next_cursor":"done"}"#)
            case "waiting": return (400, #"{"error":"PRODUCT_NOT_READY"}"#)
            case "invalidcursor": return (200, first.replacingOccurrences(of: "next+2/=", with: ""))
            case "partial": return (200, finished.replacingOccurrences(of: "HISTORICAL", with: "INITIAL"))
            case "empty": return (200, finished.replacingOccurrences(of: "saved", with: ""))
            case "notready": return (200, finished.replacingOccurrences(of: "HISTORICAL_UPDATE_COMPLETE", with: "NOT_READY"))
            case "cycle": return (200, first)
            case "badcurrency": return (200, first.replacingOccurrences(of: "USD", with: "CAD"))
            case "baddate": return (200, first.replacingOccurrences(of: "2026-04-02", with: "2026-02-30"))
            case "orphan": return (200, first.replacingOccurrences(of: "checking", with: "missing"))
            case "mutate", "unstable":
                if calls == 1 { return (200, first) }
                if calls == 2 || scenario == "unstable" {
                    return (409, #"{"error":"TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"}"#)
                }
                return (200, finished.replacingOccurrences(of: "saved", with: "recovered"))
            default: break
            }
            if calls == 1 { return (200, first) }
            return (200, """
            {"added":[
                {"account_id":"card","transaction_id":"second","date":"2026-04-02","amount":20.13,
                 "name":"Cafe","iso_currency_code":"USD","pending":false},
                {"account_id":"card","transaction_id":"payment","date":"2026-04-02","amount":-50,
                 "name":"Bank","iso_currency_code":"USD","pending":false,
                 "personal_finance_category":{"primary":"LOAN_PAYMENTS","detailed":"LOAN_PAYMENTS_CREDIT_CARD_PAYMENT"}}],
             "modified":[{"account_id":"card","transaction_id":"purchase","date":"2026-04-02","amount":22.12,
                          "name":"Cafe","iso_currency_code":"USD","pending":false}],
             "removed":[{"account_id":"card","transaction_id":"hold"},{"account_id":"checking","transaction_id":"cancelled"},
                        {"account_id":null,"transaction_id":"prior"}],
             "next_cursor":"done","has_more":false,"transactions_update_status":"HISTORICAL_UPDATE_COMPLETE"}
            """)
        default: return (404, "{}")
        }
    }
}

private func client(_ name: String, environment: PlaidEnvironment = .sandbox) throws -> PlaidClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PlaidStub.self]
    return try PlaidClient(server: URL(string: "https://\(name).example/")!, bearer: serverKey,
                           environment: environment, session: URLSession(configuration: config))
}

@Test func plaidRequiresAnExplicitOriginAndServerCredential() throws {
    for origin in ["http://127.0.0.1:8181", "http://[::1]:8181/"] {
        let url = try #require(URL(string: origin))
        let preview = try PlaidClient(server: url, bearer: serverKey, environment: .sandbox)
        #expect(preview.environment == .sandbox)
        #expect(throws: ProviderError.self) { try PlaidClient(server: url, bearer: serverKey, environment: .production) }
    }
    for origin in ["https://my-server.example", "https://bank.example:8443/"] {
        let url = try #require(URL(string: origin))
        let server = try PlaidClient(server: url, bearer: serverKey, environment: .production)
        #expect(server.environment == .production)
    }
    for origin in ["http://bank.example", "http://localhost", "http://127.0.0.1.example", "http://127.0.0.2",
                   "http://127.1", "http://[::2]", "https://*.example", "https://user@bank.example",
                   "https://bank.example:0", "https://bank.example/?query", "https://bank.example/#fragment",
                   "https://bank.example/path", "https://bank.example/%2e", "file:///tmp/"] {
        guard let url = URL(string: origin) else { continue }
        #expect(throws: ProviderError.self) { try PlaidClient(server: url, bearer: serverKey, environment: .sandbox) }
    }
    let url = try #require(URL(string: "https://bank.example"))
    for key in ["", "x", String(serverKey.dropLast()), serverKey + "\r\n", serverKey + "+", serverKey + "é", String(repeating: "a", count: 257)] {
        #expect(throws: ProviderError.self) { try PlaidClient(server: url, bearer: key, environment: .production) }
    }
}

@Test func plaidLinkAndDisconnectUseOnlyTheDevelopersServer() async throws {
    let server = try client("flow", environment: .production)
    let link = try await server.start()
    #expect(link.id == handle && link.url.absoluteString == signIn)
    let pending = try await server.finish(linkID: link.id)
    #expect(!pending)
    #expect(try await server.finish(linkID: link.id))
    try await server.remove(linkID: link.id)
    let seen = PlaidStub.requests("flow")
    #expect(seen.map(\.url.path) == ["start", "finish", "finish", "remove"].map { "/v1/plaid/" + $0 })
    #expect(seen.allSatisfy { $0.url.host == "flow.example" && $0.url.query == nil &&
         $0.method == "POST" && $0.authorization == "Bearer " + serverKey })
    #expect(seen.first?.body == ["environment": "production"])
    #expect(seen.dropFirst().allSatisfy { $0.body == ["environment": "production", "link_id": handle] })
    var text = String(reflecting: server) + String(describing: link)
    dump(server, to: &text)
    dump(link, to: &text)
    for value in [handle, serverKey, signIn] { #expect(!text.contains(value)) }
}

@Test func plaidBlocksRedirectsUntrustedHostedLinksAndInvalidHandles() async throws {
    for scenario in ["redirect", "phish", "badreply", "unknown", "unauthorized"] {
        do {
            _ = try await client(scenario).start()
            Issue.record("Unexpected sign-in")
        } catch let error as ProviderError {
            #expect(!error.localizedDescription.lowercased().contains("private"))
            #expect(!error.localizedDescription.contains(serverKey))
        }
    }
    #expect(PlaidStub.requests("offsite").isEmpty)
    let server = try client("invalid")
    await #expect(throws: ProviderError.self) { try await server.finish(linkID: "missing") }
    await #expect(throws: ProviderError.self) { try await server.remove(linkID: handle + "/") }
    await #expect(throws: ProviderError.self) { try await server.sync(linkID: handle, cursor: "now") }
    #expect(PlaidStub.requests("invalid").isEmpty)
}

@Test func plaidSyncFoldsEveryPageByAccountAndTransactionID() async throws {
    let delta = try await client("pages").sync(linkID: handle, cursor: nil)
    #expect(delta.isSandbox)
    let seen = PlaidStub.requests("pages")
    #expect(seen.map(\.url.lastPathComponent) == ["accounts", "sync", "sync"])
    #expect(seen.allSatisfy { $0.body["environment"] == "sandbox" && $0.body["link_id"] == handle })
    #expect(seen.compactMap { $0.body["cursor"] } == ["next+2/="])
    let checking = ImportValue.id("plaid", "bank-one", "checking")
    let card = ImportValue.id("plaid", "bank-one", "card")
    #expect(delta.nextCursor == "done" && delta.historyComplete)
    #expect(delta.suffixes == [checking: "0001", card: "1234"])
    #expect(delta.snapshot.accounts.map(\.kind) == [.checking, .credit])
    #expect(delta.snapshot.balances.map(\.amount) == [Decimal(string: "123.40")!, Decimal(string: "-42.15")!])
    let rows = delta.snapshot.transactions
    #expect(rows.map(\.amount) == ["400.08", "-22.12", "-20.13", "50"].map { Decimal(string: $0)! })
    #expect(rows.first?.date == ImportValue.day("2024-01-05"))
    #expect(rows.first?.category == "Income")
    #expect(rows.last?.category == "Credit Card Payment")
    #expect(rows.allSatisfy { !$0.isPending })
    #expect(rows.map(\.id).contains(ImportValue.id("plaid-tx", card, "purchase")))
    func key(_ account: String, _ id: String) -> TransactionKey {
        TransactionKey(accountID: account, transactionID: ImportValue.id("plaid-tx", account, id))
    }
    let removed = [key(card, "hold"), key(checking, "cancelled"), key(card, "prior"), key(checking, "prior")]
    #expect(Set(delta.removed) == Set(removed))
    #expect(delta.removed.count == removed.count)
}

@Test func plaidSyncRestartsFromOriginalCursorAfterMutation() async throws {
    let delta = try await client("mutate").sync(linkID: handle, cursor: "saved")
    #expect(delta.nextCursor == "recovered")
    #expect(delta.snapshot.transactions.isEmpty && delta.removed.isEmpty)
    #expect(PlaidStub.requests("mutate").compactMap { $0.body["cursor"] } == ["saved", "next+2/=", "saved"])
    let unstable = try client("unstable")
    await #expect(throws: ProviderError.self) { try await unstable.sync(linkID: handle, cursor: "saved") }
    #expect(PlaidStub.requests("unstable").compactMap { $0.body["cursor"] } == ["saved", "next+2/=", "saved", "saved"])
}

@Test func plaidSyncRejectsInvalidPagesAndPreservesEmptyAndPartialStates() async throws {
    for name in ["cycle", "orphan", "badcurrency", "baddate", "empty", "notready", "duplicate", "nobalance"] {
        let server = try client(name)
        await #expect(throws: ProviderError.self) { try await server.sync(linkID: handle, cursor: nil) }
    }
    #expect(PlaidStub.requests("cycle").count == 3)
    let noChanges = try await client("idle").sync(linkID: handle, cursor: "saved")
    #expect(noChanges.nextCursor == "saved" && noChanges.snapshot.transactions.isEmpty)
    #expect(noChanges.historyComplete && noChanges.snapshot.balances.count == 2)
    let partial = try await client("partial").sync(linkID: handle, cursor: nil)
    #expect(!partial.historyComplete)
}

@Test func plaidHistoryStatusBelongsToTheSuccessfulPaginationAttempt() async throws {
    let complete = try await client("earlystatus").sync(linkID: handle, cursor: nil)
    #expect(complete.historyComplete && complete.nextCursor == "done")
    let changed = try await client("newstatus").sync(linkID: handle, cursor: nil)
    #expect(!changed.historyComplete)
    let restarted = try await client("resetstatus").sync(linkID: handle, cursor: nil)
    #expect(!restarted.historyComplete && restarted.snapshot.transactions.isEmpty)
    do {
        _ = try await client("waiting").sync(linkID: handle, cursor: nil)
        Issue.record("An unfinished sync returned a usable cursor")
    } catch ProviderError.plaidNotReady {}
    do {
        _ = try await client("invalidcursor").sync(linkID: handle, cursor: nil)
        Issue.record("A page with a missing continuation cursor was accepted")
    } catch ProviderError.plaidNotReady {
        Issue.record("Malformed pagination would keep polling")
    } catch is ProviderError {}
}

/// Optional integration with the throwaway loopback simulator in Tools/Plaid.
/// Only a generated test password is accepted. No Plaid host is contacted.
@Test(.enabled(if: ProcessInfo.processInfo.environment["STASHED_SIMULATOR_PORT"] != nil))
func plaidLoopbackContract() async throws {
    let env = ProcessInfo.processInfo.environment
    let port = try #require(UInt16(env["STASHED_SIMULATOR_PORT"] ?? ""))
    let bearer = try #require(env["STASHED_TEST_BEARER"])
    let local = try #require(URL(string: "http://127.0.0.1:\(port)"))
    let preview = try PlaidClient(server: local, bearer: bearer, environment: .sandbox)
    #expect(throws: ProviderError.self) { try PlaidClient(server: local, bearer: bearer, environment: .production) }
    let link = try await preview.start()
    #expect(try await preview.finish(linkID: link.id))
    let first = try await preview.sync(linkID: link.id, cursor: nil)
    #expect(first.isSandbox && first.historyComplete && first.nextCursor == "cursor")
    #expect(first.snapshot.accounts.map(\.balance) == [Decimal(string: "-4.15")!])
    #expect(first.snapshot.transactions.map(\.amount).sorted() == [Decimal(string: "-1.22")!, Decimal(string: "1.20")!])
    #expect(first.removed.count == 1)
    let next = try await preview.sync(linkID: link.id, cursor: first.nextCursor)
    #expect(next.nextCursor == first.nextCursor && next.snapshot.transactions.isEmpty && next.removed.isEmpty)
    let duplicate = try await preview.start()
    await #expect(throws: ProviderError.self) { try await preview.finish(linkID: duplicate.id) }
    try await preview.remove(linkID: duplicate.id)
    try await preview.remove(linkID: link.id)
    await #expect(throws: ProviderError.self) { try await preview.sync(linkID: link.id, cursor: nil) }
}

@Test func managedBankSetupUsesCredentialsOnlyForExplicitConfiguration() async throws {
    let log = Mutex<[[String: String]]>([])
    let identifier = UUID()
    let clientID = UUID().uuidString
    let secret = UUID().uuidString
    let local = PlaidClient(profile: identifier, environment: .production) { data in
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        log.withLock { $0.append(fields) }
        switch fields["action"] {
        case "start": return try JSONEncoder().encode(["link_id": handle, "url": signIn])
        case "finish": return Data(#"{"ready":true}"#.utf8)
        case "accounts": return Data(fixture("accounts").utf8)
        case "sync": return Data(#"{"added":[],"modified":[],"removed":[],"has_more":false,"next_cursor":"ok"}"#.utf8)
        default: return Data("{}".utf8)
        }
    }
    _ = try await local.start(clientID: clientID, secret: secret)
    #expect(try await local.finish(linkID: handle))
    let delta = try await local.sync(linkID: handle, cursor: "saved")
    #expect(!delta.isSandbox && delta.nextCursor == "ok")
    _ = try await local.start()
    try await local.rotate(clientID: clientID, secret: secret)
    try await local.remove(linkID: handle)
    let all = log.withLock { $0 }
    #expect(all.compactMap { $0["action"] } == ["start", "finish", "accounts", "sync", "start", "rotate", "remove"])
    #expect(all.allSatisfy { $0["profile"] == identifier.uuidString && $0["environment"] == "production" })
    #expect(all.filter { $0["secret"] != nil || $0["clientID"] != nil }.count == 2)
    #expect(all[3]["cursor"] == "saved")
    #expect(all[0]["secret"] == secret && all[0]["clientID"] == clientID)
    let remote = try client("never-forward", environment: .production)
    await #expect(throws: ProviderError.self) { try await remote.start(clientID: clientID, secret: secret) }
    await #expect(throws: ProviderError.self) { try await remote.rotate(clientID: clientID, secret: secret) }
    #expect(PlaidStub.requests("never-forward").isEmpty)
}

@Test func managedBankFailsClosedAndNeverShowsServiceErrors() async throws {
    let sentinel = UUID().uuidString
    let service = PlaidClient(profile: UUID(), environment: .sandbox) { _ in
        try JSONEncoder().encode(["error": sentinel])
    }
    do {
        _ = try await service.start()
        Issue.record("Unexpected success")
    } catch {
        #expect(!error.localizedDescription.contains(sentinel))
    }
    let uncertain = PlaidClient(profile: UUID(), environment: .production) { _ in
        Data(#"{"error":"EXCHANGE_UNCERTAIN"}"#.utf8)
    }
    await #expect(throws: PlaidHelperError.exchangeUncertain) { try await uncertain.finish(linkID: handle) }
}

@Test func onlyLocalHelperKeychainFailuresPauseTheSharedProfile() async throws {
    for code in ["KEYCHAIN", "KEYCHAIN_DENIED", "KEYCHAIN_CANCELLED", "KEYCHAIN_INTERACTION",
                 "KEYCHAIN_UNAVAILABLE", "KEYCHAIN_SIGNING", "KEYCHAIN_INVALID", "KEYCHAIN_MISSING", "KEYCHAIN_CONFLICT"] {
        let local = PlaidClient(profile: UUID(), environment: .production) { _ in
            try JSONEncoder().encode(["error": code, "echo": "sensitive"])
        }
        do {
            _ = try await local.finish(linkID: handle)
            Issue.record("Accepted an inaccessible bank vault")
        } catch let error as PlaidKeychainError {
            #expect(error.localizedDescription.contains("Keychain"))
            #expect(!error.localizedDescription.contains("sensitive"))
        }
    }
    let remote = try client("remote-keychain", environment: .production)
    await #expect(throws: ProviderError.self) { try await remote.start() }
    let expiredLink = PlaidClient(profile: UUID(), environment: .production) { _ in
        Data(#"{"error":"ITEM_LOGIN_REQUIRED"}"#.utf8)
    }
    await #expect(throws: ProviderError.self) { try await expiredLink.finish(linkID: handle) }
}

// Feed the same posted attributes the helper is allowed to send. No Plaid host,
// credentials or user statements are involved.
private func bankPosting(_ name: String, _ amount: Int, _ primary: String? = nil, _ detailed: String? = nil,
                         account: String = "checking", merchant: String? = nil, confidence: String? = nil,
                         code: String? = nil) -> [String: Any] {
    var row: [String: Any] = [
        "transaction_id": UUID().uuidString, "account_id": account, "date": "2026-08-07",
        "name": name, "amount": amount, "pending": false, "iso_currency_code": "USD"
    ]
    row["merchant_name"] = merchant
    row["transaction_code"] = code
    var category: [String: Any] = ["primary": NSNull()]
    if let primary { category["primary"] = primary }
    category["detailed"] = detailed
    category["confidence_level"] = confidence
    row["personal_finance_category"] = category
    return row
}

private func classifiedBankDelta(_ postings: [[String: Any]]) async throws -> PlaidDelta {
    let page = try JSONSerialization.data(withJSONObject: [
        "added": postings, "modified": [], "removed": [], "has_more": false, "next_cursor": "posted"
    ] as [String: Any])
    let source = PlaidClient(profile: UUID(), environment: .production) { data in
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        return fields["action"] == "accounts" ? Data(fixture("accounts").utf8) : page
    }
    return try await source.sync(linkID: handle, cursor: nil)
}

private func classifiedBankSnapshot(_ postings: [[String: Any]]) async throws -> LedgerSnapshot {
    try await classifiedBankDelta(postings).snapshot
}

@Test func plaidOnlyMarksDetailedReliableDebitsAsStatementCategoryEvidence() async throws {
    let delta = try await classifiedBankDelta([
        bankPosting("Local", 15, "FOOD_AND_DRINK", "FOOD_AND_DRINK_COFFEE", confidence: "HIGH"),
        bankPosting("Press", 20, nil, "GENERAL_MERCHANDISE_BOOKSTORES_AND_NEWSSTANDS"),
        bankPosting("Bakery", 13),
        bankPosting("General", 13, "GENERAL_SERVICES", "GENERAL_SERVICES_OTHER_GENERAL_SERVICES"),
        bankPosting("Restaurant", 15, "FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT", confidence: "MEDIUM"),
        bankPosting("Refund", -15, "FOOD_AND_DRINK", "FOOD_AND_DRINK_COFFEE", confidence: "VERY_HIGH"),
        bankPosting("Mismatched", 15, "GENERAL_SERVICES", "FOOD_AND_DRINK_COFFEE"),
        bankPosting("Card payment", 15, "FOOD_AND_DRINK", "FOOD_AND_DRINK_COFFEE"),
        bankPosting("Credit card payment", 15, "FOOD_AND_DRINK", "FOOD_AND_DRINK_COFFEE")
    ])
    #expect(delta.snapshot.transactions.map(\.category) == [
        "Coffee", "Books", "Dining", "General Services", "Dining", "Coffee", "General Services",
        "Credit Card Payment", "Credit Card Payment"
    ])
    #expect(delta.detailedExpenses == delta.snapshot.transactions.prefix(2).map(\.ledgerKey))
}

@Test func plaidCategoriesRestoreIncomeAndSpendingEvidenceAcrossTaxonomies() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Workshop", -800, "INCOME", "INCOME_WAGES"),
        bankPosting("Acorn", -900, "INCOME", "INCOME_SALARY", confidence: "VERY_HIGH"),
        bankPosting("Studio", -70, "INCOME", "INCOME_CONTRACTOR"),
        bankPosting("The Local", 94, "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES", confidence: "HIGH"),
        bankPosting("Aster", 25, "FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT"),
        bankPosting("Willow", 1200, "RENT_AND_UTILITIES", "RENT_AND_UTILITIES_RENT"),
        bankPosting("Pine", 35, "TRANSPORTATION", "TRANSPORTATION_GAS"),
        bankPosting("Blue", 11, nil, "MEDICAL_PHARMACIES_AND_SUPPLEMENTS"),
        bankPosting("Corner Bakery", 14, "INCOME", "INCOME_SALARY", confidence: "LOW"),
        bankPosting("Unknown vendor", 19, code: "purchase")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Paycheck", "Paycheck", "Business Income", "Groceries", "Dining", "Rent", "Gas", "Pharmacy", "Dining",
        "Unclassified purchases"
    ])
    let ledger = EconomicLedger(snapshot: snapshot)
    #expect(ledger.events.filter { $0.kind == .income }.count == 3)
    #expect(ledger.events.filter { $0.kind == .expense }.count == 7)
}

@Test func plaidPaymentsSavingsAndFeesUseDirectionAndTheOriginalBankDescription() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Card settlement", 250, "LOAN_PAYMENTS", "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT"),
        bankPosting("Payment Thank You", -250, "TRANSFER_IN", account: "card", merchant: "Example Bank"),
        bankPosting("Transfer to HYSA", 300, "TRANSFER_OUT", merchant: "Example Bank"),
        bankPosting("Reserve", -42, "TRANSFER_IN", "TRANSFER_IN_SAVINGS"),
        bankPosting("Reserve", -7, "INCOME", "INCOME_INTEREST_EARNED"),
        bankPosting("Finance", 15, "BANK_FEES", "BANK_FEES_INTEREST_CHARGE", account: "card"),
        bankPosting("Credit", -6, account: "card", code: "interest"),
        bankPosting("Transfer to HYSA service fee", 8, "BANK_FEES", "BANK_FEES_OTHER_BANK_FEES", merchant: "Example Bank"),
        bankPosting("Reserve", 3, code: "bank charge")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Credit Card Payment", "Credit Card Payment", "Savings transfer", "Savings transfer", "Interest",
        "Interest Charges", "Interest Charges", "Fees", "Fees"
    ])
    #expect(snapshot.transactions[1].merchant == "Example Bank")
    let events = EconomicLedger(snapshot: snapshot).events
    #expect(events.filter { $0.kind == .cardPayment && $0.resolution == .paired }.count == 1)
    #expect(events.filter { $0.kind == .savings }.count == 2)
    #expect(events.filter { $0.kind == .income }.count == 1)
    #expect(events.filter { $0.kind == .expense }.count == 4)
}

@Test func plaidGenericPaymentsDoNotProveOwnershipAndRefundsReduceExpenses() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Venmo payment", 15, "TRANSFER_OUT", "TRANSFER_OUT_TRANSFER_OUT_FROM_APPS"),
        bankPosting("Zelle", -25, "TRANSFER_IN", "TRANSFER_IN_TRANSFER_IN_FROM_APPS"),
        bankPosting("Wire", 80, "TRANSFER_OUT", "TRANSFER_OUT_WIRE"),
        bankPosting("Zelle rent", 1500, "TRANSFER_OUT", merchant: "Zelle"),
        bankPosting("Venmo reimbursement", -32, "TRANSFER_IN", merchant: "Venmo"),
        bankPosting("Market", 60, "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES"),
        bankPosting("Market", -10, "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES", code: "refund"),
        bankPosting("Return", -20, "INCOME", code: "refund"),
        bankPosting("Credit", -6, "TRANSFER_IN", "TRANSFER_IN_SAVINGS", confidence: "LOW")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Uncategorized", "Uncategorized", "Uncategorized", "Rent", "Reimbursements", "Groceries", "Groceries",
        "Refunds", "Uncategorized"
    ])
    let rows = EconomicLedger(snapshot: snapshot).presented.snapshot.transactions
    #expect(!rows.contains { $0.isMovement || $0.economicKind == .income })
    let totals = CashTotals(rows.filter { $0.economicKind == .expense })
    #expect(totals.summary.expenses == 1498)
}

@Test func plaidDisbursementsAreNotPayAndAutopayDoesNotHideOrdinaryBills() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Advance", -500, "TRANSFER_IN", "TRANSFER_IN_CASH_ADVANCES_AND_LOANS"),
        bankPosting("Advance", -360, "LOAN_DISBURSEMENTS", "LOAN_DISBURSEMENTS_PERSONAL"),
        bankPosting("Installment", 110, "LOAN_PAYMENTS", "LOAN_PAYMENTS_PERSONAL_LOAN_PAYMENT"),
        bankPosting("Autopay payment", 91, "RENT_AND_UTILITIES", "RENT_AND_UTILITIES_INTERNET_AND_CABLE", merchant: "Fiber"),
        bankPosting("HYSA interest", -9, merchant: "Bank"),
        bankPosting("HYSA transfer fee", 2, merchant: "Bank"),
        bankPosting("Town Square", 13, "LOAN_PAYMENTS", "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT",
                    account: "card", confidence: "LOW", code: "purchase"),
        bankPosting("Wire", -60, "TRANSFER_IN", "TRANSFER_IN_ACCOUNT_TRANSFER")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Transfer", "Transfer", "Loan Payment", "Internet", "Interest", "Fees", "Unclassified purchases", "Uncategorized"
    ])
    let events = EconomicLedger(snapshot: snapshot).events
    #expect(events.filter { $0.kind == .income }.count == 1)
    #expect(events.filter { $0.kind == .expense }.count == 3)
}

@Test func plaidServicesAndGovernmentSpendingKeepTheMostSpecificSupportedPurpose() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Orchard", 250, "GENERAL_SERVICES", "GENERAL_SERVICES_ACCOUNTING_AND_FINANCIAL_PLANNING"),
        bankPosting("Beech", 200, "GENERAL_SERVICES", "GENERAL_SERVICES_CONSULTING_AND_LEGAL"),
        bankPosting("Alder", 45, nil, "GENERAL_SERVICES_POSTAGE_AND_SHIPPING"),
        bankPosting("Alder", -5, "GENERAL_SERVICES", "GENERAL_SERVICES_POSTAGE_AND_SHIPPING", code: "refund"),
        bankPosting("Summit", 75, "GENERAL_SERVICES", "GENERAL_SERVICES_STORAGE"),
        bankPosting("Hill", 91, "GENERAL_SERVICES", "GENERAL_SERVICES_OTHER_GENERAL_SERVICES"),
        bankPosting("Elm", 120, "GOVERNMENT_AND_NON_PROFIT", "GOVERNMENT_AND_NON_PROFIT_GOVERNMENT_DEPARTMENTS_AND_AGENCIES"),
        bankPosting("Elm", 125, "GOVERNMENT_AND_NON_PROFIT", "GOVERNMENT_AND_NON_PROFIT_TAX_PAYMENT"),
        bankPosting("Park", 15, "GOVERNMENT_AND_NON_PROFIT", "GOVERNMENT_AND_NON_PROFIT_DONATIONS"),
        bankPosting("River", 22, "GOVERNMENT_AND_NON_PROFIT", "GOVERNMENT_AND_NON_PROFIT_OTHER_GOVERNMENT_AND_NON_PROFIT"),
        bankPosting("Lake", 24, "GOVERNMENT_AND_NON_PROFIT"),
        bankPosting("GitHub", 14, "GENERAL_SERVICES")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Accounting & Financial Planning", "Legal & Consulting", "Postage & Shipping", "Postage & Shipping",
        "Storage", "General Services", "Government Services", "Taxes", "Charity", "Government & Nonprofits",
        "Government & Nonprofits", "General Services"
    ])
    let rows = EconomicLedger(snapshot: snapshot).presented.snapshot.transactions
    #expect(rows.allSatisfy { $0.economicKind == .expense })
    #expect(CashTotals(rows).summary.expenses == 976)
}

@Test func plaidSeparatesUnknownPurchasesFromUnresolvedMoneyMovement() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Alder", 71, "OTHER", "OTHER_OTHER", code: "purchase"),
        bankPosting("Beech", 72, "GENERAL_SERVICES", "GENERAL_SERVICES_STORAGE", confidence: "LOW", code: "purchase"),
        bankPosting("Corner Bakery", 73, "OTHER", "OTHER_OTHER", code: "purchase"),
        bankPosting("Pine", 74, "OTHER", "OTHER_OTHER"),
        bankPosting("Venmo payment", 75, "GENERAL_SERVICES", "GENERAL_SERVICES_OTHER_GENERAL_SERVICES", code: "purchase"),
        bankPosting("Zelle", 76, "TRANSFER_OUT", "TRANSFER_OUT_TRANSFER_OUT_FROM_APPS", code: "purchase"),
        bankPosting("Transfer to HYSA", 77, "GENERAL_SERVICES", merchant: "Bank"),
        bankPosting("Payment Thank You", -78, "GENERAL_SERVICES", account: "card", merchant: "Bank")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Unclassified purchases", "Unclassified purchases", "Unclassified purchases", "Uncategorized",
        "Uncategorized", "Uncategorized", "Savings transfer", "Credit Card Payment"
    ])
    let rows = EconomicLedger(snapshot: snapshot).presented.snapshot.transactions
    #expect(rows.filter { $0.economicKind == .expense }.count == 3)
    #expect(rows.filter { $0.economicKind == .unresolved }.count == 3)
}

@Test func plaidCategoriesTakePriorityOverConflictingMerchantWords() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Payroll", 24, "FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT", merchant: "DoorDash"),
        bankPosting("Monthly interest", 48, "MEDICAL", "MEDICAL_DENTAL_CARE", confidence: "HIGH"),
        bankPosting("Service fee", 20, "GENERAL_SERVICES", "GENERAL_SERVICES_EDUCATION"),
        bankPosting("Annual fee", -100, "INCOME", "INCOME_WAGES"),
        bankPosting("Interest charge", 12, "GENERAL_MERCHANDISE", "GENERAL_MERCHANDISE_CLOTHING_AND_ACCESSORIES"),
        bankPosting("Spotify", 13, "ENTERTAINMENT", "ENTERTAINMENT_MUSIC_AND_AUDIO"),
        bankPosting("Corner Bakery", 36, "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES", code: "purchase"),
        bankPosting("Interest earned", 17, "TRAVEL", "TRAVEL_LODGING", merchant: "Fir"),
        bankPosting("Payroll", 28, "GENERAL_SERVICES", merchant: "Oak"),
        bankPosting("Annual fee", 9, "OTHER", "OTHER_OTHER", code: "purchase")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Dining", "Dental", "Education", "Paycheck", "Clothing", "Movies & Music",
        "Groceries", "Hotels", "General Services", "Unclassified purchases"
    ])
}

@Test func plaidBroadAndDetailOnlySpendingDoesNotInventSpecificPurchases() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Coffee", 8, "FOOD_AND_DRINK"),
        bankPosting("Cafe", 7, nil, "FOOD_AND_DRINK_VENDING_MACHINES"),
        bankPosting("Corner Bakery", 5, "FOOD_AND_DRINK", "FOOD_AND_DRINK_OTHER_FOOD_AND_DRINK"),
        bankPosting("Apple Store", 11, nil, "GENERAL_MERCHANDISE_ONLINE_MARKETPLACES"),
        bankPosting("Gym", 56, nil, "MEDICAL_NURSING_CARE"),
        bankPosting("Fitness", 30, nil, "PERSONAL_CARE_LAUNDRY_AND_DRY_CLEANING"),
        bankPosting("Fuel", 38, nil, "TRANSPORTATION_BIKES_AND_SCOOTERS"),
        bankPosting("Internet", 40, nil, "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY"),
        bankPosting("Parking", 33, "TRANSPORTATION", "MEDICAL_PRIMARY_CARE"),
        bankPosting("Salon", 14, "PERSONAL_CARE", "PERSONAL_CARE_HAIR_AND_BEAUTY", confidence: "UNKNOWN", code: "purchase")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Food & Drink", "Vending Machines", "Food & Drink", "Online Marketplaces", "Nursing Care",
        "Laundry & Dry Cleaning", "Bikes & Scooters", "Gas & Electricity", "Transport", "Unclassified purchases"
    ])
}

@Test func plaidReversalsAndCardRepaymentsRetainTheirFinancialPurpose() async throws {
    let snapshot = try await classifiedBankSnapshot([
        bankPosting("Charge reversal", -32, "INCOME", "INCOME_OTHER", merchant: "Orchid"),
        bankPosting("Purchase reversal", -20, "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES"),
        bankPosting("Payment Thank You", -60, "GENERAL_SERVICES", account: "card", merchant: "Issuer"),
        bankPosting("Credit card payment", 60, "GENERAL_SERVICES", merchant: "Issuer"),
        bankPosting("Service fee", -11, "BANK_FEES", "BANK_FEES_OVERDRAFT_FEES", code: "refund"),
        bankPosting("Payroll reversal", 15, "INCOME", "INCOME_SALARY"),
        bankPosting("Venmo", -40, "TRANSFER_IN", "TRANSFER_IN_TRANSFER_IN_FROM_APPS")
    ])
    #expect(snapshot.transactions.map(\.category) == [
        "Refunds", "Groceries", "Credit Card Payment", "Credit Card Payment", "Fees", "Paycheck", "Uncategorized"
    ])
    let ledger = EconomicLedger(snapshot: snapshot)
    #expect(ledger.events.filter { $0.kind == .cardPayment && $0.resolution == .paired }.count == 1)
    #expect(ledger.events.filter { $0.kind == .income }.count == 1)
}

@Test func plaidUsesExactDecimalAmountsAndDoesNotInvertAnOverpaidCardBalance() async throws {
    func read(_ current: String, _ charge: String, type: String = "credit", currency: String = "USD") async throws -> LedgerSnapshot {
        let source = PlaidClient(profile: UUID(), environment: .production) { data in
            let fields = try JSONDecoder().decode([String: String].self, from: data)
            if fields["action"] == "accounts" {
                return Data("""
                    {"item":{"item_id":"fixture","institution_name":"Bank"},"accounts":[
                        {"account_id":"a","name":"Test","type":"\(type)","subtype":"checking",
                         "balances":{"current":\(current),"iso_currency_code":"\(currency)"}}]}
                    """.utf8)
            }
            return Data("""
                {"added":[{"transaction_id":"one","account_id":"a","amount":\(charge),"date":"2026-01-01",
                           "name":"Store","pending":false,"iso_currency_code":"\(currency)"}],
                 "modified":[],"removed":[],"has_more":false,"next_cursor":"ok"}
                """.utf8)
        }
        return try await source.sync(linkID: handle, cursor: nil).snapshot
    }
    let precise = try await read("-0.01", "90071992547409.93")
    #expect(precise.accounts.first?.balance == Decimal(string: "0.01"))
    #expect(precise.balances.first?.amount == Decimal(string: "0.01"))
    #expect(precise.transactions.first?.amount == Decimal(string: "-90071992547409.93"))
    let deposit = try await read("90071992547409.93", "-0.01", type: "depository")
    #expect(deposit.accounts.first?.balance == Decimal(string: "90071992547409.93"))
    #expect(deposit.transactions.first?.amount == Decimal(string: "0.01"))
    await #expect(throws: ProviderError.self) { try await read("0.005", "10") }
    await #expect(throws: ProviderError.self) { try await read("10", "0.005", type: "depository") }
    await #expect(throws: ProviderError.self) { try await read("10", "0.50", currency: "JPY") }
    let fine = try await read("1.234", "0.001", currency: "KWD")
    #expect(fine.accounts.first?.balance == Decimal(string: "-1.234"))
    #expect(fine.transactions.first?.amount == Decimal(string: "-0.001"))
    let valuation = try await read("0.005", "0.005", type: "investment")
    #expect(valuation.accounts.first?.balance == Decimal(string: "0.005"))
}

@Test func trialRefreshNeedsForegroundProductionAndExplicitConfirmation() async throws {
    let actions = Mutex<[String]>([])
    let exchange: PlaidClient.Exchange = { data in
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        actions.withLock { $0.append(fields["interaction"] ?? "") }
        if fields["action"] == "status" { return Data(#"{"needsAttention":false,"success":42}"#.utf8) }
        return Data("{}".utf8)
    }
    let silent = PlaidClient(profile: UUID(), environment: .production, background: true, exchange: exchange)
    let preview = PlaidClient(profile: UUID(), environment: .sandbox, exchange: exchange)
    let user = PlaidClient(profile: UUID(), environment: .production, exchange: exchange)
    await #expect(throws: ProviderError.self) { try await silent.requestTrialRefresh(linkID: handle, confirmedFreeTrial: true) }
    await #expect(throws: ProviderError.self) { try await preview.requestTrialRefresh(linkID: handle, confirmedFreeTrial: true) }
    await #expect(throws: ProviderError.self) { try await user.requestTrialRefresh(linkID: handle, confirmedFreeTrial: false) }
    let status = try await silent.status(linkID: handle)
    #expect(status.success == Date(timeIntervalSinceReferenceDate: 42))
    try await user.requestTrialRefresh(linkID: handle, confirmedFreeTrial: true)
    await #expect(throws: ProviderError.self) { try await silent.status(linkID: handle, manualSync: true) }
    await #expect(throws: ProviderError.self) { try await preview.status(linkID: handle, manualSync: true) }
    _ = try await user.status(linkID: handle, manualSync: true)
    _ = try await user.status(linkID: handle)
    #expect(actions.withLock { $0 } == ["silent", "confirmedFreeTrial", "manualSync", "silent"])
}

@Test func pendingPayrollReplacementAcrossPagesIsOnePostedCredit() async throws {
    var pending = bankPosting("Fixture Payroll", -200)
    pending["pending"] = true
    var final = bankPosting("Fixture Payroll", -200, "INCOME", "INCOME_WAGES")
    final["pending_transaction_id"] = pending["transaction_id"]
    func page(_ row: [String: Any], more: Bool) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["added": [row], "modified": [], "removed": [],
            "has_more": more, "next_cursor": more ? "second" : "done", "transactions_update_status": "HISTORICAL_UPDATE_COMPLETE"])
    }
    let first = try page(pending, more: true), second = try page(final, more: false)
    let client = PlaidClient(profile: UUID(), environment: .production) { data in
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        if fields["action"] == "accounts" { return Data(fixture("accounts").utf8) }
        return fields["cursor"] == "second" ? second : first
    }
    let result = try await client.sync(linkID: handle, cursor: nil)
    #expect(result.pendingCredits == nil)
    #expect(result.snapshot.transactions.map(\.amount) == [200])
    #expect(result.snapshot.transactions.first?.category == "Paycheck")
    #expect(result.removed.count == 1)
}
