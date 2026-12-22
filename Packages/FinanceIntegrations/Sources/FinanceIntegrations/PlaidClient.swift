import Foundation

public enum PlaidEnvironment: String, Codable, Sendable, CaseIterable, Identifiable {
    case sandbox, production
    public var id: Self { self }
}

/// A private service handle and a short-lived sign-in page. Neither belongs in logs.
public struct PlaidLink: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let id: String
    public let url: URL
    public var description: String { "PlaidLink" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The embedded service owns new connections. Older private relay profiles
/// stay on their original origin. Developer credentials can only travel via IPC.
public struct PlaidClient: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PlaidClient" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
    public typealias Exchange = @Sendable (Data) async throws -> Data
    private enum Transport: Sendable {
        case helper(UUID, Exchange, Bool)
        case relay(URL, String, URLSession)
    }
    private let transport: Transport
    public let environment: PlaidEnvironment

    public init(profile: UUID, environment: PlaidEnvironment, background: Bool = false, exchange: @escaping Exchange) {
        self.transport = .helper(profile, exchange, background)
        self.environment = environment
    }

    public init(server: URL, bearer: String, environment: PlaidEnvironment) throws {
        try self.init(server: server, bearer: bearer, environment: environment, session: Self.makeSession())
    }

    init(server: URL, bearer: String, environment: PlaidEnvironment, session: URLSession) throws {
        guard Self.isOrigin(server), environment == .sandbox || server.scheme?.lowercased() == "https" else {
            throw ProviderError.providerMessage("Enter the HTTPS origin of your Plaid server. Only Sandbox accepts local HTTP on 127.0.0.1 or [::1].")
        }
        guard (43...256).contains(bearer.utf8.count), Self.urlSafe(bearer) else {
            throw ProviderError.providerMessage("Enter the bearer token generated for your Plaid server.")
        }
        self.transport = .relay(server, bearer, session)
        self.environment = environment
    }

    private static func isOrigin(_ url: URL) -> Bool {
        guard url.baseURL == nil, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/",
              !url.absoluteString.contains("%"), !url.absoluteString.hasSuffix(":"), !url.absoluteString.hasSuffix(":/"),
              (1...65535).contains(parts.port ?? 443) else { return false }
        if scheme == "http" {
            // Check the original authority too. Do not accept DNS names or numeric aliases.
            return url.absoluteString.lowercased().range(of: #"^http://(?:127\.0\.0\.1|\[::1\])(?::[0-9]{1,5})?/?$"#,
                                                       options: .regularExpression) != nil
        }
        guard scheme == "https" else { return false }
        if host.contains(":") { return host.range(of: #"^\[?[a-fA-F0-9:.]+\]?$"#, options: .regularExpression) != nil }
        return host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static func urlSafe(_ value: String) -> Bool {
        value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// A verified ready response means no browser handoff is necessary.
    public enum DetailAccess: Sendable, Equatable {
        case ready
        case signIn(URL)
    }

    public func upgrade(linkID: String) async throws -> DetailAccess {
        guard Self.validID(linkID) else {
            throw ProviderError.providerMessage("Stashed couldn’t identify the saved bank connection. No request was sent. Check the existing link in Accounts.")
        }
        struct Reply: Decodable { let url: URL?; let ready: Bool? }
        let reply: Reply = try await post(.upgrade, linkID: linkID, trialDetails: true)
        if reply.ready == true, reply.url == nil { return .ready }
        guard reply.ready == nil, let url = reply.url,
              url.absoluteString.range(of: #"^https://secure\.plaid\.com/hl/[A-Za-z0-9_-]{1,2048}$"#,
                                             options: .regularExpression) != nil else { throw Self.invalidLinkPage }
        return .signIn(url)
    }

    public func confirmUpgrade(linkID: String) async throws -> Bool {
        struct Reply: Decodable { let ready: Bool }
        let reply: Reply = try await post(.confirmUpgrade, linkID: linkID, trialDetails: true)
        return reply.ready
    }

    public func start(clientID: String? = nil, secret: String? = nil, trialDetails: Bool = false) async throws -> PlaidLink {
        struct Reply: Decodable { let link_id: String; let url: URL }
        let reply: Reply = try await post(.start, clientID: clientID, secret: secret, trialDetails: trialDetails)
        guard Self.validID(reply.link_id),
              reply.url.absoluteString.range(of: #"^https://secure\.plaid\.com/hl/[A-Za-z0-9_-]+$"#,
                                             options: .regularExpression) != nil else { throw Self.unrecognized }
        return PlaidLink(id: reply.link_id, url: reply.url)
    }

    public func finish(linkID: String) async throws -> Bool {
        struct Reply: Decodable { let ready: Bool }
        let result: Reply = try await post(.finish, linkID: linkID)
        return result.ready
    }

    public func remove(linkID: String) async throws {
        let result: [String: String] = try await post(.remove, linkID: linkID)
        guard result.isEmpty else { throw Self.unrecognized }
    }

    public func rotate(clientID: String, secret: String) async throws {
        let result: [String: String] = try await post(.rotate, clientID: clientID, secret: secret)
        guard result.isEmpty else { throw Self.unrecognized }
    }

    /// Discard a marker only after the owner verified remote revocation.
    public func forgetUncertain(linkID: String) async throws {
        let result: [String: String] = try await post(.forget, linkID: linkID)
        guard result.isEmpty else { throw Self.unrecognized }
    }

    public struct Status: Decodable, Sendable {
        public let success: Date?
        public let failure: Date?
        public let needsAttention: Bool
    }

    public func status(linkID: String, manualSync: Bool = false) async throws -> Status {
        guard case .helper = transport, environment == .production else { throw Self.invalidSetup }
        return try await post(.status, linkID: linkID, manualSync: manualSync)
    }

    public func requestTrialRefresh(linkID: String, confirmedFreeTrial: Bool) async throws {
        guard confirmedFreeTrial, case .helper(_, _, false) = transport, environment == .production else { throw Self.invalidSetup }
        let reply: [String: String] = try await post(.trialRefresh, linkID: linkID)
        guard reply.isEmpty else { throw Self.unrecognized }
    }

    enum Endpoint: String { case start, upgrade, confirmUpgrade, wealth, finish, accounts, sync, status, trialRefresh, remove, rotate, forget }
    enum SyncError: Error { case mutated }
    private struct Request: Encodable {
        let environment: PlaidEnvironment
        let link_id: String?
        let cursor: String?
    }

    private static func validID(_ id: String) -> Bool { id.utf8.count == 43 && urlSafe(id) }

    private static let invalidSetup = ProviderError.providerMessage("Check the Plaid client ID and secret for the selected environment.")
    private static let invalidLinkPage = ProviderError.providerMessage("Stashed couldn’t verify the Plaid sign-in page. No page was opened. Start the update again from the existing bank link.")
    static let unrecognized = ProviderError.providerMessage("Stashed could not verify this bank update. Try again in a few minutes.")
    static let pending = ProviderError.plaidNotReady

    func post<Response: Decodable>(_ endpoint: Endpoint, linkID: String? = nil, cursor: String? = nil,
                                   clientID: String? = nil, secret: String? = nil, manualSync: Bool = false, trialDetails: Bool = false) async throws -> Response {
        try Task.checkCancellation()
        guard (endpoint == .start || endpoint == .rotate) ? linkID == nil : linkID.map(Self.validID) == true,
              endpoint == .sync || cursor == nil else { throw Self.unrecognized }
        let limit = endpoint == .wealth || endpoint == .sync || endpoint == .accounts ? 16 * 1024 * 1024 : 65_536
        let data: Data
        let status: Int
        switch transport {
        case let .helper(profile, exchange, background):
            var fields = ["action": endpoint.rawValue, "profile": profile.uuidString, "environment": environment.rawValue]
            let read = endpoint == .wealth || endpoint == .sync || endpoint == .accounts || endpoint == .status
            guard !background || read else { throw Self.invalidSetup }
            if trialDetails {
                guard [.start, .upgrade, .confirmUpgrade].contains(endpoint), environment == .production else { throw Self.invalidSetup }
                fields["interaction"] = "trialDetails"
            }
            if endpoint == .wealth {
                guard environment == .production else { throw Self.invalidSetup }
                fields["interaction"] = "silent"
            }
            if manualSync {
                guard !background, endpoint == .status, environment == .production else { throw Self.invalidSetup }
                fields["interaction"] = "manualSync"
            } else if read && environment == .production { fields["interaction"] = "silent" }
            if endpoint == .trialRefresh { fields["interaction"] = "confirmedFreeTrial" }
            fields["handle"] = linkID
            fields["cursor"] = cursor
            if clientID != nil || secret != nil {
                guard endpoint == .start || endpoint == .rotate, let clientID, let secret,
                      (1...128).contains(clientID.utf8.count), (1...128).contains(secret.utf8.count),
                      clientID != secret, Self.urlSafe(clientID), Self.urlSafe(secret) else { throw Self.invalidSetup }
                fields["clientID"] = clientID
                fields["secret"] = secret
            }
            var bytes = try JSONEncoder().encode(fields)
            fields.removeAll()
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            do { data = try await exchange(bytes) }
            catch is CancellationError { throw CancellationError() }
            catch { throw ProviderError.providerMessage("Stashed could not verify the bank helper. Reopen Stashed and try again.") }
            guard data.count <= limit else { throw endpoint == .upgrade ? Self.invalidLinkPage : Self.unrecognized }
            status = 200
        case let .relay(server, bearer, session):
            // No fallback from the helper, even if an existing relay is configured.
            guard !trialDetails, endpoint != .upgrade, endpoint != .confirmUpgrade, endpoint != .wealth, clientID == nil, secret == nil, endpoint != .rotate, endpoint != .forget, endpoint != .status, endpoint != .trialRefresh else {
                throw Self.invalidSetup
            }
            var request = URLRequest(url: server.appendingPathComponent("v1/plaid/\(endpoint.rawValue)"))
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(Request(environment: environment, link_id: linkID, cursor: cursor))
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
            (data, status) = try await Self.send(request, session: session, limit: limit)
        }
        try Task.checkCancellation()
        let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error
        if status != 200 || code != nil {
            if endpoint == .sync, code == "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION" { throw SyncError.mutated }
            if case .helper = transport {
                // Only the local helper can report a failure of the shared
                // profile key. A remote relay cannot pause other links.
                if let code, code == "KEYCHAIN" || code.hasPrefix("KEYCHAIN_") {
                    throw PlaidKeychainError(errorDescription: Self.failure(code, status: status).errorDescription)
                }
                switch code {
                case "RATE_LIMIT_EXCEEDED" where endpoint == .sync || endpoint == .accounts || endpoint == .trialRefresh: throw PlaidRetry.throttled
                case "TEMPORARY_BANK_ERROR", "INSTITUTION_DOWN", "INSTITUTION_NOT_RESPONDING": throw PlaidRetry.unavailable
                case "CONNECTION_FAILED" where endpoint == .sync || endpoint == .accounts: throw PlaidRetry.offline
                case "LINK_RESPONSE_INVALID": throw Self.invalidLinkPage
                case "LINK_REQUEST_REJECTED":
                    throw ProviderError.providerMessage("Plaid couldn’t open this sign-in. No specific reason was available. Keep your existing connection.")
                case "INVALID_REQUEST":
                    throw ProviderError.providerMessage("Plaid couldn’t accept Stashed’s request. Keep your existing connection and report this issue to Stashed.")
                case "INVALID_CONFIGURATION", "INVALID_LINK_CUSTOMIZATION":
                    throw ProviderError.providerMessage("Check the Link configuration and data permissions for this app in the Plaid Dashboard.")
                case "UNAUTHORIZED_ENVIRONMENT":
                    throw ProviderError.providerMessage("Check that this team has access to the selected Plaid environment.")
                case "UNAUTHORIZED_ROUTE_ACCESS", "PERMISSION_DENIED":
                    throw ProviderError.providerMessage("Plaid hasn’t granted access to this request. Check the team’s permissions in the Plaid Dashboard.")
                case "ADDITIONAL_CONSENT_REQUIRED":
                    throw ProviderError.providerMessage("Plaid hasn’t confirmed permission for these details. Review access on the existing link. Transaction sync is unchanged.")
                case "INVALID_PRODUCT":
                    throw ProviderError.providerMessage("Plaid didn’t accept the requested products. Check the products enabled for your team. Keep the existing bank link.")
                case "LINK_NOT_READY":
                    throw ProviderError.providerMessage("Finish signing in to the existing bank connection before updating it.")
                case "BAD_REQUEST" where endpoint == .upgrade:
                    throw ProviderError.providerMessage("The bank helper rejected the update before contacting Plaid. Quit Stashed and reopen it from Applications.")
                case "UPSTREAM_ERROR" where endpoint == .upgrade:
                    throw ProviderError.providerMessage("Stashed couldn’t start the Plaid sign-in. Your existing bank connection is still saved.")
                case "PRODUCTS_NOT_SUPPORTED", "PRODUCT_NOT_ENABLED":
                    if endpoint == .upgrade || endpoint == .confirmUpgrade || endpoint == .start && trialDetails {
                        throw ProviderError.providerMessage("Investment or loan details aren’t available for this connection. You can still sync transactions.")
                    }
                    throw ProviderError.providerMessage("Bank refresh unavailable. Use ordinary Sync.")
                case "EXCHANGE_UNCERTAIN": throw PlaidHelperError.exchangeUncertain
                case "CREDENTIALS_REQUIRED", "LINK_NOT_FOUND": throw PlaidHelperError.missingConnection
                case "PREVIEW_EXPIRED": throw PlaidHelperError.previewExpired
                default: break
                }
            }
            throw Self.failure(code, status: status)
        }
        guard let result = try? JSONDecoder().decode(Response.self, from: data) else {
            throw endpoint == .upgrade ? Self.invalidLinkPage : Self.unrecognized
        }
        return result
    }

    private struct Failure: Decodable { let error: String }
    // Never forward server text, identifiers or echoed request data to the UI.
    private static func failure(_ code: String?, status: Int) -> ProviderError {
        switch code {
        case "UNAUTHORIZED": return .providerMessage("Check the bearer token for your Plaid server.")
        case "ENVIRONMENT_MISMATCH": return .providerMessage("Select the environment configured on your Plaid server.")
        case "DUPLICATE_ITEM": return .providerMessage("This bank is already connected. Use the existing connection.")
        case "ITEM_LOGIN_REQUIRED": return .providerMessage("Your bank requires a new sign-in. Review the link before reconnecting. Another connection can use a Plaid Trial slot.")
        case "KEYCHAIN_INTERACTION":
            return .providerMessage("macOS couldn’t access this bank’s Keychain item silently. The connection is preserved.")
        case "KEYCHAIN_CANCELLED":
            return .providerMessage("Keychain authorization was cancelled. Retry when you’re ready.")
        case "KEYCHAIN_DENIED":
            return .providerMessage("macOS denied StashedBankHelper access to its Keychain item. Check the helper’s access before retrying.")
        case "KEYCHAIN_SIGNING":
            return .providerMessage("This build of StashedBankHelper lacks permission to use the Keychain. Check the app’s signing configuration.")
        case "KEYCHAIN_UNAVAILABLE":
            return .providerMessage("The login Keychain is unavailable. Check that you’re signed in to the original macOS account and retry.")
        case "KEYCHAIN_MISSING", "KEYCHAIN_INVALID", "KEYCHAIN_CONFLICT":
            return .providerMessage("The Keychain item is missing or doesn’t match this bank vault. Check the original Mac and login account. No key was replaced.")
        case "KEYCHAIN":
            return .providerMessage("StashedBankHelper couldn’t access its Keychain item. Retry this connection before starting another link.")
        case "VAULT": return .providerMessage("Stashed could not verify the encrypted bank connection on this Mac. No credentials were replaced.")
        case "CLIENT_MISMATCH": return .providerMessage("Use the original Plaid client ID for this workspace.")
        case "RATE_LIMIT_EXCEEDED": return .providerMessage("Plaid is limiting requests. Wait a few minutes and try again.")
        case "USER_PERMISSION_REVOKED", "ITEM_NOT_FOUND", "INVALID_ACCESS_TOKEN":
            return .providerMessage("Plaid no longer has access. Check this connection in your Plaid Dashboard.")
        case "CONNECTION_FAILED": return .providerMessage("The bank helper could not reach Plaid. Check your internet connection.")
        case "EXCHANGE_UNCERTAIN": return .providerMessage("The server could not verify whether linking finished. Check the Plaid Dashboard for an active connection before retrying. See the server recovery guide.")
        case "INVALID_LINK_TOKEN": return .providerMessage("The sign-in has expired. Cancel this link and start again.")
        case "PRODUCT_NOT_READY": return pending
        case "INVALID_API_KEYS", "INVALID_CLIENT_ID", "INVALID_SECRET":
            return .providerMessage("Check your Plaid client ID and secret. The secret must match the selected environment.")
        default: return status == 200 ? unrecognized : .providerMessage("Your Plaid server could not complete the request (HTTP \(status)).")
        }
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 90
        return URLSession(configuration: config)
    }

    private static func send(_ request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, Int) {
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: PlaidRedirectPolicy())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == request.url, response.expectedContentLength <= Int64(limit) else { throw unrecognized }
            // Error bodies are small; never buffer a large one.
            let cap = http.statusCode == 200 ? limit : 65_536
            var body = Data()
            for try await byte in bytes {
                if body.count.isMultiple(of: 16_384) { try Task.checkCancellation() }
                guard body.count < cap else { throw unrecognized }
                body.append(byte)
            }
            return (body, http.statusCode)
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError where error.code == .cancelled { throw CancellationError() }
        catch let error as ProviderError { throw error }
        catch { throw ProviderError.providerMessage("Stashed could not reach your Plaid server. Check your connection and try again.") }
    }
}

/// Keep the bearer token on the configured origin even if the server redirects.
private final class PlaidRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Distinct from link recovery errors. All local links share a single vault
/// key, and retrying the next one can immediately repeat a declined prompt.
public struct PlaidKeychainError: Error, LocalizedError, Sendable {
    public static let needsForeground = Self(errorDescription: "This connection requires a manual sync.")
    public let errorDescription: String?
}

public enum PlaidHelperError: Error, LocalizedError, Equatable, Sendable {
    case exchangeUncertain, missingConnection, previewExpired

    public var errorDescription: String? {
        switch self {
        case .exchangeUncertain: "Plaid may have created this connection. Check the Plaid Dashboard before trying again."
        case .missingConnection: "This Mac has no saved credentials for this link. Use the original Mac to disconnect, or verify revocation in Plaid."
        case .previewExpired: "The Sandbox session ended. Start a new test."
        }
    }
}

public enum PlaidRetry: Error, LocalizedError, Sendable {
    case throttled, unavailable, offline
    public var errorDescription: String? {
        switch self {
        case .throttled: "Plaid limited requests. Sync will be available again after the cooldown."
        case .unavailable: "The institution is temporarily unavailable."
        case .offline: "Could not reach Plaid. Check your internet connection."
        }
    }
}
