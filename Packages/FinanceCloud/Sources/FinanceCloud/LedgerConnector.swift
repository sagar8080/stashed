import Darwin
import Foundation
import FinanceIntelligence
import Security
import Synchronization

/// Lets other apps on this Mac look figures up in the open workspace, read-only. It listens on
/// 127.0.0.1 alone, answers only requests that carry the workspace's token, and closes every
/// connection the moment it's stopped.
public final class LedgerConnector: Sendable {
    /// Where the figures come from and where each reply is recorded.
    public struct Source: Sendable {
        /// The records as they are now. A different book means ids handed out before no longer apply.
        let book: @Sendable () async throws -> AssistantBook
        /// False for words that name a merchant the person keeps private.
        let maySearch: @Sendable (String) async -> Bool
        /// Logs a reply before it is sent. Throwing keeps it from being sent.
        let report: @Sendable (AssistantStep) async throws -> Void

        public init(book: @escaping @Sendable () async throws -> AssistantBook,
                    maySearch: @escaping @Sendable (String) async -> Bool = { _ in true },
                    report: @escaping @Sendable (AssistantStep) async throws -> Void) {
            self.book = book
            self.maySearch = maySearch
            self.report = report
        }
    }

    public enum Failure: LocalizedError, Equatable {
        case portInUse, unavailable

        public var errorDescription: String? {
            switch self {
            case .portInUse: "Another app is using this connector’s port."
            case .unavailable: "The connector couldn’t start."
            }
        }
    }

    private struct State {
        var listener: Int32 = -1
        var isStopped = false
        var connections: [Int32: Task<Void, Never>] = [:]
    }

    static let maximumConnections = 8
    public let port: UInt16
    private let token: String
    private let desk: ConnectorDesk
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "com.stashed.connector", attributes: .concurrent)

    /// Starts listening. Port 0 lets the Mac choose a free one.
    public init(port wanted: UInt16, token: String, version: String, source: Source) throws {
        guard token.utf8.count >= 32 else { throw Failure.unavailable }
        self.token = token
        desk = ConnectorDesk(version: version, source: source)
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.unavailable }
        var enabled: Int32 = 1
        // Lets the same port open again right after a lock. A port another app is listening on stays taken.
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &enabled, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(fd, F_SETFL, O_NONBLOCK)
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = wanted.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        let result = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address -> Int32 in
                guard Darwin.bind(fd, address, length) == 0 else { return errno }
                return Darwin.getsockname(fd, address, &length) == 0 ? 0 : errno
            }
        }
        guard result == 0, address.sin_addr.s_addr == INADDR_LOOPBACK.bigEndian, address.sin_port != 0, Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw result == EADDRINUSE ? Failure.portInUse : Failure.unavailable
        }
        port = UInt16(bigEndian: address.sin_port)
        state.withLock { $0.listener = fd }
        queue.async { [weak self] in
            // Waits without holding the lock, and touches the socket only while it holds it.
            while true {
                var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                _ = Darwin.poll(&ready, 1, 500)
                guard let self, self.accept() else { return }
            }
        }
    }

    deinit { stop() }

    /// Closes the listener and every connection. Nothing is sent after this returns.
    public func stop() {
        let tasks = state.withLock { state -> [Task<Void, Never>] in
            guard !state.isStopped else { return [] }
            state.isStopped = true
            Darwin.close(state.listener)
            // Shutting down wakes a blocked read. Each connection is closed by whoever is reading it.
            for fd in state.connections.keys { _ = Darwin.shutdown(fd, SHUT_RDWR) }
            return Array(state.connections.values)
        }
        for task in tasks { task.cancel() }
    }

    /// 256 random bits, written so they can go in a header.
    public static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw Failure.unavailable }
        return Data(bytes).chatGPTBase64URL
    }

    // MARK: Connections

    /// Takes the connections that are waiting. False once the connector has stopped.
    private func accept() -> Bool {
        while true {
            let (fd, isStopped) = state.withLock { state in state.isStopped ? (-1, true) : (Darwin.accept(state.listener, nil, nil), false) }
            guard fd >= 0 else { return !isStopped }
            serve(fd)
        }
    }

    private func serve(_ fd: Int32) {
        var enabled: Int32 = 1
        var limit = timeval(tv_sec: 5, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, size) == 0, Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, size) == 0 else {
            Darwin.close(fd)
            return
        }
        _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Some systems pass the listener's setting on to each connection.
        _ = Darwin.fcntl(fd, F_SETFL, 0)
        let accepted = state.withLock { state -> Bool in
            guard !state.isStopped, state.connections.count < Self.maximumConnections else { return false }
            state.connections[fd] = Task.detached { [weak self] in
                await self?.handle(fd)
                self?.finish(fd) ?? { _ = Darwin.close(fd) }()
            }
            return true
        }
        if !accepted { Darwin.close(fd) }
    }

    private func finish(_ fd: Int32) {
        // Forgetting and closing together, so a stop can't shut down a number that has been reused.
        state.withLock { state in
            state.connections[fd] = nil
            Darwin.close(fd)
        }
    }

    private func handle(_ fd: Int32) async {
        do {
            let (request, start) = try await blocking { try self.readHead(fd) }
            try request.authorize(port: port, token: token)
            let body = try await blocking { try Self.readBody(fd, start: start, length: request.length) }
            let response = try await desk.respond(to: request, body: body)
            try Task.checkCancellation()
            await blocking { self.send(response, to: fd) }
        } catch let refusal as ConnectorRequest.Refusal {
            await blocking {
                self.send(.refused(refusal), to: fd)
                Self.drain(fd)
            }
        } catch is CancellationError {
            // Locked or changed workspace. Close without a word.
        } catch {
            await blocking { self.send(.refused(.init(status: 503, reason: "Unavailable")), to: fd) }
        }
    }

    private func blocking<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in queue.async { continuation.resume(with: Result(catching: work)) } }
    }

    private func blocking(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in queue.async { work(); continuation.resume() } }
    }

    private func readHead(_ fd: Int32) throws -> (ConnectorRequest, Data) {
        var data = Data()
        let deadline = ContinuousClock.now + .seconds(10), end = Data([13, 10, 13, 10])
        while true {
            if let range = data.range(of: end) { return (try ConnectorRequest(head: data[..<range.lowerBound]), Data(data[range.upperBound...])) }
            guard data.count <= ConnectorRequest.maximumHead else { throw ConnectorRequest.Refusal(status: 431, reason: "Headers too large") }
            data.append(try Self.receive(fd, limit: 4096, by: deadline))
        }
    }

    private static func readBody(_ fd: Int32, start: Data, length: Int) throws -> Data {
        var data = start
        let deadline = ContinuousClock.now + .seconds(10)
        while data.count < length { data.append(try receive(fd, limit: min(16_384, length - data.count), by: deadline)) }
        // One request for each connection. Anything after it is a second request hiding behind the first.
        guard data.count == length else { throw ConnectorRequest.Refusal(status: 400, reason: "Unexpected data") }
        return data
    }

    private static func receive(_ fd: Int32, limit: Int, by deadline: ContinuousClock.Instant) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: limit)
        while true {
            guard ContinuousClock.now < deadline else { throw ConnectorRequest.Refusal(status: 408, reason: "Too slow") }
            let size = Darwin.recv(fd, &buffer, limit, 0)
            if size > 0 { return Data(buffer.prefix(size)) }
            if size < 0, errno == EINTR { continue }
            if size < 0, errno == EAGAIN { throw ConnectorRequest.Refusal(status: 408, reason: "Too slow") }
            // The client hung up, or the connector stopped.
            throw CancellationError()
        }
    }

    private func send(_ response: ConnectorResponse, to fd: Int32) {
        let bytes = [UInt8](response.bytes)
        var sent = 0
        while sent < bytes.count {
            // Checked and sent under one lock, so a stop is never followed by another byte.
            let (size, problem) = state.withLock { state -> (Int, Int32) in
                guard !state.isStopped else { return (-1, ECANCELED) }
                let size = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
                return (size, errno)
            }
            if size > 0 { sent += size; continue }
            guard size < 0, problem == EAGAIN || problem == EINTR else { return }
            var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&ready, 1, 5000) > 0 else { return }
        }
    }

    /// Reads what a refused client is still sending, so it gets the refusal rather than a reset.
    private static func drain(_ fd: Int32) {
        _ = Darwin.shutdown(fd, SHUT_WR)
        var limit = timeval(tv_sec: 0, tv_usec: 200_000)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 16_384), total = 0
        let deadline = ContinuousClock.now + .seconds(1)
        while total < 1_048_576, ContinuousClock.now < deadline {
            let size = Darwin.recv(fd, &buffer, buffer.count, 0)
            guard size > 0 else { return }
            total += size
        }
    }
}
