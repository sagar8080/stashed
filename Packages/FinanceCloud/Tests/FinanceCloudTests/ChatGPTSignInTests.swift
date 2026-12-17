import CryptoKit
import Foundation
import Security
import Synchronization
import Testing
@testable import FinanceCloud

private typealias Object = [String: Any]
private func json(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

/// Generate an ephemeral issuer and synthetic public key. No fixtures on
/// disk, no saved private keys and no account, browser or service calls.
private struct FixtureIssuer {
    let signingKey: SecKey
    let keys: Data
    let client = "oaiapp_fixture"
    let subject = "synthetic-person"
    let attempt: ChatGPTAuthorization
    var grant: ChatGPTCallback.Grant { .init(code: "synthetic+code/=", clientID: client) }

    init(registration: ChatGPTRegistration? = nil) throws {
        attempt = try ChatGPTAuthorization(hostID: UUID(), registration: registration, requestConsent: false, port: 23456)
        let options = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary
        let key = try #require(SecKeyCreateRandomKey(options, nil))
        let publicKey = try #require(SecKeyCopyPublicKey(key))
        let bytes = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
        // PKCS #1, two INTEGERs. This fixture specifically generates 2048-bit
        // RSA with public exponent 65537, using Security's default.
        try #require(bytes.count == 270 && bytes.prefix(9) == Data([48, 130, 1, 10, 2, 130, 1, 1, 0]))
        try #require(bytes.suffix(5) == Data([2, 3, 1, 0, 1]))
        signingKey = key
        let modulus = bytes.subdata(in: 9..<265).chatGPTBase64URL
        keys = try json(["keys": [["kid": "fixture", "alg": "RS256", "kty": "RSA", "n": modulus, "e": "AQAB"]]])
    }

    func token(_ overrides: Object = [:], header: Object = [:]) throws -> String {
        let now = Int(Date().timeIntervalSince1970)
        var claims: Object = [
            "iss": "https://auth.openai.com", "sub": subject, "aud": client, "iat": now, "exp": now + 60,
            "nonce": attempt.nonce, "email": "person@example.invalid"
        ]
        claims.merge(overrides) { _, new in new }
        var fields: Object = ["alg": "RS256", "kid": "fixture"]
        fields.merge(header) { _, new in new }
        let message = try json(fields).chatGPTBase64URL + "." + json(claims).chatGPTBase64URL
        let signature = try #require(SecKeyCreateSignature(signingKey, .rsaSignatureMessagePKCS1v15SHA256,
                                                          Data(message.utf8) as CFData, nil) as Data?)
        return message + "." + signature.chatGPTBase64URL
    }

    func response(_ overrides: Object = [:]) throws -> Data {
        var result: Object = [
            "access_token": "first-synthetic-access", "refresh_token": "synthetic+refresh/=", "token_type": "Bearer",
            "scope": ChatGPTAuthorization.scope, "id_token": try token(), "expires_in": 3600
        ]
        result.merge(overrides) { _, new in new }
        return try json(result)
    }
}

private final class AuthStub: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        let body: Data
        var status: Int = 200
    }
    struct Request: Sendable {
        let url: String
        let body: String
        let method: String
    }
    static let replies = Mutex<[Reply]>([])
    static let requests = Mutex<[Request]>([])
    static func setup(_ responses: [Reply]) {
        requests.withLock { $0.removeAll() }
        replies.withLock { $0 = responses }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let input = request.httpBodyStream {
            input.open()
            defer { input.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            while case let n = input.read(&bytes, maxLength: bytes.count), n > 0 { data.append(contentsOf: bytes.prefix(n)) }
        }
        let observed = Request(url: request.url!.absoluteString, body: String(decoding: data, as: UTF8.self),
                               method: request.httpMethod ?? "")
        Self.requests.withLock { $0.append(observed) }
        guard let reply = Self.replies.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct ChatGPTSignInTests {
    private var client: ChatGPTAuthClient { ChatGPTAuthClient(protocolClass: AuthStub.self) }

    /// Exercise the real ephemeral socket with a denial. No browser, OAuth
    /// exchange, DNS lookup, account or external network is involved.
    @Test func browserDenialClosesRealLoopbackListener() async throws {
        let attempt = Task {
            try await ChatGPTSession.signIn(hostID: UUID(), remember: { _ in
                Issue.record("A denial tried to register an account")
            }, openBrowser: { authorization in
                let query = URLComponents(url: authorization, resolvingAgainstBaseURL: false)?.queryItems
                guard let state = query?.first(where: { $0.name == "state" })?.value,
                      let redirect = query?.first(where: { $0.name == "redirect_uri" })?.value,
                      let callback = URL(string: redirect + "?error=access_denied&state=" + state),
                      callback.host == "127.0.0.1", callback.scheme == "http" else { return false }
                let config = URLSessionConfiguration.ephemeral
                config.connectionProxyDictionary = [:]
                config.timeoutIntervalForResource = 3
                let client = URLSession(configuration: config)
                client.dataTask(with: callback) { _, _, _ in client.finishTasksAndInvalidate() }.resume()
                return true
            })
        }
        let watchdog = Task {
            try await Task.sleep(for: .seconds(5))
            attempt.cancel()
        }
        defer { watchdog.cancel() }
        await #expect(throws: ChatGPTSignInError.denied) { try await attempt.value }
    }

    @Test func signInUsesPKCEAndAcceptsOnlyItsOwnLoopbackCallback() throws {
        let host = UUID()
        let auth = try ChatGPTAuthorization(hostID: host, registration: nil, requestConsent: false, port: 43210)
        let url = try auth.url()
        #expect(url.scheme == "https" && url.host == "auth.openai.com" && url.path == "/api/accounts/authorize")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(query["ext_agent_host_id"] == "urn:uuid:" + host.uuidString.lowercased())
        #expect(query["agent_name_hint"] == "Stashed" && query["client_id"] == "dynamic_agent_client")
        #expect(query["redirect_uri"] == "http://127.0.0.1:43210/auth/callback")
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["code_challenge"] == Data(SHA256.hash(data: Data(auth.verifier.utf8))).chatGPTBase64URL)
        #expect(query["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")
        #expect(!url.absoluteString.contains(auth.verifier) && query["prompt"] == nil)
        func parse(_ params: String, _ host: String = "127.0.0.1:43210") throws -> ChatGPTCallback.Grant? {
            try ChatGPTCallback.parse("GET /auth/callback?\(params) HTTP/1.1\r\nHost: \(host)", attempt: auth)
        }
        let code = "state=\(auth.state)&code=x%2By%3D"
        let complete = code + "&client_id=oaiapp_fixture"
        #expect(try parse(complete)?.code == "x+y=")
        #expect(try parse(complete, "localhost:43210") == nil)
        #expect(try parse(complete, "127.0.0.1:43210\r\nHost: other") == nil)
        #expect(try parse(complete + "&%73tate=evil") == nil)
        #expect(try parse("state=other&error=access_denied") == nil)
        #expect(throws: ChatGPTSignInError.denied) { try parse("state=\(auth.state)&error=access_denied") }
        #expect(throws: ChatGPTSignInError.invalidResponse) { try parse(code) }
        #expect(throws: ChatGPTSignInError.invalidResponse) { try parse(complete + "&iss=evil") }
        #expect(throws: ChatGPTSignInError.invalidResponse) { try parse(code + "&client_id=dynamic_agent_client") }

        let registration = ChatGPTRegistration(clientID: "oaiapp_fixture", subject: "synthetic", email: "private@example.invalid")
        let again = try ChatGPTAuthorization(hostID: host, registration: registration, requestConsent: true, port: 43211)
        let second = try again.url().absoluteString
        #expect(second.contains("client_id=oaiapp_fixture") && second.contains("prompt=consent"))
        #expect(!second.contains("agent_name_hint") && !second.contains("private") && !second.contains("id_token_hint"))
        #expect(again.verifier != auth.verifier && again.nonce != auth.nonce && again.state != auth.state)
        let target = "GET /auth/callback?state=\(again.state)&code=test"
        let tail = " HTTP/1.1\r\nHost: 127.0.0.1:43211"
        #expect(try ChatGPTCallback.parse(target + tail, attempt: again)?.clientID == registration.clientID)
        #expect(throws: ChatGPTSignInError.invalidResponse) {
            try ChatGPTCallback.parse(target + "&client_id=other" + tail, attempt: again)
        }
    }

    @Test func verifiesSignedIdentityBeforeAcceptingTokens() throws {
        let issuer = try FixtureIssuer()
        func verify(_ token: String) throws -> ChatGPTIdentity {
            try ChatGPTIdentity.verify(token, keys: issuer.keys, clientID: issuer.client,
                                       nonce: issuer.attempt.nonce, refreshing: false)
        }
        let verified = try verify(issuer.token())
        #expect(verified.subject == issuer.subject)
        for claims: Object in [["iss": "https://example.invalid"], ["aud": "other"], ["nonce": "other"],
                               ["exp": 1], ["iat": 9_999_999_999], ["sub": ""], ["aud": [issuer.client, "other"]]] {
            let token = try issuer.token(claims)
            #expect(throws: ChatGPTSignInError.invalidResponse) { try verify(token) }
        }
        let valid = try issuer.token()
        let wrong = try issuer.token(header: ["alg": "none"])
        #expect(throws: ChatGPTSignInError.invalidResponse) { try verify(wrong) }
        let forged = valid.split(separator: ".").prefix(2).joined(separator: ".") + "." + Data(repeating: 0, count: 256).chatGPTBase64URL
        #expect(throws: ChatGPTSignInError.invalidResponse) { try verify(forged) }
    }

    @Test func remembersIssuedClientAndRotatesAndRevokesOnlyItsOwnSession() async throws {
        let issuer = try FixtureIssuer()
        let rotation = try json(["access_token": "next-access", "refresh_token": "next-refresh", "expires_in": 3600,
                                 "scope": ChatGPTAuthorization.scope, "token_type": "Bearer"])
        AuthStub.setup([.init(body: issuer.keys), .init(body: try issuer.response()), .init(body: issuer.keys),
                        .init(body: rotation), .init(body: Data())])
        let initial = try await client.exchange(issuer.grant, attempt: issuer.attempt) { pending in
            #expect(pending.clientID == "oaiapp_fixture" && pending.subject == nil)
            #expect(AuthStub.requests.withLock { $0.isEmpty })
        }
        #expect(initial.registration.subject == issuer.subject && initial.canUsePlan && initial.canRevoke)
        #expect(initial.expiresAt > Date() && String(reflecting: initial) == "ChatGPTSession")
        let registration = String(decoding: try JSONEncoder().encode(initial.registration), as: UTF8.self)
        #expect(!registration.contains("access") && !registration.contains("refresh") && !registration.contains("idToken"))
        let saved = try JSONDecoder().decode(ChatGPTSession.self, from: JSONEncoder().encode(initial))
        let renewed = try await client.refresh(saved)
        #expect(renewed.subject == saved.subject && renewed.accessToken == "next-access" && renewed.canUsePlan)
        try await client.revoke(renewed)
        let requests = AuthStub.requests.withLock { $0 }
        try #require(requests.count == 5)
        #expect(requests.allSatisfy { $0.url.hasPrefix("https://auth.openai.com/") && !$0.url.contains("?") })
        #expect(requests[0].method == "GET" && requests[0].url.hasSuffix("/.well-known/jwks.json"))
        #expect(requests[1].method == "POST" && requests[1].body.contains("client_id=oaiapp_fixture"))
        #expect(requests[1].body.contains("code=synthetic%2Bcode%2F%3D") && !requests[1].body.contains("client_secret"))
        #expect(requests[3].body.contains("refresh_token=synthetic%2Brefresh%2F%3D") && !requests[3].body.contains("scope="))
        #expect(requests[4].url.hasSuffix("/api/accounts/oauth/revoke") && requests[4].body.contains("token=next-refresh"))
    }

    @Test func identityAloneNeverGrantsInferenceAndFailuresAreRedacted() async throws {
        let issuer = try FixtureIssuer()
        AuthStub.setup([.init(body: issuer.keys), .init(body: try issuer.response(["scope": "openid profile email offline_access"]))])
        let disabled = try await client.exchange(issuer.grant, attempt: issuer.attempt) { _ in }
        #expect(!disabled.canUsePlan)
        let invalid = try json(["error": "refresh_token_reused", "error_description": "PRIVATE_RESPONSE"])
        AuthStub.setup([.init(body: issuer.keys), .init(body: invalid, status: 400)])
        await #expect(throws: ChatGPTSignInError.reauthenticate) { try await client.refresh(disabled) }
        AuthStub.setup([.init(body: issuer.keys), .init(body: invalid, status: 503)])
        await #expect(throws: ChatGPTSignInError.unavailable) { try await client.refresh(disabled) }
        let mismatch = try FixtureIssuer(registration: .init(clientID: issuer.client, subject: "different"))
        AuthStub.setup([.init(body: mismatch.keys), .init(body: try mismatch.response())])
        await #expect(throws: ChatGPTSignInError.invalidResponse) {
            try await client.exchange(mismatch.grant, attempt: mismatch.attempt) { _ in Issue.record("Overwrote a saved identity") }
        }
        AuthStub.setup([])
        await #expect(throws: ChatGPTSignInError.storage) {
            try await client.exchange(issuer.grant, attempt: issuer.attempt) { _ in throw URLError(.cannotWriteToFile) }
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.refresh(disabled)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(AuthStub.requests.withLock { $0.isEmpty })
    }
}
