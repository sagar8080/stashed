import Foundation
import Security
import Synchronization

@objc(StashedBankProtocol)
private protocol StashedBankProtocol {
    @objc(exchange:reply:)
    func exchange(_ data: Data, reply: @escaping @Sendable (Data) -> Void)
}

// Keep the wire constants and trust policy identical in both targets. An
// empty request is the transport handshake. It never reaches BankSession.
private enum BankWire {
    static let app = "com.stashed.personal"
    static let service = "com.stashed.personal.BankHelper"
    static let ready = Data([1])
    static let requestLimit = 8192
    static let responseLimit = 16 * 1024 * 1024 + 1024

    private static func signing(_ code: SecStaticCode) -> NSDictionary? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
            else { return nil }
        return info as NSDictionary?
    }

    private static func parse(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    static func requirement(own: String, peer: String) -> String? {
        var current: SecCode?
        var file: SecStaticCode?
        guard Bundle.main.bundleIdentifier == own,
              SecCodeCopySelf([], &current) == errSecSuccess, let current,
              SecCodeCopyStaticCode(current, [], &file) == errSecSuccess, let file,
              let info = signing(file), info[kSecCodeInfoIdentifier] as? String == own else { return nil }

        func identity(_ id: String) -> String {
            "identifier \"\(id)\" and info[CFBundleIdentifier] = \"\(id)\""
        }
        let policy: String
        if let team = info[kSecCodeInfoTeamIdentifier] as? String {
            guard team.utf8.count == 10, team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) })
                else { return nil }
            let signing = """
                anchor apple generic and certificate leaf[subject.OU] = "\(team)" and
                ((certificate 1[field.1.2.840.113635.100.6.2.1] exists and certificate leaf[field.1.2.840.113635.100.6.1.12] exists) or
                 (certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists))
                """
            guard let local = parse(identity(own) + " and " + signing),
                  SecCodeCheckValidity(current, [], local) == errSecSuccess else { return nil }
            policy = identity(peer) + " and " + signing
        } else {
            #if DEBUG
            // Only an ad-hoc Debug build can pin an ad-hoc peer. The binary is
            // selected from this bundle, never from a caller-supplied PID or URL.
            func adHocHash(_ info: NSDictionary) -> String? {
                guard let flags = info[kSecCodeInfoFlags] as? NSNumber,
                      flags.uint32Value & SecCodeSignatureFlags.adhoc.rawValue != 0,
                      let hash = info[kSecCodeInfoUnique] as? Data, hash.count == 20 else { return nil }
                return hash.map { String(format: "%02x", $0) }.joined()
            }
            let here = Bundle.main.bundleURL.resolvingSymlinksInPath()
            let host = own == app ? here : here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let helper = host.appendingPathComponent("Contents/XPCServices/StashedBankHelper.xpc", isDirectory: true)
            let other = own == app ? helper : host
            var binary: SecStaticCode?
            guard host.pathExtension == "app", helper.resolvingSymlinksInPath().path == helper.path,
                  (own == app || here.path == helper.path),
                  let selfHash = adHocHash(info),
                  let local = parse(identity(own) + " and cdhash H\"\(selfHash)\""),
                  SecCodeCheckValidity(current, [], local) == errSecSuccess,
                  SecStaticCodeCreateWithPath(other as CFURL, [], &binary) == errSecSuccess, let binary,
                  let peerInfo = signing(binary), let hash = adHocHash(peerInfo) else { return nil }
            policy = identity(peer) + " and cdhash H\"\(hash)\""
            guard let expected = parse(policy),
                  SecStaticCodeCheckValidity(binary, SecCSFlags(rawValue: kSecCSDoNotValidateResources), expected) == errSecSuccess
                else { return nil }
            #else
            return nil
            #endif
        }
        // NSXPCConnection raises an exception for malformed requirements.
        return parse(policy) == nil ? nil : policy
    }
}

/// One live channel per client keeps Sandbox state local to its connection.
/// Pending continuations are removed exactly once under the same lock as
/// invalidation. A timeout never retries a possibly committed bank operation.
nonisolated final class BankHelperClient: Sendable {
    private enum Failure: Error, LocalizedError {
        case untrusted, unavailable, timedOut, invalidMessage

        var errorDescription: String? {
            switch self {
            case .untrusted: "Stashed could not verify its bank helper. Reinstall the signed app."
            case .unavailable: "The bank helper disconnected. Check the account before trying again."
            case .timedOut: "The bank helper timed out. Check the account before trying again."
            case .invalidMessage: "The bank helper could not process the request."
            }
        }
    }

    private struct Call {
        var payload: Data?
        let result: CheckedContinuation<Data, any Error>
    }

    private struct State {
        var connection: NSXPCConnection?
        let generation = UUID()
        var pending: [UUID: Call] = [:]
    }

    private static let requirement = BankWire.requirement(own: BankWire.app, peer: BankWire.service)
    private let state = Mutex(State())

    init() {}
    deinit { invalidate() }

    func invalidate() {
        stop(CancellationError())
    }

    func exchange(_ data: Data) async throws -> Data {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= BankWire.requestLimit else { throw Failure.invalidMessage }
        let started = state.withLock { $0.generation }
        guard let requirement = Self.requirement else { throw Failure.untrusted }
        let id = UUID()
        let result: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { result in
                state.withLock { current in
                    guard !Task.isCancelled, current.generation == started else {
                        result.resume(throwing: CancellationError())
                        return
                    }
                    if current.connection == nil {
                        let generation = current.generation
                        let connection = NSXPCConnection(serviceName: BankWire.service)
                        connection.remoteObjectInterface = NSXPCInterface(with: StashedBankProtocol.self)
                        connection.setCodeSigningRequirement(requirement)
                        let dropped: @Sendable () -> Void = { [weak self] in
                            self?.stop(Failure.unavailable, generation: generation)
                        }
                        connection.invalidationHandler = dropped
                        connection.interruptionHandler = dropped
                        current.connection = connection
                        connection.activate()
                    }
                    current.pending[id] = Call(payload: data, result: result)
                    // XPC verifies received messages. Authenticate a harmless
                    // reply first, before releasing any caller payload.
                    send(Data(), id: id, state: &current)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 12) { [weak self] in
                    self?.stop(Failure.timedOut, id: id, handshakeOnly: true)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 120) { [weak self] in
                    self?.stop(Failure.timedOut, id: id)
                }
            }
        } onCancel: {
            self.stop(CancellationError(), id: id)
        }
        try Task.checkCancellation()
        return result
    }

    // Only called while holding state. NSXPC's asynchronous proxy delivers
    // replies and delivery errors on the connection's private serial queue.
    private func send(_ bytes: Data, id: UUID, state current: inout State) {
        guard let proxy = current.connection?.remoteObjectProxyWithErrorHandler({ [weak self] _ in
            self?.stop(Failure.unavailable, id: id)
        }) as? StashedBankProtocol else {
            current.pending.removeValue(forKey: id)?.result.resume(throwing: Failure.unavailable)
            return
        }
        proxy.exchange(bytes) { [weak self] response in
            self?.receive(response, id: id)
        }
    }

    private func receive(_ response: Data, id: UUID) {
        let invalid = state.withLock { current in
            guard let call = current.pending[id] else { return false }
            if let payload = call.payload {
                guard response == BankWire.ready else { return true }
                current.pending[id]?.payload = nil
                send(payload, id: id, state: &current)
            } else {
                guard !response.isEmpty, response.count <= BankWire.responseLimit else { return true }
                current.pending[id] = nil
                call.result.resume(returning: response)
            }
            return false
        }
        if invalid { stop(Failure.invalidMessage, id: id) }
    }

    private func stop(_ error: any Error, id: UUID? = nil, generation: UUID? = nil, handshakeOnly: Bool = false) {
        state.withLock { current in
            if let generation, current.generation != generation { return }
            if let id {
                guard let call = current.pending[id], !handshakeOnly || call.payload != nil else { return }
            }
            current.connection?.invalidate()
            for call in current.pending.values { call.result.resume(throwing: error) }
            current = State()
        }
    }
}
