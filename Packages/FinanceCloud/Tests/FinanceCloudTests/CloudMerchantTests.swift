import Foundation
import FinanceIntelligence
import Synchronization
import Testing
@testable import FinanceCloud

private typealias Object = [String: Any]

func token(_ scenario: String = "ok") -> String {
    "synthetic.oauth.token." + scenario
}

private func fixture(_ scenario: String = "ok") -> CloudMerchantCategorizer {
    CloudMerchantCategorizer(model: "gpt-fixture", accessToken: { token(scenario) }, protocolClass: MerchantStub.self)
}

private func batch() throws -> CategorizationRequest {
    try JSONDecoder().decode(CategorizationRequest.self, from: Data(#"""
        {"items":[{"key":"abcdef","merchant":"Example Cafe","band":"10 to 50"},
                  {"key":"ghjkmn","merchant":"Fixture Store","band":"under 10"}],
         "categories":["Dining","Groceries"]}
        """#.utf8))
}

private let valid = #"{"answers":[{"key":"abcdef","category":"Dining","confidence":"high"},{"key":"ghjkmn","category":"Unknown","confidence":"low"}]}"#

func response(_ text: String, finished: Bool = true, tool: Bool = false) throws -> Data {
    let message: Object = ["type": "message", "role": "assistant", "status": "completed",
                           "content": [["type": "output_text", "text": text]]]
    let envelope: Object = ["object": "response", "status": finished ? "completed" : "incomplete",
                            "output": [["type": tool ? "function_call" : "reasoning"], message]]
    var bytes = Data(": keepalive\r\n\r\ndata: ".utf8)
    bytes.append(try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": text]))
    bytes.append(Data("\n\nevent: response.completed\r\ndata: ".utf8))
    bytes.append(try JSONSerialization.data(withJSONObject: ["type": "response.completed", "response": envelope]))
    bytes.append(Data("\r\n\r\ndata: [DONE]\n\n".utf8))
    return bytes
}

private func decode(_ bytes: Data) throws -> Data {
    var events = ChatGPTEvents()
    for byte in bytes { try events.append(byte) }
    return try events.finish()
}

private func event(_ type: String, _ fields: Object = [:], end: String = "\n\n") throws -> Data {
    var object = fields
    object["type"] = type
    var bytes = Data("event: \(type)\r\ndata: ".utf8)
    bytes.append(try JSONSerialization.data(withJSONObject: object))
    bytes.append(Data(end.utf8))
    return bytes
}

private func streamedItem(_ value: String) -> Object {
    ["id": "msg_fixture", "role": "assistant", "type": "message", "status": "completed",
     "content": [["type": "output_text", "text": value]]]
}

private func directStream(_ text: String) throws -> Data {
    var data = Data(": alive\r\n\r\n".utf8)
    data.append(try event("response.created", ["response": ["id": "resp_fixture", "status": "in_progress"]]))
    data.append(try event("response.metadata", ["response_id": "resp_fixture", "metadata": ["version": 1]]))
    data.append(try event("response.output_item.added", ["item": ["type": "reasoning", "id": "r"], "output_index": 0]))
    data.append(try event("response.output_item.done", ["item": ["type": "reasoning", "id": "r"], "output_index": 0]))
    let item: Object = ["id": "msg_fixture", "role": "assistant", "type": "message", "status": "in_progress", "content": []]
    data.append(try event("response.output_item.added", ["item": item, "output_index": 1]))
    let index: Object = ["output_index": 1, "content_index": 0, "item_id": "msg_fixture"]
    data.append(try event("response.content_part.added", index.merging(["part": ["type": "output_text", "text": ""]]) { a, _ in a }))
    let split = text.count / 2
    for part in [text.prefix(split), text.dropFirst(split)] {
        var delta = index
        delta["delta"] = String(part)
        data.append(try event("response.output_text.delta", delta))
    }
    data.append(try event("response.output_text.done", index.merging(["text": text]) { a, _ in a }))
    data.append(try event("response.content_part.done", index.merging(["part": ["type": "output_text", "text": text]]) { a, _ in a }))
    data.append(try event("response.output_item.done", ["item": streamedItem(text), "output_index": 1]))
    data.append(try event("codex.response.metadata"))
    let terminal: Object = ["id": "resp_fixture", "status": "completed", "output": NSNull()]
    data.append(try event("response.completed", ["response": terminal], end: ""))
    return data
}

/// Intercept every scheme and host. Even the redirect destination is synthetic.
private final class MerchantStub: URLProtocol, @unchecked Sendable {
    static let followedRedirect = Mutex(false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        if url.host == "redirect.invalid" { Self.followedRedirect.withLock { $0 = true } }
        let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let scenario = String(auth.split(separator: ".").last ?? "")
        var headers = ["Content-Type": "text/event-stream; charset=utf-8"]
        var status = 200
        var body = Data(("PRIVATE_RESPONSE " + auth).utf8)
        switch scenario {
        case "catalog", "invalid":
            guard url.absoluteString == "https://api.openai.com/v1/models", request.httpMethod == "GET",
                  auth == "Bearer " + token(scenario), request.httpBody == nil else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            headers["Content-Type"] = "application/json"
            let models = [
                ["visibility": "list", "slug": "gpt-fixture-z", "display_name": "Example Z"],
                ["visibility": "hide", "slug": "private"],
                ["visibility": "list", "slug": scenario == "invalid" ? "gpt-fixture-z" : "gpt-fixture-a", "display_name": "Example A"]
            ]
            body = try! JSONSerialization.data(withJSONObject: ["models": models])
        case "ok": body = try! response(valid)
        case "direct":
            headers = [:]
            body = try! directStream(valid)
        case "untyped":
            headers = [:]
            body = Data("<html>PRIVATE_RESPONSE</html>".utf8)
        case "wrongtype":
            headers["Content-Type"] = "application/json"
            body = try! directStream(valid)
        case "denied": status = 401
        case "restricted": status = 403
        case "limited": status = 429
        case "quota":
            status = 403
            headers["Content-Type"] = "application/json"
            body = Data(#"{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}"#.utf8)
        case "html": headers["Content-Type"] = "text/html"
        case "oversized": body = Data(repeating: 65, count: 140_000)
        case "failed", "cancel":
            client?.urlProtocol(self, didFailWithError: URLError(scenario == "cancel" ? .cancelled : .cannotConnectToHost,
                userInfo: [NSLocalizedDescriptionKey: "PRIVATE_RESPONSE " + auth]))
            return
        case "redirect":
            let destination = URL(string: "https://redirect.invalid/")!
            status = 307
            headers["Location"] = destination.absoluteString
            let redirect = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: redirect)
        default: break
        }
        let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct CloudMerchantTests {

    @Test func credentialsStayInBearerHeader() async throws {
        #expect(CloudEngines.chatGPT(model: "gpt-fixture", accessToken: { token() }).engine == .openAI)
        #expect(Engine.openAI.isCloud)
        let engine = fixture()
        #expect(!String(reflecting: engine).contains(token()))
        #expect(Mirror(reflecting: engine).children.isEmpty)
        for invalid in ["", "small", token() + "\r\nHeader: value", token() + " ", String(repeating: "a", count: 16_385)] {
            let bad = CloudMerchantCategorizer(model: "gpt-fixture", accessToken: { invalid }, protocolClass: MerchantStub.self)
            await #expect(throws: CloudMerchantError.credentials) { try await bad.makeRequest(batch()) }
        }
        let expired = CloudMerchantCategorizer(model: "gpt-fixture", accessToken: { throw URLError(.userAuthenticationRequired) })
        await #expect(throws: CloudMerchantError.credentials) { try await expired.makeRequest(batch()) }
    }

    @Test func onlyVisibleAccountModelsInServerOrder() async throws {
        let models = try await ChatGPTTransport.models(accessToken: token("catalog"), protocolClass: MerchantStub.self)
        #expect(models == [ChatGPTModel(slug: "gpt-fixture-z", displayName: "Example Z"),
                           ChatGPTModel(slug: "gpt-fixture-a", displayName: "Example A")])
        await #expect(throws: CloudMerchantError.response) {
            try await ChatGPTTransport.models(accessToken: token("invalid"), protocolClass: MerchantStub.self)
        }
    }

    @Test func onlyThePrivacyGatePayloadLeavesTheDevice() async throws {
        let gated = PrivacyGate.prepare([
            .init(merchant: "WALGREENS 654321", amount: -23.45),
            .init(merchant: "VENMO WITHHELD", amount: -11),
        ], categories: ["Groceries", "Approved label"])
        #expect(gated.request.items.count == 1)
        let request = try await fixture().makeRequest(gated.request)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses" && request.httpMethod == "POST")
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token())
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
        let data = try #require(request.httpBody)
        let text = String(decoding: data, as: UTF8.self)
        for withheld in ["654321", "23.45", "WITHHELD", token()] { #expect(!text.contains(withheld)) }
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? Object)
        #expect(Set(body.keys) == ["model", "store", "stream", "instructions", "input", "text"])
        #expect(body["store"] as? Bool == false && body["stream"] as? Bool == true)
        #expect(body["model"] as? String == "gpt-fixture")
        let messages = try #require(body["input"] as? [[String: String]])
        #expect(messages == [["role": "user", "content": gated.request.preview]])
        let format = try #require((body["text"] as? Object)?["format"] as? Object)
        #expect(format["strict"] as? Bool == true && format["type"] as? String == "json_schema")
        let schema = try #require(format["schema"] as? Object)
        #expect(schema["additionalProperties"] as? Bool == false)
        let grammar = String(decoding: try JSONSerialization.data(withJSONObject: schema), as: UTF8.self)
        #expect(!grammar.contains("Approved label") && !grammar.lowercased().contains("walgreens"))
        let config = ChatGPTTransport.configuration()
        #expect(config.urlCache == nil && config.urlCredentialStorage == nil && config.httpCookieStorage == nil)
        #expect(!config.httpShouldSetCookies && config.httpCookieAcceptPolicy == .never)
    }

    @Test func acceptsCompleteAnswersAndWithholdsUnknowns() async throws {
        let suggestions = try await fixture().answers(for: batch())
        #expect(suggestions == [ModelAnswer(key: "abcdef", category: "Dining", confidence: .high)])
    }

    @Test func directRouteCanOmitContentTypeAndRepeatedOutput() async throws {
        let suggestions = try await fixture("direct").answers(for: batch())
        #expect(suggestions == [ModelAnswer(key: "abcdef", category: "Dining", confidence: .high)])
        let delta = try event("response.output_text.delta", ["delta": valid])
        let message = try event("response.output_item.done", ["item": streamedItem(valid)])
        for end in ["", "\n", "\r", "\r\n", "\n\n", "\r\n\r\n"] {
            let compact = try event("response.completed", ["response": ["id": "resp_fixture"]], end: end)
            #expect(try decode(delta + compact) == Data(valid.utf8))
            #expect(try decode(message + compact) == Data(valid.utf8))
        }
        let empty = try event("response.completed", ["response": ["output": []]])
        #expect(try decode(delta + empty) == Data(valid.utf8))
        let onlyType = try event("response.completed")
        #expect(try decode(delta + onlyType) == Data(valid.utf8))
        let multiLine = Data("event: message\nid: fixture\ndata: {\"type\":\"response.output_text.delta\",\ndata: \"delta\":\"Café\"}\n\n".utf8)
        #expect(try decode(multiLine + onlyType) == Data("Café".utf8))
    }

    @Test func compactCompletionStillRequiresOneConsistentNonRefusedAnswer() throws {
        let delta = try event("response.output_text.delta", [
            "delta": valid, "item_id": "msg_fixture", "output_index": 0, "content_index": 0
        ])
        let item = try event("response.output_item.done", ["item": streamedItem(valid)])
        let end = try event("response.completed", ["response": ["id": "resp_fixture"]])
        let created = try event("response.created", ["response": ["id": "different"]])
        let badID = try event("response.output_text.delta", ["item_id": "msg_other", "delta": "extra"])
        let refused: Object = ["type": "message", "role": "assistant", "content": [["type": "refusal", "refusal": "no"]]]
        let second = try event("response.output_text.delta", ["output_index": 1, "delta": "extra"])
        let badItem = try event("response.output_item.done", ["item": streamedItem("different")])
        let different = try event("response.content_part.done", ["part": ["type": "output_text", "text": "different"]])
        let badTerminal = try event("response.completed", ["response": ["output": [streamedItem("different")]]])
        let multiple = try event("response.completed", ["response": ["output": [streamedItem(valid), streamedItem(valid)]]])
        let invalid: [Data] = [
            end, item, delta, delta + item, delta + item + item + end, delta + badItem + end,
            delta + different + end, created + delta + end, delta + badID + end, delta + second + end,
            delta + badTerminal, delta + multiple, delta + end + end, delta + end.dropLast(3),
            delta + (try event("response.output_item.done", ["item": refused])) + end,
            delta + (try event("response.output_item.done", ["item": ["type": "function_call"]])) + end,
            delta + (try event("response.completed", ["response": ["status": "incomplete"]])),
            delta + (try event("response.completed", ["response": ["status": "failed"]])),
            delta + (try event("response.completed", ["response": ["error": ["message": "PRIVATE_RESPONSE"]]])),
            delta + (try event("response.completed", ["response": ["output": "bad"]])),
            delta + (try event("response.refusal.done")) + end, delta + (try event("response.incomplete")) + end,
            delta + (try event("response.metadata", ["error": "PRIVATE_RESPONSE"])) + end,
            delta + (try event("response.output_text.done", ["text": valid])) + delta + end
        ]
        for bad in invalid { #expect(throws: CloudMerchantError.response) { try decode(bad) } }
    }

    @Test func requiresBoundedCompletedConsistentStream() throws {
        let stream = try response(valid)
        #expect(try decode(stream) == Data(valid.utf8))
        let partial = Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}\n\n".utf8)
        let refusal = Data("data: {\"type\":\"response.refusal.delta\"}\n\n".utf8)
        let failed = Data("data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}\n\n".utf8)
        #expect(throws: CloudMerchantError.limit) { try decode(partial + failed) }
        for invalid in [
            try response(valid, finished: false), try response(valid, tool: true),
            partial, partial + stream, refusal + stream, stream + refusal,
            Data("data: [DONE]\n\n".utf8), Data(stream.dropLast(3)), Data(repeating: 97, count: 131_073)
        ] {
            #expect(throws: CloudMerchantError.response) { try decode(invalid) }
        }
    }

    @Test func rejectsEntireMalformedBatch() throws {
        let request = try batch()
        let malformed = [
            #"{"answers":[]}"#, valid.replacingOccurrences(of: "abcdef", with: "ghjkmn"),
            valid.replacingOccurrences(of: "ghjkmn", with: "absent"),
            valid.replacingOccurrences(of: "Dining", with: "Other"),
            valid.replacingOccurrences(of: "high", with: "certain"),
            valid.replacingOccurrences(of: "low", with: "high"),
            valid.replacingOccurrences(of: #""answers":"#, with: #""notes":"unexpected","answers":"#),
            valid.replacingOccurrences(of: #""key":"#, with: #""extra":"unexpected","key":"#),
        ]
        let engine = fixture()
        for reply in malformed {
            #expect(throws: CloudMerchantError.response) { try engine.validate(Data(reply.utf8), for: request) }
        }
    }

    @Test func transportRejectsRedirectsAndRedactsFailures() async throws {
        let errors: [String: CloudMerchantError] = [
            "denied": .credentials, "restricted": .restricted, "quota": .limit,
             "limited": .limit, "failed": .unavailable, "redirect": .unavailable,
            "malformed": .response, "oversized": .response, "html": .response, "untyped": .response, "wrongtype": .response
        ]
        for (scenario, expected) in errors {
            let engine = fixture(scenario)
            do {
                _ = try await engine.answers(for: batch())
                Issue.record("Unexpected successful response")
            } catch let error as CloudMerchantError {
                #expect(error == expected)
                #expect(!error.localizedDescription.contains("PRIVATE_RESPONSE"))
                #expect(!error.localizedDescription.contains(token(scenario)))
            }
        }
        #expect(!MerchantStub.followedRedirect.withLock { $0 })
        let engine = fixture("cancel")
        await #expect(throws: CancellationError.self) { try await engine.answers(for: batch()) }
    }
}
