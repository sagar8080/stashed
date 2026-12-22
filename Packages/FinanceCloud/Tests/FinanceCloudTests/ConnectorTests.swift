import Darwin
import FinanceCore
import FinanceIntelligence
import Foundation
import Synchronization
import Testing
@testable import FinanceCloud

/// A real client on the loopback interface, against a fictional ledger.
@Suite(.serialized) struct ConnectorTests {
    static let token = "fixture-token-that-is-long-enough-0001"
    static let secrets = ["example", "store", "private checking", "local bank", "hiddenid", "18.43", "1843.2", "robin", "2026-11-12"]

    final class Host: Sendable {
        let logged = Mutex<[AssistantStep]>([])
        let isLocked = Mutex(false)
        let book = Mutex<AssistantBook?>(nil)
        let hold = Mutex(false)

        static func makeBook(merchant: String = "EXAMPLE STORE") -> AssistantBook {
            let calendar = Calendar(identifier: .gregorian)
            let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!, date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12))!
            return AssistantBook(snapshot: .init(accounts: [.init(id: "hiddenID", name: "Private checking", institution: "Local bank", kind: .checking, currency: "USD", balance: 100, asOf: today)],
                                                 transactions: [.init(id: "1", accountID: "hiddenID", date: date, merchant: merchant, amount: Decimal(-184321) / 100, category: "Dining"),
                                                                .init(id: "2", accountID: "hiddenID", date: date, merchant: "ANOTHER PLACE", amount: -20, category: "Trip with Robin")]),
                                 currency: "USD", accounts: [.init(id: "hiddenID", name: "Private checking", kind: "checking")], categories: ["Dining", "Trip with Robin"], recurring: [], today: today, calendar: calendar)
        }

        init() { book.withLock { $0 = Self.makeBook() } }

        func start(port: UInt16 = 0) throws -> LedgerConnector {
            try LedgerConnector(port: port, token: ConnectorTests.token, version: "1.2.0", source: .init { [self] in
                while hold.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
                guard !isLocked.withLock({ $0 }) else { throw CancellationError() }
                return book.withLock { $0! }
            } maySearch: { !$0.lowercased().contains("another") } report: { [self] step in
                guard !isLocked.withLock({ $0 }) else { throw CancellationError() }
                logged.withLock { $0.append(step) }
            })
        }
    }

    /// Sends raw bytes and reads until the server closes.
    static func raw(_ port: UInt16, _ bytes: Data) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
                defer { Darwin.close(fd) }
                var on: Int32 = 1, limit = timeval(tv_sec: 15, tv_usec: 0), address = sockaddr_in()
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = port.bigEndian
                address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
                let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                guard connected == 0 else { continuation.resume(returning: "refused"); return }
                var sent = 0
                bytes.withUnsafeBytes { buffer in
                    while sent < buffer.count {
                        let size = Darwin.send(fd, buffer.baseAddress! + sent, min(8192, buffer.count - sent), 0)
                        if size <= 0 { break }
                        sent += size
                    }
                }
                var reply = Data(), buffer = [UInt8](repeating: 0, count: 8192)
                while case let size = Darwin.recv(fd, &buffer, buffer.count, 0), size > 0 { reply.append(contentsOf: buffer.prefix(size)) }
                continuation.resume(returning: String(decoding: reply, as: UTF8.self))
            }
        }
    }

    static func post(_ port: UInt16, _ body: String, headers: [String: String?] = [:], line: String = "POST /mcp HTTP/1.1") async -> String {
        var all: [String: String?] = ["Host": "127.0.0.1:\(port)", "Authorization": "Bearer " + token, "Content-Type": "application/json", "Accept": "application/json, text/event-stream",
                                      "Content-Length": "\(body.utf8.count)"]
        for (name, value) in headers { all[name] = value }
        let head = [line] + all.compactMap { name, value in value.map { "\(name): \($0)" } }
        return await raw(port, Data((head.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8))
    }

    static func status(_ reply: String) -> Int? { reply.split(separator: " ").dropFirst().first.flatMap { Int($0) } }
    static func json(_ reply: String) throws -> [String: Any] {
        let body = try #require(reply.range(of: "\r\n\r\n")).upperBound
        return try #require(try JSONSerialization.jsonObject(with: Data(reply[body...].utf8)) as? [String: Any])
    }

    static func legacy(_ method: String, _ params: String = "{}") -> String { #"{"jsonrpc":"2.0","id":7,"method":"\#(method)","params":\#(params)}"# }
    static func modern(_ port: UInt16, _ method: String, name: String? = nil, arguments: String = "{}", version: String = "2026-07-28", headers: [String: String?] = [:]) async -> String {
        let call = name.map { #""name":"\#($0)","arguments":\#(arguments),"# } ?? ""
        let body = #"{"jsonrpc":"2.0","id":"a-1","method":"\#(method)","params":{\#(call)"_meta":{"io.modelcontextprotocol/protocolVersion":"\#(version)","io.modelcontextprotocol/clientCapabilities":{},"io.modelcontextprotocol/clientInfo":{"name":"fixture","version":"1"}}}}"#
        var all: [String: String?] = ["MCP-Protocol-Version": version, "Mcp-Method": method]
        if let name { all["Mcp-Name"] = name }
        return await post(port, body, headers: all.merging(headers) { _, new in new })
    }
    static func text(_ reply: String) throws -> (String, Bool) {
        let result = try #require(try json(reply)["result"] as? [String: Any])
        return (try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String), try #require(result["isError"] as? Bool))
    }

    @Test func bothHandshakesListTheSameReadOnlyTools() async throws {
        let host = Host(), server = try host.start(), port = server.port
        defer { server.stop() }
        let hello = try Self.json(await Self.post(port, Self.legacy("initialize", #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"fixture","version":"1"}}"#)))
        let first = try #require(hello["result"] as? [String: Any])
        #expect(first["protocolVersion"] as? String == "2025-06-18" && hello["id"] as? Int == 7)
        let ready = await Self.post(port, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, headers: ["MCP-Protocol-Version": "2025-06-18"])
        #expect(Self.status(ready) == 202 && ready.hasSuffix("\r\n\r\n"))
        #expect(try Self.json(await Self.post(port, Self.legacy("ping")))["result"] != nil)
        let old = try Self.json(await Self.post(port, Self.legacy("tools/list"), headers: ["MCP-Protocol-Version": "2025-06-18"]))["result"] as? [String: Any]
        let discovered = try Self.json(await Self.modern(port, "server/discover"))["result"] as? [String: Any]
        #expect(discovered?["supportedVersions"] as? [String] == ["2026-07-28"] && discovered?["resultType"] as? String == "complete" && discovered?["cacheScope"] as? String == "private")
        let new = try Self.json(await Self.modern(port, "tools/list"))["result"] as? [String: Any]
        let tools = try #require(new?["tools"] as? [[String: Any]])
        #expect(tools.map { $0["name"] as? String } == ["overview", "totals", "compare", "find_merchants", "largest", "recurring_charges"])
        #expect((old?["tools"] as? [[String: Any]])?.count == tools.count && old?["resultType"] == nil && new?["ttlMs"] as? Int == 0)
        #expect(tools.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true })
        #expect(host.logged.withLock { $0.isEmpty })
    }

    @Test func repliesAreLoggedAsSentAndCarryNoNames() async throws {
        let host = Host(), server = try host.start(), port = server.port
        defer { server.stop() }
        let overview = try Self.text(await Self.modern(port, "tools/call", name: "overview"))
        #expect(!overview.1 && overview.0.contains("A1 (checking)") && overview.0.contains("C1"))
        let found = try Self.text(await Self.modern(port, "tools/call", name: "find_merchants", arguments: #"{"words":["Example"]}"#))
        #expect(found.0.contains("M1 (Dining)"))
        let total = try Self.text(await Self.post(port, Self.legacy("tools/call", #"{"name":"totals","arguments":{"from":"2026-11","to":"2026-11","merchants":["M1"]}}"#)))
        #expect(!total.1 && total.0.contains("≈1800") && total.0.contains("Only: M1"))
        let split = try Self.text(await Self.modern(port, "tools/call", name: "totals", arguments: #"{"from":"2026-11","to":"2026-11","breakdown":"merchant"}"#))
        let sent = [overview.0, found.0, total.0, split.0]
        #expect(host.logged.withLock { $0.map(\.sent) } == sent)
        let hidden = try Self.text(await Self.modern(port, "tools/call", name: "find_merchants", arguments: #"{"words":["Another","Place"]}"#))
        let missing = try Self.text(await Self.modern(port, "tools/call", name: "find_merchants", arguments: #"{"words":["Nowhere"]}"#))
        #expect(hidden.0 == missing.0 && !hidden.1, "A private merchant's reply differs from one that isn't there")
        #expect(host.logged.withLock { $0.last?.title } == "Searched for “Nowhere”")
        for text in sent { for secret in Self.secrets { #expect(!text.lowercased().contains(secret), "\(secret) in \(text)") } }
    }

    @Test func idsFromBeforeAChangeAreRefused() async throws {
        let host = Host(), server = try host.start(), port = server.port
        defer { server.stop() }
        let filter = #"{"from":"2026-11","to":"2026-11","merchants":["M1"]}"#
        #expect(try Self.text(await Self.modern(port, "tools/call", name: "totals", arguments: filter)).1)
        _ = await Self.modern(port, "tools/call", name: "find_merchants", arguments: #"{"words":["Example"]}"#)
        #expect(try !Self.text(await Self.modern(port, "tools/call", name: "totals", arguments: filter)).1)
        host.book.withLock { $0 = Host.makeBook(merchant: "NEW NAME") }
        let refused = try Self.text(await Self.modern(port, "tools/call", name: "totals", arguments: filter))
        #expect(refused.1 && refused.0.hasPrefix("Records changed."))
    }

    @Test func aWrongTokenHostOrOriginGetsNothing() async throws {
        let host = Host(), server = try host.start(), port = server.port
        defer { server.stop() }
        let call = Self.legacy("tools/call", #"{"name":"overview"}"#)
        let refusals: [(Int, [String: String?])] = [
            (401, ["Authorization": nil]), (401, ["Authorization": "Bearer wrong"]), (401, ["Authorization": "Bearer " + Self.token + "x"]), (401, ["Authorization": "Basic " + Self.token]),
            (403, ["Host": "evil.example:\(port)"]), (403, ["Host": "127.0.0.1"]), (403, ["Host": nil]), (403, ["Host": "127.0.0.1:\(port).evil.example"]),
            (403, ["Origin": "https://evil.example"]), (403, ["Origin": "null"]), (403, ["Origin": "http://localhost:3000"]),
            (411, ["Content-Length": nil]), (411, ["Transfer-Encoding": "chunked"]), (400, ["Content-Length": "-1"]), (415, ["Content-Type": "text/plain"]),
            (400, ["host": "127.0.0.1:\(port)"]), (400, ["X-Test": "tab\u{1}"])
        ]
        for (status, headers) in refusals {
            let reply = await Self.post(port, call, headers: headers)
            #expect(Self.status(reply) == status, "\(headers): \(reply)")
            #expect(!reply.contains("A1") && !reply.contains(Self.token) && !reply.contains("Access-Control"))
        }
        #expect(await Self.status(Self.post(port, call, headers: ["Host": "localhost:\(port)", "Origin": "http://localhost:\(port)"])) == 200)
        for line in ["GET /mcp HTTP/1.1", "DELETE /mcp HTTP/1.1", "OPTIONS /mcp HTTP/1.1"] { #expect(await Self.status(Self.post(port, "", line: line)) == 405) }
        #expect(await Self.status(Self.post(port, call, line: "POST /other HTTP/1.1")) == 404)
        #expect(await Self.status(Self.post(port, call, line: "POST http://evil.example/mcp HTTP/1.1")) == 400)
        #expect(host.logged.withLock { $0.count } == 1)
    }

    @Test func sizesAndRatesAreLimited() async throws {
        let host = Host(), server = try host.start(), port = server.port
        defer { server.stop() }
        #expect(await Self.status(Self.post(port, String(repeating: "a", count: 200_000))) == 413)
        #expect(await Self.status(Self.post(port, "{}", headers: ["X-Long": String(repeating: "a", count: 20_000)])) == 431)
        #expect(await Self.status(Self.post(port, "{}{}", headers: ["Content-Length": "2"])) == 400)
        for _ in 0..<ConnectorDesk.rate { _ = await Self.modern(port, "tools/call", name: "recurring_charges") }
        let refused = try Self.text(await Self.modern(port, "tools/call", name: "recurring_charges"))
        #expect(refused.1 && refused.0.contains("Too many"))
        #expect(host.logged.withLock { $0.count } == ConnectorDesk.rate)
    }

    @Test func malformedMessagesGetProtocolErrors() async throws {
        let host = Host(), server = try host.start(), port = server.port
        defer { server.stop() }
        func code(_ reply: String) throws -> Int? { (try Self.json(reply)["error"] as? [String: Any])?["code"] as? Int }
        for (body, expected) in [("{", -32700), ("[]", -32600), ("{}", -32600), (#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#, -32600), (#"{"jsonrpc":"2.0","id":true,"method":"ping"}"#, -32600)] {
            let reply = await Self.post(port, body)
            #expect(try code(reply) == expected && Self.status(reply) == 400, "\(body)")
        }
        #expect(try code(await Self.post(port, Self.legacy("resources/list"))) == -32601)
        let unknown = await Self.modern(port, "resources/list")
        #expect(try code(unknown) == -32601 && Self.status(unknown) == 404)
        let future = await Self.modern(port, "tools/list", version: "2027-01-01")
        #expect(try code(future) == -32022 && Self.status(future) == 400 && future.contains("2026-07-28"))
        for headers in [["MCP-Protocol-Version": "2025-11-25"], ["MCP-Protocol-Version": nil], ["Mcp-Method": "tools/call"], ["Mcp-Method": nil]] as [[String: String?]] {
            #expect(try code(await Self.modern(port, "tools/list", headers: headers)) == -32020, "\(headers)")
        }
        #expect(try code(await Self.modern(port, "tools/call", name: "overview", headers: ["Mcp-Name": "totals"])) == -32020)
        let encoded = "=?base64?" + Data("overview".utf8).base64EncodedString() + "?="
        #expect(try !Self.text(await Self.modern(port, "tools/call", name: "overview", headers: ["Mcp-Name": encoded])).1)
        #expect(try code(await Self.post(port, Self.legacy("tools/list"), headers: ["MCP-Protocol-Version": "2026-07-28"])) == -32602)
        for arguments in [#"{"from":"2026-11"}"#, #"{"from":"2026-11","to":"November"}"#, #"{"from":"2026-11","to":"2026-11","sql":"x"}"#, #"{"from":"2026-11","to":"2026-11","merchants":"M1"}"#, #"{"from":"2026-11","to":"2026-11","accounts":["A9"]}"#] {
            #expect(try Self.text(await Self.modern(port, "tools/call", name: "totals", arguments: arguments)).1, "\(arguments)")
        }
        #expect(try code(await Self.modern(port, "tools/call", name: "propose_change")) == -32602)
    }

    @Test func stoppingEndsAReplyInProgressAndFreesThePort() async throws {
        let host = Host(), server = try host.start(), port = server.port
        host.hold.withLock { $0 = true }
        async let waiting = Self.modern(port, "tools/call", name: "overview")
        async let idle = Self.raw(port, Data("POST /mcp HTTP/1.1\r\n".utf8))
        try await Task.sleep(for: .milliseconds(200))
        host.isLocked.withLock { $0 = true }
        server.stop()
        // The port is free at once, and the held request never gets an answer.
        let again = try host.start(port: port)
        host.hold.withLock { $0 = false }
        let replies = await (waiting, idle)
        #expect(replies.0.isEmpty && replies.1.isEmpty)
        #expect(host.logged.withLock { $0.isEmpty })
        #expect(throws: LedgerConnector.Failure.portInUse) { try host.start(port: port) }
        // While locked, even the right token gets nothing.
        #expect(await Self.modern(port, "tools/call", name: "overview").isEmpty)
        again.stop()
        #expect(await Self.modern(port, "tools/list") == "refused")
        server.stop()
    }

    @Test func tokensAreRandomAndHeaderSafe() throws {
        let tokens = try Set((0..<20).map { _ in try LedgerConnector.makeToken() })
        #expect(tokens.count == 20 && tokens.allSatisfy { $0.count == 43 && $0.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil })
        #expect(throws: LedgerConnector.Failure.unavailable) { try LedgerConnector(port: 0, token: "short", version: "1", source: .init(book: { throw CancellationError() }, report: { _ in })) }
    }
}
