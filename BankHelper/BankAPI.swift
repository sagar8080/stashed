import Foundation

/// Only these paths can receive a credential. A caller never supplies a URL.
enum BankEndpoint: String, Sendable {
    case create = "/link/token/create"
    case poll = "/link/token/get"
    case exchange = "/item/public_token/exchange"
    case accounts = "/accounts/get"
    case institution = "/institutions/get_by_id"
    case status = "/item/get"
    case trialRefresh = "/transactions/refresh"
    case holdings = "/investments/holdings/get"
    case activity = "/investments/transactions/get"
    case liabilities = "/liabilities/get"
    case sync = "/transactions/sync"
    case remove = "/item/remove"
}

protocol BankSender: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

struct BankHTTPS: BankSender {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == request.url,
              !(300..<400).contains(http.statusCode) else { throw BankFailure("UPSTREAM_ERROR") }
        let limit = http.statusCode == 200 ? 16 * 1024 * 1024 : 65_536
        guard response.expectedContentLength <= Int64(limit) else { throw BankFailure("UPSTREAM_ERROR") }
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else { throw BankFailure("UPSTREAM_ERROR") }
            body.append(byte)
        }
        return (body, http.statusCode)
    }
}

struct BankCredentials: Codable, Sendable {
    let environment: String
    let clientID: String
    let secret: String
}

struct BankAPI: Sendable {
    let credentials: BankCredentials
    let sender: any BankSender

    func post<Reply: Decodable>(_ endpoint: BankEndpoint, _ body: [String: Any]) async throws -> Reply {
        let origin: String
        switch credentials.environment {
        case "sandbox": origin = "https://sandbox.plaid.com"
        case "production": origin = "https://production.plaid.com"
        default: throw BankFailure("ENVIRONMENT_MISMATCH")
        }
        for value in [credentials.clientID, credentials.secret] {
            guard (1...256).contains(value.utf8.count),
                  value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }) else {
                throw BankFailure("INVALID_API_KEYS")
            }
        }
        guard let url = URL(string: origin + endpoint.rawValue) else { throw BankFailure("BAD_REQUEST") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if endpoint == .trialRefresh { request.timeoutInterval = 40 }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("2020-09-14", forHTTPHeaderField: "Plaid-Version")
        request.setValue(credentials.clientID, forHTTPHeaderField: "PLAID-CLIENT-ID")
        request.setValue(credentials.secret, forHTTPHeaderField: "PLAID-SECRET")

        let response: (Data, Int)
        do { response = try await sender.send(request) }
        catch is BankFailure { throw BankFailure("UPSTREAM_ERROR") }
        catch { throw BankFailure("CONNECTION_FAILED") }
        let (data, status) = response
        guard status == 200 else {
            let failure = Self.failure(data, status)
            // Distinguish a refused Link request from a 200 response with no
            // usable sign-in page. Never pass the response body to the app.
            if endpoint == .create, (400...499).contains(status), failure.code == "UPSTREAM_ERROR" {
                throw BankFailure("LINK_REQUEST_REJECTED")
            }
            throw failure
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw BankFailure(endpoint == .create ? "LINK_RESPONSE_INVALID" : "UPSTREAM_ERROR")
        }
        return reply
    }

    private static func failure(_ data: Data, _ status: Int) -> BankFailure {
        struct Problem: Decodable {
            let error_type: String?
            let error_code: String?
        }
        let problem = try? JSONDecoder().decode(Problem.self, from: data)
        if status == 429 || problem?.error_type == "RATE_LIMIT_EXCEEDED" {
            return BankFailure("RATE_LIMIT_EXCEEDED")
        }
        if (500...599).contains(status) { return BankFailure("TEMPORARY_BANK_ERROR") }
        // Never echo an unrecognized error, request body or server message over XPC.
        guard let code = problem?.error_code else { return BankFailure("UPSTREAM_ERROR") }
        switch code {
        case "INVALID_API_KEYS", "INVALID_CLIENT_ID", "INVALID_SECRET", "INVALID_LINK_TOKEN",
             "INVALID_PUBLIC_TOKEN", "ITEM_NOT_FOUND", "NO_ACCOUNTS", "INVALID_ACCESS_TOKEN",
             "PRODUCTS_NOT_SUPPORTED", "PRODUCT_NOT_ENABLED", "INSTITUTION_DOWN", "INSTITUTION_NOT_RESPONDING",
             "ITEM_LOGIN_REQUIRED", "USER_PERMISSION_REVOKED", "PRODUCT_NOT_READY",
             "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION", "ADDITIONAL_CONSENT_REQUIRED",
             "INVALID_PRODUCT", "INVALID_LINK_CUSTOMIZATION", "UNAUTHORIZED_ENVIRONMENT",
             "UNAUTHORIZED_ROUTE_ACCESS", "PERMISSION_DENIED":
            return BankFailure(code)
        case "INVALID_FIELD", "UNKNOWN_FIELDS", "MISSING_FIELDS", "INVALID_BODY", "INVALID_REQUEST":
            return BankFailure("INVALID_REQUEST")
        case "INVALID_CONFIGURATION": return BankFailure("INVALID_CONFIGURATION")
        default: return BankFailure("UPSTREAM_ERROR")
        }
    }
}
