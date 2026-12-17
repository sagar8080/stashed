import Foundation

public struct ChatGPTModel: Codable, Equatable, Sendable {
    public let slug: String
    public let displayName: String

    public init(slug: String, displayName: String) {
        self.slug = slug
        self.displayName = displayName
    }
}

extension CloudEngines {
    /// Fetch for the selected ChatGPT account on sign-in and after account changes.
    public static func chatGPTModels(accessToken: String) async throws -> [ChatGPTModel] {
        try await ChatGPTTransport.models(accessToken: accessToken)
    }
}

/// The caller supplies a current OAuth credential immediately before each
/// request. Neither a conversation nor a categorization engine stores a token.
enum ChatGPTTransport {
    static let catalog = URL(string: "https://api.openai.com/v1/models")!
    static let inference = URL(string: "https://api.openai.com/v1/responses")!

    static func validModel(_ name: String) -> Bool {
        (1...128).contains(name.utf8.count) && name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil
    }

    static func models(accessToken: String, protocolClass: URLProtocol.Type? = nil) async throws -> [ChatGPTModel] {
        try Task.checkCancellation()
        let request = try authorized(catalog, token: accessToken)
        let data = try await receive(request, protocolClass: protocolClass)
        guard let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = document["models"] as? [[String: Any]], models.count <= 1024 else {
            throw CloudMerchantError.response
        }
        var result = [ChatGPTModel]()
        var seen = Set<String>()
        for item in models where item["visibility"] as? String == "list" {
            guard let slug = item["slug"] as? String, validModel(slug), seen.insert(slug).inserted,
                  let title = item["display_name"] as? String, (1...128).contains(title.count),
                  title == title.trimmingCharacters(in: .whitespacesAndNewlines),
                  title.rangeOfCharacter(from: .controlCharacters) == nil,
                  !slug.contains(accessToken), !title.contains(accessToken) else { throw CloudMerchantError.response }
            result.append(.init(slug: slug, displayName: title))
        }
        try Task.checkCancellation()
        return result
    }

    private static func authorized(_ url: URL, token: String) throws -> URLRequest {
        guard (16...16_384).contains(token.utf8.count), !token.hasPrefix("sk-"),
              token.wholeMatch(of: #/[a-zA-Z0-9._~+/-]+=*/#) != nil else { throw CloudMerchantError.credentials }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = url == catalog ? "GET" : "POST"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(url == catalog ? "application/json" : "text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("Stashed", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func request(model: String, accessToken: String, body: Data) throws -> URLRequest {
        var request = try authorized(inference, token: accessToken)
        guard validModel(model), !body.isEmpty, body.count <= 96 * 1024, body.range(of: Data(accessToken.utf8)) == nil else {
            throw CloudMerchantError.input
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 120
        return config
    }

    /// Only an account catalog or the validated final output can leave the transport.
    static func receive(_ request: URLRequest, protocolClass: URLProtocol.Type?) async throws -> Data {
        guard request.url == catalog || request.url == inference else { throw CloudMerchantError.input }
        let config = configuration()
        if let protocolClass { config.protocolClasses = [protocolClass] }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request, delegate: RejectCloudRedirects())
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw CloudMerchantError.response }
            // The ChatGPT plan route can send a valid stream without this
            // header. Check the wire header so MIME sniffing cannot substitute
            // another type. A declared incompatible type is still an error.
            let declared = http.value(forHTTPHeaderField: "Content-Type")?
                .components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
            if http.statusCode != 200 {
                var errorBody = Data()
                if declared == nil || declared == "application/json" {
                    for try await byte in bytes {
                        guard errorBody.count < 8192 else { break }
                        errorBody.append(byte)
                    }
                }
                let info = try? JSONSerialization.jsonObject(with: errorBody) as? [String: Any]
                let error = info?["error"] as? [String: Any]
                let code = error?["code"] as? String ?? info?["error"] as? String ?? info?["code"] as? String
                throw failure(code: code, status: http.statusCode)
            }
            let streaming = request.url == inference
            let limit = streaming ? 2 * 1024 * 1024 : 4 * 1024 * 1024
            guard streaming ? (declared == nil || declared == "text/event-stream") : declared == "application/json",
                  response.expectedContentLength <= Int64(limit) else { throw CloudMerchantError.response }
            var data = Data(), events = ChatGPTEvents(), size = 0
            for try await byte in bytes {
                if size.isMultiple(of: 4096) { try Task.checkCancellation() }
                guard size < limit else { throw CloudMerchantError.response }
                size += 1
                if streaming { try events.append(byte) } else { data.append(byte) }
            }
            try Task.checkCancellation()
            if streaming { return try events.finish() }
            return data
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw (error as? CloudMerchantError) ?? .unavailable
        }
    }

    static func failure(code: String?, status: Int? = nil) -> CloudMerchantError {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": return .limit
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return .unavailable
        case "subscription_sharing_invalid_user": return .credentials
        case "subscription_sharing_unsupported_capability": return .unsupported
        case "subscription_sharing_user_not_eligible", "subscription_sharing_route_not_supported",
             "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": return .restricted
        default: break
        }
        switch status {
        case 401: return .credentials
        case 403: return .restricted
        case 402, 429: return .limit
        case 400: return .unsupported
        case nil: return .response
        default: return .unavailable
        }
    }
}

/// Bounded SSE decoder. Text deltas never leave this object, and cannot commit
/// a result before the terminal event. A late refusal or limit invalidates it.
struct ChatGPTEvents {
    private typealias Object = [String: Any]
    private static let frameLimit = 128 * 1024
    private var line = Data(), payload = Data(), deltas = Data()
    private var name: String?
    private var completed: Data?
    private var previousCR = false, terminated = false
    private var count = 0
    private var responseID: String?, messageID: String?, outputIndex: Int?
    private var finishedParts = Set<String>()

    mutating func append(_ byte: UInt8) throws {
        let afterCR = previousCR
        previousCR = byte == 13
        if byte == 10 && afterCR { return }
        if byte != 10 && byte != 13 {
            guard line.count < Self.frameLimit else { throw CloudMerchantError.response }
            line.append(byte)
            return
        }
        if line.isEmpty {
            guard name == nil || !payload.isEmpty else { throw CloudMerchantError.response }
            if !payload.isEmpty { try dispatch() }
            name = nil
            payload.removeAll(keepingCapacity: true)
            return
        }
        defer { line.removeAll(keepingCapacity: true) }
        guard let text = String(data: line, encoding: .utf8) else { throw CloudMerchantError.response }
        if text.hasPrefix(":") { return }
        guard let colon = text.firstIndex(of: ":") else { throw CloudMerchantError.response }
        var content = text[text.index(after: colon)...]
        if content.first == " " { content = content.dropFirst() }
        switch text[..<colon] {
        case "event":
            guard name == nil, content.utf8.count <= 128 else { throw CloudMerchantError.response }
            name = String(content)
        case "data":
            guard payload.count + content.utf8.count < Self.frameLimit else { throw CloudMerchantError.response }
            if !payload.isEmpty { payload.append(10) }
            payload.append(contentsOf: content.utf8)
        case "id", "retry": break
        default: throw CloudMerchantError.response
        }
    }

    private mutating func dispatch() throws {
        count += 1
        guard !terminated, count <= 8192 else { throw CloudMerchantError.response }
        if payload == Data("[DONE]".utf8) {
            guard completed != nil, name == nil else { throw CloudMerchantError.response }
            terminated = true
            return
        }
        guard let event = try? JSONSerialization.jsonObject(with: payload) as? Object,
              let type = event["type"] as? String, name == nil || name == type || name == "message" else {
            throw CloudMerchantError.response
        }
        let response = event["response"] as? Object
        if ["response.failed", "response.incomplete", "error", "response.error"].contains(type) ||
            Self.present(event["error"]) || Self.present(response?["error"]) {
            let detail = response?["error"] ?? event["error"]
            let code = (detail as? Object)?["code"] as? String ?? detail as? String ?? event["code"] as? String
            throw ChatGPTTransport.failure(code: code)
        }
        guard !Self.present(response?["incomplete_details"]), !Self.present(event["incomplete_details"]),
              !Self.present(event["refusal"]), !Self.present(response?["refusal"]) else { throw CloudMerchantError.response }
        try Self.track(event["response_id"], in: &responseID)
        try Self.track(response?["id"], in: &responseID)
        // Routing and usage metadata may accompany a direct-plan response.
        // They carry no answer text, and cannot substitute for completion.
        if type == "response.metadata" || type == "codex.response.metadata" { return }
        guard completed == nil else { throw CloudMerchantError.response }
        switch type {
        case "response.output_text.delta":
            try trackMessage(event)
            guard finishedParts.isEmpty, let delta = event["delta"] as? String,
                  deltas.count + delta.utf8.count <= Self.frameLimit else {
                throw CloudMerchantError.response
            }
            deltas.append(contentsOf: delta.utf8)
        case "response.output_text.done":
            try trackMessage(event)
            try confirm(event, source: type)
        case "response.output_item.added", "response.output_item.done":
            guard let item = event["item"] as? Object else { throw CloudMerchantError.response }
            if item["type"] as? String == "reasoning" { return }
            try trackMessage(event)
            try message(item, source: type)
        case "response.content_part.added", "response.content_part.done":
            guard let part = event["part"] as? Object else { throw CloudMerchantError.response }
            if part["type"] as? String == "reasoning_text" { return }
            guard part["type"] as? String == "output_text" else { throw CloudMerchantError.response }
            try trackMessage(event)
            if type == "response.content_part.done" { try confirm(part, source: type) }
        case "response.created", "response.in_progress", "response.queued",
             "response.reasoning_summary_part.added", "response.reasoning_summary_part.done",
             "response.reasoning_summary_text.delta", "response.reasoning_summary_text.done",
             "response.reasoning_text.delta", "response.reasoning_text.done":
            break
        case "response.completed":
            // The SIWC client accumulates deltas and waits for this event.
            // A compact completion need not repeat the output. If it does,
            // require exactly one assistant message matching the stream.
            guard event["response"] == nil || response != nil,
                  response?["object"] == nil || response?["object"] as? String == "response",
                  response?["status"] == nil || response?["status"] as? String == "completed",
                  event["status"] == nil || event["status"] as? String == "completed" else {
                throw CloudMerchantError.response
            }
            if Self.present(response?["output"]) {
                guard let output = response?["output"] as? [Object] else { throw CloudMerchantError.response }
                if let last = output.last {
                    guard output.dropLast().allSatisfy({ $0["type"] as? String == "reasoning" }) else {
                        throw CloudMerchantError.response
                    }
                    try message(last, source: type)
                }
            }
            guard !deltas.isEmpty else { throw CloudMerchantError.response }
            completed = deltas
        default: throw CloudMerchantError.response
        }
    }

    private static func present(_ value: Any?) -> Bool { value != nil && !(value is NSNull) }

    private static func track(_ id: Any?, in seen: inout String?) throws {
        guard let id else { return }
        guard let value = id as? String, (1...512).contains(value.utf8.count), seen == nil || seen == value else {
            throw CloudMerchantError.response
        }
        seen = value
    }

    private mutating func trackMessage(_ event: Object) throws {
        try Self.track(event["item_id"], in: &messageID)
        if let raw = event["output_index"] {
            guard let index = raw as? Int, index >= 0, outputIndex == nil || outputIndex == index else {
                throw CloudMerchantError.response
            }
            outputIndex = index
        }
        if let raw = event["content_index"], raw as? Int != 0 { throw CloudMerchantError.response }
    }

    private mutating func message(_ item: Object, source: String) throws {
        guard item["type"] as? String == "message", item["role"] as? String == "assistant",
              !Self.present(item["refusal"]), !Self.present(item["error"]),
              !Self.present(item["phase"]) || item["phase"] as? String == "final_answer" else {
            throw CloudMerchantError.response
        }
        try Self.track(item["id"], in: &messageID)
        if source == "response.output_item.added" {
            guard finishedParts.isEmpty,
                  item["status"] == nil || item["status"] as? String == "in_progress",
                  item["content"] == nil || (item["content"] as? [Object])?.isEmpty == true else {
                throw CloudMerchantError.response
            }
            return
        }
        guard item["status"] == nil || item["status"] as? String == "completed",
              let content = item["content"] as? [Object], content.count == 1,
              content[0]["type"] as? String == "output_text" else { throw CloudMerchantError.response }
        try confirm(content[0], source: source)
    }

    private mutating func confirm(_ value: Object, source: String) throws {
        guard finishedParts.insert(source).inserted, !Self.present(value["refusal"]),
              let text = value["text"] as? String, (1...Self.frameLimit).contains(text.utf8.count),
              deltas.isEmpty || deltas.elementsEqual(text.utf8) else { throw CloudMerchantError.response }
        if deltas.isEmpty { deltas = Data(text.utf8) }
    }

    mutating func finish() throws -> Data {
        // A clean EOF can terminate a complete final record without a blank
        // line. Flush through the normal decoder so partial JSON still fails.
        if !line.isEmpty { try append(10) }
        if !payload.isEmpty || name != nil { try dispatch() }
        payload.removeAll()
        name = nil
        guard line.isEmpty, payload.isEmpty, name == nil, let completed else { throw CloudMerchantError.response }
        return completed
    }
}

/// Even a same-origin redirect would resend the approved payload.
private final class RejectCloudRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
