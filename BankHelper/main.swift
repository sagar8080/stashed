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

/// The queue is process-wide, not just per XPC connection. A second client
/// cannot race credential creation or updates in a different BankSession.
private final class BankServiceEndpoint: NSObject, StashedBankProtocol, Sendable {
    private struct Client {
        var authenticated = false
        var session: BankSession?
    }

    private struct Job: Sendable {
        let client: UUID
        let session: BankSession
        let payload: Data
        let reply: @Sendable (Data) -> Void
    }

    private struct Queue {
        var clients: [UUID: Client] = [:]
        var jobs: [Job] = []
        var running: (client: UUID, task: Task<Void, Never>)?

        mutating func startNext() {
            guard running == nil, !jobs.isEmpty else { return }
            let job = jobs.removeFirst()
            let task = Task.detached {
                let data = Task.isCancelled ? Data() : await job.session.exchange(job.payload)
                job.reply(!Task.isCancelled && data.count <= BankWire.responseLimit ? data : Data())
                BankServiceEndpoint.completed()
            }
            running = (job.client, task)
        }
    }

    private static let queue = Mutex(Queue())
    private let id = UUID()

    override init() {
        super.init()
        Self.queue.withLock { $0.clients[id] = Client() }
    }

    private static func completed() {
        queue.withLock {
            $0.running = nil
            $0.startNext()
        }
    }

    func exchange(_ data: Data, reply: @escaping @Sendable (Data) -> Void) {
        let immediate: Data? = Self.queue.withLock { queue in
            guard var client = queue.clients[id] else { return Data() }
            if data.isEmpty {
                queue.clients[id]?.authenticated = true
                return BankWire.ready
            }
            guard client.authenticated, data.count <= BankWire.requestLimit, queue.jobs.count < 32 else { return Data() }
            // No session, secrets, or persistent state until the peer has sent
            // two messages authenticated by this connection's signing policy.
            let session = client.session ?? BankSession()
            client.session = session
            queue.clients[id] = client
            queue.jobs.append(Job(client: id, session: session, payload: data, reply: reply))
            queue.startNext()
            return nil
        }
        if let immediate { reply(immediate) }
    }

    func close() {
        let (cancelled, active) = Self.queue.withLock { queue -> ([Job], Task<Void, Never>?) in
            queue.clients.removeValue(forKey: id)?.session?.close()
            let discarded = queue.jobs.filter { $0.client == id }
            queue.jobs.removeAll { $0.client == id }
            return (discarded, queue.running?.client == id ? queue.running?.task : nil)
        }
        active?.cancel()
        for job in cancelled { job.reply(Data()) }
    }
}

private final class BankListener: NSObject, NSXPCListenerDelegate {
    private let requirement = BankWire.requirement(own: BankWire.service, peer: BankWire.app)

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard let requirement else { return false }
        // A bundled service listener cannot set a listener-level requirement.
        // Install it on every accepted connection before activating the peer.
        connection.setCodeSigningRequirement(requirement)
        let endpoint = BankServiceEndpoint()
        connection.exportedInterface = NSXPCInterface(with: StashedBankProtocol.self)
        connection.exportedObject = endpoint
        connection.interruptionHandler = { endpoint.close() }
        connection.invalidationHandler = { endpoint.close() }
        connection.activate()
        return true
    }
}

umask(0o077)
private let delegate = BankListener()
private let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
