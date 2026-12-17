import Foundation
import CryptoKit
import Security

public enum ChatGPTSignInError: LocalizedError, Equatable, Sendable {
    case denied, reauthenticate, invalidClient, invalidResponse, unavailable, timedOut, callback, browser, storage

    public var errorDescription: String? {
        switch self {
        case .denied: "ChatGPT access was declined."
        case .reauthenticate: "Your ChatGPT session needs a new sign-in."
        case .invalidClient: "ChatGPT could not recognize this connection. Add a new connection."
        case .invalidResponse: "Stashed couldn’t verify the ChatGPT response. Try signing in again."
        case .unavailable: "ChatGPT sign-in is temporarily unavailable. Check your connection and try again."
        case .timedOut: "ChatGPT sign-in timed out. Start again to continue."
        case .callback: "Stashed couldn’t start a local return address for ChatGPT sign-in."
        case .browser: "Stashed couldn’t open the browser for ChatGPT sign-in."
        case .storage: "Stashed couldn’t save the ChatGPT connection on this device."
        }
    }
}

/// A registration stays bound to one user and workspace. Keep it across
/// logout, even when another registration has the same email address.
public struct ChatGPTRegistration: Codable, Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let clientID: String
    public let subject: String?
    public let email: String?

    public init(clientID: String, subject: String? = nil, email: String? = nil) {
        self.clientID = clientID
        self.subject = subject
        self.email = email
    }

    public var description: String { "ChatGPTRegistration" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Store this entire value atomically, in a local Keychain item only. Do not
/// include it in the workspace, preferences, backups, diagnostics or UI.
public struct ChatGPTSession: Codable, Sendable, CustomStringConvertible, CustomReflectable {
    public let clientID: String
    public let subject: String
    public let email: String?
    public let accessToken: String
    public let expiresAt: Date
    let refreshToken: String?
    let idToken: String
    let nonce: String
    let scopes: Set<String>

    public var registration: ChatGPTRegistration {
        ChatGPTRegistration(clientID: clientID, subject: subject, email: email)
    }
    public var canUsePlan: Bool { scopes.isSuperset(of: ["chatgpt.tokens.use.direct", "resource.invoke"]) }
    public var canRevoke: Bool { refreshToken != nil }
    public var description: String { "ChatGPTSession" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    /// The host opens the supplied URL in the system browser. Persist the
    /// issued ID before exchanging its one-use code, then replace that pending
    /// registration with the verified one when saving the returned session.
    public static func signIn(
        hostID: UUID, registration: ChatGPTRegistration? = nil, requestConsent: Bool = false,
        remember: @escaping @Sendable (ChatGPTRegistration) async throws -> Void,
        openBrowser: @escaping @MainActor @Sendable (URL) -> Bool
    ) async throws -> ChatGPTSession {
        try Task.checkCancellation()
        let listener = try ChatGPTCallback()
        defer { listener.close() }
        let attempt = try ChatGPTAuthorization(hostID: hostID, registration: registration,
                                               requestConsent: requestConsent, port: listener.port)
        let url = try attempt.url()
        let opened = await MainActor.run { !Task.isCancelled && openBrowser(url) }
        try Task.checkCancellation()
        guard opened else { throw ChatGPTSignInError.browser }
        let grant = try await listener.wait(for: attempt)
        listener.close()
        return try await ChatGPTAuthClient().exchange(grant, attempt: attempt, remember: remember)
    }

    /// Serialize renewals per registration. Each successful renewal rotates
    /// the refresh token and invalidates the previous one.
    public func refreshed() async throws -> ChatGPTSession {
        try await ChatGPTAuthClient().refresh(self)
    }

    /// The caller stops requests and erases local tokens even if remote
    /// revocation cannot be confirmed.
    public func revoke() async throws {
        try await ChatGPTAuthClient().revoke(self)
    }
}

struct ChatGPTAuthorization: Sendable {
    let hostID: UUID
    let registration: ChatGPTRegistration?
    let requestConsent: Bool
    let redirect: String
    let state: String
    let nonce: String
    let verifier: String
    static let resource = "https://api.openai.com/v1"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"

    init(hostID: UUID, registration: ChatGPTRegistration?, requestConsent: Bool, port: UInt16) throws {
        guard port != 0 else { throw ChatGPTSignInError.callback }
        if let registration, !Self.isClientID(registration.clientID) { throw ChatGPTSignInError.invalidClient }
        self.hostID = hostID
        self.registration = registration
        self.requestConsent = requestConsent
        redirect = "http://127.0.0.1:\(port)/auth/callback"
        state = try Self.random()
        nonce = try Self.random()
        verifier = try Self.random()
    }

    static func isClientID(_ value: String) -> Bool {
        value != "dynamic_agent_client" && value.wholeMatch(of: /[A-Za-z0-9_-]{1,512}/) != nil
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ChatGPTSignInError.unavailable
        }
        return Data(bytes).chatGPTBase64URL
    }

    func url() throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "auth.openai.com"
        parts.path = "/api/accounts/authorize"
        var query = [
            "client_id": registration?.clientID ?? "dynamic_agent_client",
            "ext_agent_host_id": "urn:uuid:" + hostID.uuidString.lowercased(),
            "response_type": "code", "redirect_uri": redirect, "scope": Self.scope, "resource": Self.resource,
            "state": state, "nonce": nonce, "code_challenge_method": "S256",
            "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).chatGPTBase64URL
        ]
        if registration == nil { query["agent_name_hint"] = "Stashed" }
        if requestConsent { query["prompt"] = "consent" }
        // Avoid exposing identity tokens or email in browser history.
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw ChatGPTSignInError.browser }
        return url
    }
}

struct ChatGPTAuthClient: Sendable {
    var protocolClass: URLProtocol.Type?
    private enum Endpoint: String {
        case token = "/api/accounts/oauth/token"
        case keys = "/.well-known/jwks.json"
        case revoke = "/api/accounts/oauth/revoke"

        // The production OpenID discovery document specifies these exact
        // endpoints. Never accept an endpoint from an incoming token or URL.
        var url: URL { URL(string: "https://auth.openai.com" + rawValue)! }
    }

    func exchange(_ grant: ChatGPTCallback.Grant, attempt: ChatGPTAuthorization,
                  remember: @Sendable (ChatGPTRegistration) async throws -> Void) async throws -> ChatGPTSession {
        try Task.checkCancellation()
        guard ChatGPTAuthorization.isClientID(grant.clientID),
              attempt.registration == nil || attempt.registration?.clientID == grant.clientID else {
            throw ChatGPTSignInError.invalidClient
        }
        if attempt.registration == nil {
            do { try await remember(.init(clientID: grant.clientID, subject: nil, email: nil)) }
            catch is CancellationError { throw CancellationError() }
            catch { throw ChatGPTSignInError.storage }
        }
        return try await tokens([
            "grant_type": "authorization_code", "code": grant.code, "client_id": grant.clientID,
            "code_verifier": attempt.verifier, "redirect_uri": attempt.redirect, "resource": ChatGPTAuthorization.resource
        ], clientID: grant.clientID, nonce: attempt.nonce, subject: attempt.registration?.subject, replacing: nil)
    }

    func refresh(_ session: ChatGPTSession) async throws -> ChatGPTSession {
        try Task.checkCancellation()
        guard let refresh = session.refreshToken, !refresh.isEmpty else { throw ChatGPTSignInError.reauthenticate }
        return try await tokens([
            "grant_type": "refresh_token", "client_id": session.clientID, "refresh_token": refresh,
            "resource": ChatGPTAuthorization.resource
        ], clientID: session.clientID, nonce: session.nonce, subject: session.subject, replacing: session)
    }

    func revoke(_ session: ChatGPTSession) async throws {
        try Task.checkCancellation()
        guard let refresh = session.refreshToken else { return }
        let fields = ["client_id": session.clientID, "token": refresh, "token_type_hint": "refresh_token"]
        do { _ = try await request(.revoke, fields: fields) }
        catch ChatGPTSignInError.unavailable {
            try await Task.sleep(for: .milliseconds(500))
            _ = try await request(.revoke, fields: fields)
        }
    }

    private struct TokenResponse: Decodable {
        let token_type: String
        let expires_in: Int
        let access_token: String
        let refresh_token: String?
        let id_token: String?
        let scope: String?
    }

    private func tokens(_ fields: [String: String], clientID: String, nonce: String, subject: String?,
                        replacing previous: ChatGPTSession?) async throws -> ChatGPTSession {
        // Obtain keys before using a single-use code or rotating a token.
        let keys = try await request(.keys)
        let start = Date()
        let data = try await request(.token, fields: fields)
        guard let result = try? JSONDecoder().decode(TokenResponse.self, from: data),
              result.token_type.lowercased() == "bearer", (1...86400).contains(result.expires_in),
              Self.validToken(result.access_token), result.refresh_token.map(Self.validToken) != false,
              let idToken = result.id_token ?? previous?.idToken,
              let scopes = result.scope.map({ Set($0.split(separator: " ").map(String.init)) }) ?? previous?.scopes,
              !scopes.isEmpty, previous?.scopes.isSuperset(of: scopes) != false,
              !(scopes.contains("offline_access") || previous != nil) || result.refresh_token != nil
        else { throw ChatGPTSignInError.invalidResponse }
        let identity: ChatGPTIdentity
        if result.id_token == nil, let previous {
            identity = ChatGPTIdentity(subject: previous.subject, email: previous.email)
        } else {
            identity = try ChatGPTIdentity.verify(idToken, keys: keys, clientID: clientID, nonce: nonce,
                                                 refreshing: previous != nil)
        }
        guard subject == nil || subject == identity.subject else { throw ChatGPTSignInError.invalidResponse }
        return ChatGPTSession(clientID: clientID, subject: identity.subject, email: identity.email ?? previous?.email,
                              accessToken: result.access_token, expiresAt: start.addingTimeInterval(Double(result.expires_in)),
                              refreshToken: result.refresh_token, idToken: idToken, nonce: nonce, scopes: scopes)
    }

    private static func validToken(_ value: String) -> Bool {
        (1...32_768).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    private func request(_ endpoint: Endpoint, fields: [String: String]? = nil) async throws -> Data {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForResource = 25
        if let protocolClass { config.protocolClasses = [protocolClass] }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var outbound = URLRequest(url: endpoint.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        outbound.setValue("application/json", forHTTPHeaderField: "Accept")
        outbound.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let fields {
            outbound.httpMethod = "POST"
            outbound.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            let pairs = try fields.sorted { $0.key < $1.key }.map { key, value in
                guard let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) else {
                    throw ChatGPTSignInError.invalidResponse
                }
                return key + "=" + encoded
            }
            outbound.httpBody = Data(pairs.joined(separator: "&").utf8)
        }
        do {
            let (bytes, response) = try await session.bytes(for: outbound, delegate: RefuseSignInRedirects())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == endpoint.url else {
                throw ChatGPTSignInError.invalidResponse
            }
            if http.statusCode >= 500 || http.statusCode == 429 { throw ChatGPTSignInError.unavailable }
            let limit = endpoint == .keys ? 1_048_576 : 131_072
            guard http.expectedContentLength <= Int64(limit) else { throw ChatGPTSignInError.invalidResponse }
            var body = Data()
            for try await byte in bytes {
                if body.count.isMultiple(of: 4096) { try Task.checkCancellation() }
                guard body.count < limit else { throw ChatGPTSignInError.invalidResponse }
                body.append(byte)
            }
            try Task.checkCancellation()
            guard http.statusCode == 200 else { throw Self.error(for: body) }
            if endpoint == .revoke {
                guard body.isEmpty else { throw ChatGPTSignInError.invalidResponse }
            } else {
                guard http.mimeType == "application/json" || (endpoint == .keys && http.mimeType == "application/jwk-set+json")
                else { throw ChatGPTSignInError.invalidResponse }
            }
            return body
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw (error as? ChatGPTSignInError) ?? .unavailable
        }
    }

    private static func error(for body: Data) -> ChatGPTSignInError {
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let code = object?["error"] as? String ?? (object?["error"] as? [String: Any])?["code"] as? String
        switch code {
        case "access_denied": return .denied
        case "invalid_client": return .invalidClient
        case "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
             "refresh_token_invalidated", "refresh_token_reused": return .reauthenticate
        default: return .invalidResponse
        }
    }
}

private final class RefuseSignInRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
