import Foundation

// Offline regression checks. Every upstream request must match a scripted
// endpoint. The vault round-trips its state between calls, entirely in memory.
private func check(_ condition: Bool, line: UInt = #line) {
    precondition(condition, "Bank engine check failed at line \(line)")
}

private final class Memory: BankStore, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?
    private var savesBeforeFailure: Int?

    func failSave(after count: Int) { lock.withLock { savesBeforeFailure = count } }
    func load() throws -> BankState? {
        try lock.withLock { try bytes.map { try JSONDecoder().decode(BankState.self, from: $0) } }
    }
    func save(_ state: BankState?) throws {
        try lock.withLock {
            if let count = savesBeforeFailure {
                savesBeforeFailure = count > 0 ? count - 1 : nil
                if count == 0 { throw BankFailure("VAULT") }
            }
            bytes = try state.map { try JSONEncoder().encode($0) }
        }
    }
}

private actor Script: BankSender {
    private var replies: [(BankEndpoint, Data, Int)] = []
    private var calls: [URLRequest] = []
    let environment: String

    init(_ environment: String) { self.environment = environment }

    func expect(_ endpoint: BankEndpoint, _ json: String, _ status: Int = 200) {
        replies.append((endpoint, Data(json.utf8), status))
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        check(!replies.isEmpty)
        let (expected, body, status) = replies.removeFirst()
        check(request.url?.scheme == "https")
        check(request.url?.host == environment + ".plaid.com")
        check(request.url?.path == expected.rawValue && request.httpMethod == "POST")
        check(request.url?.query == nil && request.url?.user == nil)
        check(request.value(forHTTPHeaderField: "Plaid-Version") == "2020-09-14")
        calls.append(request)
        if status == 0 { throw URLError(.timedOut) }
        return (body, status)
    }

    func last() -> URLRequest {
        check(replies.isEmpty)
        return calls.last!
    }
}

private let hosted = #"{"hosted_link_url":"https://secure.plaid.com/hl/demo","link_token":"private-session"}"#
private let candidate = #"{"link_sessions":[{"results":{"item_add_results":[{"public_token":"private-code"}]}}]}"#
private let institution = #"{"institution":{"institution_id":"test","name":"Example"}} "#
private let revoked = #"{"request_id":"private-removal"}"#

private func item(_ id: String) -> String {
    #"{"item_id":"private-\#(id)","access_token":"private-key-\#(id)"}"#
}

private func snapshot(_ id: String, mask: String = "1111") -> String {
    #"""
    {"item":{"item_id":"private-\#(id)","institution_id":"test","webhook":"private-hook"},
     "accounts":[{"account_id":"A\#(id)","name":"Card","mask":"\#(mask)","type":"credit","subtype":"credit card",
     "official_name":"private-name","persistent_account_id":"private-id-\#(id)",
     "balances":{"current":120.27,"iso_currency_code":"USD","extra":"private-note"}}]}
    """#
}

private struct Rig: Sendable {
    let memory = Memory()
    let script: Script
    let profile = UUID()
    let client = UUID().uuidString
    let secret = UUID().uuidString

    init(environment: String = "production") { script = Script(environment) }

    @discardableResult
    func call(_ action: BankRequest.Action, _ handle: String? = nil, clientID: String? = nil,
              key: String? = nil, cursor: String? = nil, interaction: String? = nil, error: String? = nil) async throws -> Data {
        let request = BankRequest(action: action, environment: script.environment, profile: profile,
                                  handle: handle, cursor: cursor, clientID: key == nil ? nil : clientID ?? client, secret: key, interaction: interaction)
        do {
            let decoded = try BankRequest.decode(JSONEncoder().encode(request))
            let data = try await BankEngine(sender: script).run(decoded, store: memory)
            let text = String(decoding: data, as: UTF8.self)
            check(error == nil && !text.contains("private-") && !text.contains(secret) && !text.contains(client))
            return data
        } catch let failure as BankFailure {
            check(failure.code == error)
            return Data()
        }
    }

    func start(details: Bool = false) async throws -> String {
        await script.expect(.create, hosted)
        let data = try await call(.start, key: memory.load() == nil ? secret : nil, interaction: details ? "trialDetails" : nil)
        let fields = try JSONDecoder().decode([String: String].self, from: data)
        check(fields.count == 2 && fields["url"] == "https://secure.plaid.com/hl/demo")
        let handle = fields["link_id"]!
        check(handle.count == 43 && handle != profile.uuidString)
        let sent = await script.last()
        let body = try object(sent.httpBody!)
        check(body["products"] as? [String] == ["transactions"])
        check(body["optional_products"] as? [String] == (details ? ["investments", "liabilities"] : nil))
        check((body["transactions"] as? [String: Int])?["days_requested"] == 730)
        check((body["user"] as? [String: String])?["client_user_id"] != profile.uuidString)
        check(!String(decoding: sent.httpBody!, as: UTF8.self).contains(secret))
        return handle
    }

    func finish(_ handle: String, id: String, mask: String = "1111") async throws {
        await script.expect(.poll, candidate)
        await script.expect(.exchange, item(id))
        await script.expect(.accounts, snapshot(id, mask: mask))
        check(try await call(.finish, handle) == Data(#"{"ready":true}"#.utf8))
    }
}

private func object(_ data: Data) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: data) as! [String: Any]
}

@main
struct BankEngineChecks {
    static func main() async throws {
        try await detailConsent()
        try await credentials()
        try await readAndRemove()
        try await duplicates()
        try await interruptedExchange()
        print("Offline bank engine checks passed.")
    }

    private static func detailConsent() async throws {
        let rig = Rig()
        let plain = try await rig.start()
        try await rig.finish(plain, id: "standard")
        try await rig.call(.wealth, plain, interaction: "silent", error: "BAD_REQUEST")
        try await rig.call(.upgrade, plain, error: "BAD_REQUEST")
        try await rig.call(.confirmUpgrade, plain, interaction: "trialDetails", error: "INVALID_LINK_TOKEN")
        let existing = #"{"item":{"item_id":"private-standard","available_products":["investments","liabilities","auth"],"billed_products":["transactions"]}}"#
        let card = #"{"item":{"item_id":"private-standard","available_products":["liabilities","auth"],"billed_products":["transactions"]}}"#
        let loanConsent = #"{"item":{"item_id":"private-standard","available_products":["liabilities"],"billed_products":["transactions"],"consented_products":["liabilities"]}}"#
        await rig.script.expect(.status, #"{"item":{"item_id":"different","billed_products":[]}}"#)
        try await rig.call(.upgrade, plain, interaction: "trialDetails", error: "UPSTREAM_ERROR")
        await rig.script.expect(.status, #"{"item":{"item_id":"private-standard","available_products":["auth"],"billed_products":["transactions"]}}"#)
        try await rig.call(.upgrade, plain, interaction: "trialDetails", error: "PRODUCTS_NOT_SUPPORTED")
        await rig.script.expect(.status, card)
        await rig.script.expect(.create, #"{"error_code":"INVALID_FIELD","error_message":"secret"}"#, 400)
        try await rig.call(.upgrade, plain, interaction: "trialDetails", error: "INVALID_REQUEST")
        let limited = try object(await rig.script.last().httpBody!)
        check(limited["additional_consented_products"] as? [String] == ["liabilities"] && limited["transactions"] == nil)
        await rig.script.expect(.status, existing)
        await rig.script.expect(.create, #"{"error_code":"unknown","error_message":"private"}"#, 400)
        try await rig.call(.upgrade, plain, interaction: "trialDetails", error: "LINK_REQUEST_REJECTED")
        await rig.script.expect(.status, existing)
        await rig.script.expect(.create, #"{"link_token":"private"}"#)
        try await rig.call(.upgrade, plain, interaction: "trialDetails", error: "LINK_RESPONSE_INVALID")
        check(try rig.memory.load()?.upgrades?[plain] == nil)
        await rig.script.expect(.status, existing)
        await rig.script.expect(.create, hosted)
        try await rig.call(.upgrade, plain, interaction: "trialDetails")
        let parameters = try object(await rig.script.last().httpBody!)
        check(parameters["access_token"] as? String == "private-key-standard" && parameters["products"] == nil)
        check(parameters["additional_consented_products"] as? [String] == ["investments", "liabilities"])
        await rig.script.expect(.poll, #"{"link_sessions":[]}"#)
        check(try object(await rig.call(.confirmUpgrade, plain, interaction: "trialDetails"))["ready"] as? Bool == false)
        try await rig.call(.wealth, plain, interaction: "silent", error: "BAD_REQUEST")
        let finished = #"{"link_sessions":[{"finished_at":"now","events":[{"event_name":"HANDOFF"}]}]}"#
        await rig.script.expect(.poll, finished)
        await rig.script.expect(.status, #"{"item":{"item_id":"wrong","billed_products":["liabilities"]}}"#)
        try await rig.call(.confirmUpgrade, plain, interaction: "trialDetails", error: "UPSTREAM_ERROR")
        await rig.script.expect(.poll, finished)
        await rig.script.expect(.status, card)
        try await rig.call(.confirmUpgrade, plain, interaction: "trialDetails", error: "ADDITIONAL_CONSENT_REQUIRED")
        await rig.script.expect(.poll, finished)
        await rig.script.expect(.status, loanConsent)
        await rig.script.expect(.liabilities, #"{"liabilities":{"credit":[]}}"#)
        check(try object(await rig.call(.confirmUpgrade, plain, interaction: "trialDetails"))["ready"] as? Bool == true)
        check(try rig.memory.load()?.links.count == 1)
        try await rig.call(.confirmUpgrade, plain, interaction: "trialDetails", error: "INVALID_LINK_TOKEN")
        // Active and previously consented links do not need a duplicate hosted sign-in.
        await rig.script.expect(.status, #"{"item":{"item_id":"private-standard","available_products":[],"billed_products":["liabilities"]}}"#)
        check(try object(await rig.call(.upgrade, plain, interaction: "trialDetails"))["ready"] as? Bool == true)
        await rig.script.expect(.status, loanConsent)
        await rig.script.expect(.liabilities, #"{"liabilities":{"credit":[]}}"#)
        check(try object(await rig.call(.upgrade, plain, interaction: "trialDetails"))["ready"] as? Bool == true)
        await rig.script.expect(.status, #"{"item":{"item_id":"private-standard","available_products":["investments","liabilities"],"billed_products":[],"consented_products":["liabilities"]}}"#)
        await rig.script.expect(.create, hosted)
        try await rig.call(.upgrade, plain, interaction: "trialDetails")
        let additional = try object(await rig.script.last().httpBody!)
        check(additional["additional_consented_products"] as? [String] == ["investments"])
        // A liability subscription cannot satisfy a request for investment consent.
        await rig.script.expect(.poll, finished)
        await rig.script.expect(.status, #"{"item":{"item_id":"private-standard","available_products":["investments"],"billed_products":["liabilities"]}}"#)
        try await rig.call(.confirmUpgrade, plain, interaction: "trialDetails", error: "ADDITIONAL_CONSENT_REQUIRED")
        await rig.script.expect(.poll, finished)
        await rig.script.expect(.status, loanConsent)
        try await rig.call(.confirmUpgrade, plain, interaction: "trialDetails", error: "PRODUCTS_NOT_SUPPORTED")
        await rig.script.expect(.poll, finished)
        await rig.script.expect(.status, #"{"item":{"item_id":"private-standard","available_products":["investments"],"billed_products":["liabilities"],"consented_products":["investments"]}}"#)
        await rig.script.expect(.holdings, #"{"holdings":[],"securities":[]}"#)
        check(try object(await rig.call(.confirmUpgrade, plain, interaction: "trialDetails"))["ready"] as? Bool == true)
        let trial = Rig()
        let link = try await trial.start(details: true)
        try await trial.finish(link, id: "opted")
        try await trial.call(.wealth, link, error: "BAD_REQUEST")
        await trial.script.expect(.status, #"{"item":{"item_id":"private-opted","billed_products":["transactions"]}}"#)
        check(try object(await trial.call(.wealth, link, interaction: "silent"))["terms"] == nil)
        await trial.script.expect(.status, #"{"item":{"item_id":"private-opted","billed_products":["liabilities","investments"]}}"#)
        await trial.script.expect(.liabilities, #"{"liabilities":{"credit":[{"account_id":"A","ssn":"private-value","minimum_payment_amount":12}]}}"#)
        await trial.script.expect(.holdings, #"{"holdings":[],"securities":[],"request_id":"private-id"}"#)
        await trial.script.expect(.activity, #"{"investment_transactions":[],"total_investment_transactions":0}"#)
        let details = try object(await trial.call(.wealth, link, interaction: "silent"))
        check(details["portfolio"] != nil && details["terms"] != nil && details["trades"] != nil)
    }

    private static func credentials() async throws {
        let demo = Rig(environment: "sandbox")
        try await demo.call(.start, error: "CREDENTIALS_REQUIRED")
        await demo.script.expect(.create, hosted.replacingOccurrences(of: "/demo", with: "/demo?x=1"))
        try await demo.call(.start, key: demo.secret, error: "LINK_RESPONSE_INVALID")
        await demo.script.expect(.create, #"{"error_code":"private-code","error_message":"private-message"}"#, 400)
        try await demo.call(.start, key: demo.secret, error: "LINK_REQUEST_REJECTED")
        await demo.script.expect(.create, hosted)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await demo.call(.start, key: demo.secret, error: "UPSTREAM_ERROR")
        }
        try await cancelled.value
        check(try demo.memory.load() == nil)
        let pending = try await demo.start()
        try await demo.call(.accounts, pending, error: "LINK_NOT_READY")
        try await demo.call(.remove, pending)
        check(try demo.memory.load() == nil)

        let rig = Rig()
        let handle = try await rig.start()
        let next = UUID().uuidString
        try await rig.call(.start, clientID: UUID().uuidString, key: next, error: "CLIENT_MISMATCH")
        try await rig.call(.rotate, clientID: UUID().uuidString, key: next, error: "CLIENT_MISMATCH")
        await rig.script.expect(.create, #"{"error_code":"INVALID_SECRET"}"#, 400)
        try await rig.call(.start, key: next, error: "INVALID_SECRET")
        check(try rig.memory.load()?.credentials.secret == rig.secret)
        try await rig.finish(handle, id: "1")
        await rig.script.expect(.institution, #"{"error_code":"INVALID_SECRET"}"#, 400)
        try await rig.call(.rotate, key: next, error: "INVALID_SECRET")
        check(try rig.memory.load()?.credentials.secret == rig.secret)
        await rig.script.expect(.institution, institution)
        try await rig.call(.rotate, key: next)
        let sent = await rig.script.last()
        check(sent.allHTTPHeaderFields?.values.contains(next) == true)
        check(try rig.memory.load()?.credentials.secret == next)
    }

    private static func readAndRemove() async throws {
        let rig = Rig()
        let handle = try await rig.start()
        let absent = String(repeating: "x", count: 43)
        try await rig.call(.remove, absent, error: "LINK_NOT_FOUND")
        try await rig.call(.forget, absent)
        check(try rig.memory.load()?.links[handle] != nil)
        await rig.script.expect(.poll, #"{"link_sessions":[]}"#)
        check(try await rig.call(.finish, handle) == Data(#"{"ready":false}"#.utf8))
        await rig.script.expect(.poll, candidate)
        await rig.script.expect(.exchange, item("1"))
        await rig.script.expect(.accounts, "", 0)
        try await rig.call(.finish, handle, error: "CONNECTION_FAILED")
        await rig.script.expect(.accounts, snapshot("1"))
        try await rig.call(.finish, handle)
        try await rig.call(.finish, handle)
        await rig.script.expect(.accounts, snapshot("wrong"))
        try await rig.call(.accounts, handle, error: "UPSTREAM_ERROR")
        await rig.script.expect(.accounts, snapshot("1"))
        await rig.script.expect(.institution, institution)
        let accounts = try object(await rig.call(.accounts, handle))
        let alias = accounts["item"] as? [String: String]
        check(alias?["item_id"] == handle && alias?["institution_name"] == "Example")
        await rig.script.expect(.status, #"{"item":{"item_id":"private-1","error":null},"status":{"transactions":{"last_successful_update":"2026-12-14T01:02:03.456Z","last_failed_update":"2026-12-13T05:00:00Z"}},"request_id":"private-data"}"#)
        let status = try object(await rig.call(.status, handle, interaction: "silent"))
        check(status.count == 3 && status["success"] as? Double != nil && status["failure"] as? Double != nil)
        try await rig.call(.trialRefresh, handle, error: "BAD_REQUEST")
        try await rig.call(.trialRefresh, handle, interaction: "silent", error: "BAD_REQUEST")
        await rig.script.expect(.trialRefresh, #"{"request_id":"private-request"}"#)
        check(try await rig.call(.trialRefresh, handle, interaction: "confirmedFreeTrial") == Data("{}".utf8))
        await rig.script.expect(.trialRefresh, "", 0)
        try await rig.call(.trialRefresh, handle, interaction: "confirmedFreeTrial", error: "CONNECTION_FAILED")
        try await rig.call(.sync, handle, cursor: "now", error: "BAD_REQUEST")
        let mutation = "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"
        await rig.script.expect(.sync, #"{"error_code":"\#(mutation)"}"#, 400)
        try await rig.call(.sync, handle, error: mutation)
        await rig.script.expect(.sync, #"""
            {"added":[{"transaction_id":"a","account_id":"A1","amount":1234567890123456.78,"pending":false,
                       "name":"Books","date":"2026-01-01","iso_currency_code":"USD","location":"private-location",
                       "transaction_code":"purchase",
                       "personal_finance_category":{"primary":"GENERAL_MERCHANDISE","confidence_level":"private-level"}},
                      {"transaction_id":"c","account_id":"A1","amount":8,"pending":false,
                       "name":"Other","date":"2026-01-02","iso_currency_code":"USD","transaction_code":"private-code",
                       "personal_finance_category":{"primary":null,"detailed":null,"confidence_level":"HIGH"}}],
             "modified":[],"removed":[{"account_id":null,"transaction_id":"b","extra":"private-note"}],
             "has_more":false,"next_cursor":"c2","transactions_update_status":"HISTORICAL_UPDATE_COMPLETE",
             "request_id":"private-request"}
            """#)
        let page = try await rig.call(.sync, handle, cursor: "c1")
        let projected = try JSONDecoder().decode(BankSyncPage.self, from: page)
        check(projected.added[0].transaction_code == .purchase &&
              projected.added[0].personal_finance_category?.confidence_level == .unknown)
        check(projected.added[1].transaction_code == .unknown &&
              projected.added[1].personal_finance_category?.confidence_level == .high)
        check(String(decoding: page, as: UTF8.self).contains("1234567890123456.78"))
        let sent = try object(await rig.script.last().httpBody!)
        check(sent["count"] as? Int == 500 && sent["cursor"] as? String == "c1")
        check((sent["options"] as? [String: String]) == ["personal_finance_category_version": "v2"])
        try await rig.call(.forget, handle, error: "BAD_REQUEST")
        await rig.script.expect(.remove, "", 0)
        try await rig.call(.remove, handle, error: "CONNECTION_FAILED")
        check(try rig.memory.load()?.links.count == 1)
        await rig.script.expect(.remove, #"{"error_code":"ITEM_NOT_FOUND"}"#, 400)
        try await rig.call(.remove, handle)
        try await rig.call(.remove, handle, error: "LINK_NOT_FOUND")
        try await rig.call(.forget, handle)
        check(try rig.memory.load() == nil)
    }

    private static func duplicates() async throws {
        let rig = Rig()
        let original = try await rig.start()
        try await rig.finish(original, id: "1")
        let early = try await rig.start()
        await rig.script.expect(.poll, #"""
            {"link_sessions":[{"results":{"item_add_results":[{"public_token":"private-code",
            "institution":{"institution_id":"test"},"accounts":[{"name":" CARD ","mask":"1111",
            "type":"credit","subtype":"credit card"}]}]}}]}
            """#)
        try await rig.call(.finish, early, error: "DUPLICATE_ITEM")
        try await rig.call(.remove, early)
        let late = try await rig.start()
        await rig.script.expect(.poll, candidate)
        await rig.script.expect(.exchange, item("2"))
        await rig.script.expect(.accounts, snapshot("2"))
        await rig.script.expect(.remove, "", 0)
        try await rig.call(.finish, late, error: "CONNECTION_FAILED")
        await rig.script.expect(.remove, revoked)
        try await rig.call(.finish, late, error: "DUPLICATE_ITEM")
        let revoke = try object(await rig.script.last().httpBody!)
        check(revoke["access_token"] as? String == "private-key-2")
        try await rig.call(.remove, late)
        let other = try await rig.start()
        try await rig.finish(other, id: "3", mask: "2222")
        check(try rig.memory.load()?.links.count == 2)
        await rig.script.expect(.remove, revoked)
        try await rig.call(.remove, original)
        check(try rig.memory.load()?.links[other] != nil)
    }

    private static func interruptedExchange() async throws {
        for lostResponse in [false, true] {
            let rig = Rig()
            let handle = try await rig.start()
            rig.memory.failSave(after: 0)
            await rig.script.expect(.poll, candidate)
            try await rig.call(.finish, handle, error: "VAULT")
            if !lostResponse { rig.memory.failSave(after: 1) }
            await rig.script.expect(.poll, candidate)
            await rig.script.expect(.exchange, item("1"), lostResponse ? 0 : 200)
            try await rig.call(.finish, handle, error: "EXCHANGE_UNCERTAIN")
            try await rig.call(.finish, handle, error: "EXCHANGE_UNCERTAIN")
            try await rig.call(.remove, handle, error: "EXCHANGE_UNCERTAIN")
            try await rig.call(.forget, handle)
            check(try rig.memory.load() == nil)
        }
    }
}
