import Foundation
import Security
import Synchronization

// Compare the two processes' security sessions without accessing a Keychain
// item. The probe exists only in the test fixture and never logs either ID.
private func loginSessionProbe() -> Data? {
    var session = SecuritySessionId()
    guard SessionGetInfo(callerSecuritySession, &session, nil) == errSecSuccess,
          session != noSecuritySession else { return nil }
    return withUnsafeBytes(of: session.bigEndian) { Data([5]) + Data($0) }
}

#if BANK_COUNTER
/// A separate counter per connection, with one guard shared by all clients.
/// Returns fixed data only, never echoes request contents.
final class BankSession: Sendable {
    private static let active = Mutex(false)
    private let count = Mutex(UInt8.zero)

    func close() {}

    func exchange(_ data: Data) async -> Data {
        if data.first == 5 { return data == loginSessionProbe() ? Data([1]) : Data([0]) }
        let overlapping = Self.active.withLock { value in
            defer { value = true }
            return value
        }
        guard !overlapping else { return Data([254]) }
        defer { Self.active.withLock { $0 = false } }
        try? await Task.sleep(for: .milliseconds(data.first == 2 ? 2500 : 30))
        if data.first == 3 { return Data(count: 16 * 1024 * 1024 + 1025) }
        if data.first == 4 { return Data() }
        return count.withLock { $0 &+= 1; return Data([$0]) }
    }
}
#else
@main
struct BankIPCChecks {
    private enum Failure: Error {
        case unexpectedReply, cancellationIgnored, invalidMessageAccepted, adHocReleaseAccepted
        case loginSessionMismatch
    }

    private static func expect(_ data: Data, _ count: UInt8) throws {
        guard data == Data([count]) else { throw Failure.unexpectedReply }
    }

    static func main() async {
        do {
            try await run()
        } catch Failure.loginSessionMismatch {
            print("Bank IPC could not verify a shared macOS login session.")
            exit(1)
        } catch {
            print("Bank IPC check failed.", error.localizedDescription)
            exit(1)
        }
    }

    private static func run() async throws {
        let client = BankHelperClient()
        defer { client.invalidate() }
        #if DEBUG
        guard let probe = loginSessionProbe(), try await client.exchange(probe) == Data([1]) else {
            throw Failure.loginSessionMismatch
        }
        try expect(await client.exchange(Data([1])), 1)
        try expect(await client.exchange(Data(count: 8192)), 2)
        let other = BankHelperClient()
        defer { other.invalidate() }
        async let left = client.exchange(Data([1]))
        async let right = other.exchange(Data([1]))
        try expect(await left, 3)
        try expect(await right, 1)

        client.invalidate()
        try expect(await client.exchange(Data([1])), 1)
        let pending = Task { try await other.exchange(Data([2])) }
        try await Task.sleep(for: .milliseconds(120))
        pending.cancel()
        do {
            _ = try await pending.value
            throw Failure.cancellationIgnored
        } catch is CancellationError {}
        try expect(await other.exchange(Data([1])), 1)

        for invalid in [Data(), Data(count: 8193), Data([3]), Data([4])] {
            do { _ = try await client.exchange(invalid) }
            catch { continue }
            throw Failure.invalidMessageAccepted
        }
        try expect(await client.exchange(Data([1])), 1)
        print("Bank IPC verified a shared macOS login session, isolated clients, serialization, cancellation, reconnect and size limits.")
        #else
        do { _ = try await client.exchange(Data([1])) }
        catch {
            print("Bank IPC Release policy rejected the ad-hoc host.")
            return
        }
        throw Failure.adHocReleaseAccepted
        #endif
    }
}
#endif
