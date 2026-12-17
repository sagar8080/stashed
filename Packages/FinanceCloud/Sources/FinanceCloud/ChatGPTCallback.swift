import Darwin
import Foundation

/// A single authorization attempt owns the listener. Bind before launching
/// the system browser, accept only IPv4 loopback and never log the request.
final class ChatGPTCallback {
    struct Grant: Sendable {
        let code: String
        let clientID: String
    }

    let port: UInt16
    private var descriptor: Int32

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ChatGPTSignInError.callback }
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, length) == 0 && Darwin.getsockname(fd, $0, &length) == 0
            }
        }
        guard bound, address.sin_addr.s_addr == INADDR_LOOPBACK.bigEndian, address.sin_port != 0,
              Darwin.fcntl(fd, F_SETFL, O_NONBLOCK) == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw ChatGPTSignInError.callback
        }
        descriptor = fd
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { close() }

    func close() {
        if descriptor >= 0 { Darwin.close(descriptor) }
        descriptor = -1
    }

    func wait(for attempt: ChatGPTAuthorization) async throws -> Grant {
        let deadline = ContinuousClock.now.advanced(by: .seconds(600))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let connection = Darwin.accept(descriptor, nil, nil)
            if connection < 0 {
                guard errno == EAGAIN || errno == EINTR else { throw ChatGPTSignInError.callback }
                try await Task.sleep(for: .milliseconds(150))
                continue
            }
            defer { Darwin.close(connection) }
            var enabled: Int32 = 1
            guard Darwin.fcntl(connection, F_SETFL, O_NONBLOCK) == 0,
                  Darwin.setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0
            else { throw ChatGPTSignInError.callback }
            do {
                if let head = try await readHead(connection), let grant = try Self.parse(head, attempt: attempt) {
                    respond(connection, accepted: true)
                    return grant
                }
                // Browser probes and callbacks for a different state cannot
                // consume the pending authorization or trigger a code exchange.
                respond(connection, accepted: false)
            } catch {
                respond(connection, accepted: false)
                throw error
            }
        }
        throw ChatGPTSignInError.timedOut
    }

    private func readHead(_ fd: Int32) async throws -> String? {
        var buffer = [UInt8](repeating: 0, count: 2048)
        var data = Data()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline && data.count < 16384 {
            try Task.checkCancellation()
            let size = Darwin.recv(fd, &buffer, buffer.count, 0)
            if size < 0 && (errno == EAGAIN || errno == EINTR) {
                try await Task.sleep(for: .milliseconds(20))
                continue
            }
            guard size > 0, size + data.count <= 16384 else { return nil }
            data.append(contentsOf: buffer.prefix(size))
            if let end = data.range(of: Data([13, 10, 13, 10])) {
                guard end.upperBound == data.endIndex else { return nil }
                return String(data: data.prefix(upTo: end.lowerBound), encoding: .ascii)
            }
        }
        return nil
    }

    static func parse(_ head: String, attempt: ChatGPTAuthorization) throws -> Grant? {
        let lines = head.components(separatedBy: "\r\n")
        guard let first = lines.first, let target = first.wholeMatch(of: /GET (\/auth\/callback\?[^ #\r\n]+) HTTP\/1\.[01]/),
              let base = URLComponents(string: attempt.redirect), let port = base.port else { return nil }
        var hosts = [String]()
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else { return nil }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            switch parts[0].lowercased() {
            case "host": hosts.append(value)
            case "transfer-encoding": return nil
            case "content-length": if value != "0" { return nil }
            default: break
            }
        }
        guard hosts == ["127.0.0.1:\(port)"] else { return nil }
        var values = [String: String]()
        let query = target.1.dropFirst("/auth/callback?".count)
        for field in query.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let name = parts[0].removingPercentEncoding,
                  let value = parts[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                  !name.isEmpty, values[name] == nil, value.rangeOfCharacter(from: .controlCharacters) == nil
            else { return nil }
            values[name] = value
        }
        guard let state = values["state"], ChatGPTIdentity.matches(state, attempt.state) else { return nil }
        if let issuer = values["iss"], issuer != "https://auth.openai.com" { throw ChatGPTSignInError.invalidResponse }
        if let error = values["error"] {
            if error == "access_denied" { throw ChatGPTSignInError.denied }
            if error == "invalid_client" { throw ChatGPTSignInError.invalidClient }
            throw ChatGPTSignInError.invalidResponse
        }
        guard let code = values["code"], (1...8192).contains(code.utf8.count),
              code.utf8.allSatisfy({ (33...126).contains($0) }),
              let clientID = values["client_id"] ?? attempt.registration?.clientID,
              ChatGPTAuthorization.isClientID(clientID),
              attempt.registration == nil || attempt.registration?.clientID == clientID
        else { throw ChatGPTSignInError.invalidResponse }
        return Grant(code: code, clientID: clientID)
    }

    private func respond(_ fd: Int32, accepted: Bool) {
        let status = accepted ? "200 OK" : "400 Bad Request"
        let text = accepted ? "Return to Stashed to finish signing in." : "Return to Stashed to check your sign-in."
        let response = [
            "HTTP/1.1 " + status, "Content-Type: text/plain; charset=utf-8", "Connection: close",
            "Cache-Control: no-store", "Referrer-Policy: no-referrer", "Content-Security-Policy: default-src 'none'",
            "Content-Length: \(text.utf8.count)", "", text
        ].joined(separator: "\r\n")
        _ = response.utf8CString.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count - 1, 0) }
    }
}
