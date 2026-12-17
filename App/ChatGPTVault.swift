import Darwin
import FinanceCloud
import FinanceServices
import Foundation
import Security

/// A short-lived bearer for one unlocked workspace. The renewable session
/// and its refresh token are never retained here or passed to a model.
nonisolated struct ChatGPTAccess: Sendable, CustomStringConvertible, CustomReflectable {
    let value: String
    let expiresAt: Date
    var description: String { "ChatGPTAccess" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}

@MainActor final class ChatGPTAccessCache {
    private struct Key: Equatable {
        let reference: UUID
        let registration: ChatGPTRegistration
        let workspace: UInt64
    }
    private var key: Key?
    private var access: ChatGPTAccess?
    private var pending: Task<ChatGPTAccess, Error>?
    private var generation = UUID()
    private let accessLimit: Duration

    init(accessLimit: Duration = .seconds(35)) {
        self.accessLimit = accessLimit
    }

    func clear() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        access = nil
        key = nil
    }

    /// Coalesce simultaneous requests, including a denial. A late Keychain
    /// callback must never repopulate a locked or switched workspace.
    func token(reference: UUID, registration: ChatGPTRegistration, workspace: UInt64,
               load: @escaping @Sendable (UUID, ChatGPTRegistration, ChatGPTAccess?) async throws -> ChatGPTAccess
                    = ChatGPTVault.accessToken) async throws -> String {
        try Task.checkCancellation()
        let requested = Key(reference: reference, registration: registration, workspace: workspace)
        if key != requested { clear(); key = requested }
        let started = generation
        let task: Task<ChatGPTAccess, Error>
        if let pending {
            task = pending
        } else {
            if let access, access.expiresAt.timeIntervalSinceNow <= 60 { self.access = nil }
            task = Task { [access, accessLimit] in
                // A synchronous Keychain call can outlive cancellation. Race its result
                // without making the UI or a task group wait for that call to return.
                let results = AsyncThrowingStream<ChatGPTAccess, Error> { stream in
                    let worker = Task.detached(priority: .userInitiated) {
                        do {
                            let value = try await load(reference, registration, access)
                            try Task.checkCancellation()
                            stream.yield(value)
                            stream.finish()
                        } catch { stream.finish(throwing: error) }
                    }
                    let timer = Task {
                        do { try await Task.sleep(for: accessLimit) } catch { return }
                        stream.finish(throwing: CloudMerchantError.keychain)
                    }
                    stream.onTermination = { _ in worker.cancel(); timer.cancel() }
                }
                for try await value in results { return value }
                throw CancellationError()
            }
            pending = task
        }
        let result = await task.result
        guard started == generation else { throw CancellationError() }
        if pending == task {
            pending = nil
            access = try? result.get()
        }
        try Task.checkCancellation()
        let grant = try result.get()
        guard grant.expiresAt > Date() else { clear(); throw ChatGPTSignInError.invalidResponse }
        return grant.value
    }
}

/// Stashed keeps just a random reference and the verified registration in its
/// workspace. The entire rotating session is one local login Keychain item.
nonisolated enum ChatGPTVault {
    /// Each completed browser sign-in needs a new reference. An old reference
    /// can never replace the credentials of another sign-in.
    @concurrent static func save(_ session: ChatGPTSession, reference: UUID) async throws {
        try Task.checkCancellation()
        guard session.canUsePlan else { throw ChatGPTSignInError.denied }
        guard matches(session, session.registration), session.expiresAt > Date() else {
            throw ChatGPTSignInError.invalidResponse
        }
        let lock = try await acquireLock()
        defer { close(lock) }
        try Task.checkCancellation()
        var item = query(reference)
        item[kSecValueData as String] = try encoded(session)
        guard SilentKeychain.add(item) == errSecSuccess else { throw ChatGPTSignInError.storage }
    }

    @concurrent static func accessToken(reference: UUID, registration: ChatGPTRegistration,
                                       cached: ChatGPTAccess?) async throws -> ChatGPTAccess {
        try Task.checkCancellation()
        let lock = try await acquireLock()
        defer { close(lock) }
        try Task.checkCancellation()
        if let cached, cached.expiresAt.timeIntervalSinceNow > 60 {
            // A second process may have signed out. References are unique to
            // a login. Check presence under the rotation lock without asking
            // Keychain for the password bytes again.
            var lookup = query(reference)
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            try checkRead(SilentKeychain.read(lookup, nil))
            try Task.checkCancellation()
            return cached
        }
        guard let current = try read(reference) else { throw ChatGPTSignInError.reauthenticate }
        guard matches(current, registration) else { throw ChatGPTSignInError.storage }
        guard current.canUsePlan else { throw ChatGPTSignInError.denied }
        try Task.checkCancellation()
        if current.expiresAt.timeIntervalSinceNow > 60 {
            return ChatGPTAccess(value: current.accessToken, expiresAt: current.expiresAt)
        }

        // A cancelled exchange may already have consumed the one-use refresh
        // token. Finish a started rotation and commit it before observing caller
        // cancellation. Another app process will then read the new item.
        let fresh: ChatGPTSession
        do {
            fresh = try await Task.detached(priority: .userInitiated) {
                try await current.refreshed()
            }.value
        } catch ChatGPTSignInError.reauthenticate {
            // Only a terminal refresh failure invalidates the stored session.
            // Never clear it on a network outage, service error or inference 401.
            let status = SilentKeychain.delete(query(reference))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ChatGPTSignInError.storage }
            throw ChatGPTSignInError.reauthenticate
        } catch {
            try Task.checkCancellation()
            throw (error as? ChatGPTSignInError) ?? .unavailable
        }
        guard matches(fresh, registration) else { throw ChatGPTSignInError.invalidResponse }
        do {
            let change = [kSecValueData as String: try encoded(fresh)]
            guard SilentKeychain.update(query(reference), change) == errSecSuccess else {
                throw ChatGPTSignInError.storage
            }
        } catch {
            // Never recreate a deleted credential or return a token whose
            // replacement refresh token could not be saved.
            if fresh.canRevoke { try? await fresh.revoke() }
            throw ChatGPTSignInError.storage
        }
        try Task.checkCancellation()
        guard fresh.canUsePlan else { throw ChatGPTSignInError.denied }
        guard fresh.expiresAt > Date() else { throw ChatGPTSignInError.invalidResponse }
        return ChatGPTAccess(value: fresh.accessToken, expiresAt: fresh.expiresAt)
    }

    /// Once requested, local removal must complete even if the view disappears.
    /// A failed or cancelled remote request never restores the local session.
    @concurrent static func signOut(reference: UUID, registration: ChatGPTRegistration) async throws -> Bool {
        let session = try await Task.detached(priority: .userInitiated) { () async throws -> ChatGPTSession? in
            let lock = try await acquireLock()
            defer { close(lock) }
            guard let session = try read(reference) else { return nil }
            guard matches(session, registration) else { throw ChatGPTSignInError.storage }
            let status = SilentKeychain.delete(query(reference))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ChatGPTSignInError.storage }
            return session
        }.value
        guard let session, session.canRevoke else { return false }
        do {
            // ChatGPTAuthClient already retries transient failures with backoff.
            try await session.revoke()
            return true
        } catch { return false }
    }

    /// Email is mutable and isn't a credential. Pending registrations have no
    /// subject and cannot authorize even a correctly guessed item reference.
    private static func matches(_ session: ChatGPTSession, _ registration: ChatGPTRegistration) -> Bool {
        !session.subject.isEmpty && session.subject == registration.subject &&
            !session.clientID.isEmpty && session.clientID == registration.clientID &&
            session.expiresAt.timeIntervalSinceReferenceDate.isFinite &&
            (1...32_768).contains(session.accessToken.utf8.count) &&
            session.accessToken.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func query(_ reference: UUID) -> [String: Any] {
        // Like KeychainVault, use the app's existing login Keychain and its
        // native ACLs. No sync, shared access group, email or token attributes.
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.stashed.personal.chatgpt.v1",
         kSecAttrAccount as String: reference.uuidString]
    }

    /// On explicit reconnect, retire only the superseded local reference.
    /// A denied delete must not invalidate the newly verified browser session.
    @concurrent static func retire(_ reference: UUID) async -> Bool {
        guard let lock = try? await acquireLock() else { return false }
        defer { close(lock) }
        let status = SilentKeychain.delete(query(reference))
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func checkRead(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecItemNotFound: throw ChatGPTSignInError.reauthenticate
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecInteractionRequired:
            throw CloudMerchantError.keychain
        default: throw ChatGPTSignInError.storage
        }
    }

    private static func read(_ reference: UUID) throws -> ChatGPTSession? {
        var request = query(reference)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SilentKeychain.read(request, &result)
        if status == errSecItemNotFound { return nil }
        try checkRead(status)
        guard let data = result as? Data, data.count <= 512 * 1024,
              let session = try? JSONDecoder().decode(ChatGPTSession.self, from: data) else {
            throw ChatGPTSignInError.storage
        }
        return session
    }

    private static func encoded(_ session: ChatGPTSession) throws -> Data {
        guard let data = try? JSONEncoder().encode(session), data.count <= 512 * 1024 else {
            throw ChatGPTSignInError.storage
        }
        return data
    }

    /// The empty directory is a stable lock inode shared by app processes.
    /// It contains no secrets or account identifiers. Never unlink it while a
    /// second process could already have opened the same inode.
    private static func acquireLock() async throws -> Int32 {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true) else {
            throw ChatGPTSignInError.storage
        }
        let folder = support.appendingPathComponent("Stashed Session Lock", isDirectory: true)
        guard mkdir(folder.path, 0o700) == 0 || errno == EEXIST else { throw ChatGPTSignInError.storage }
        let fd = Darwin.open(folder.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ChatGPTSignInError.storage }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR else { throw ChatGPTSignInError.storage }
            let deadline = ContinuousClock.now.advanced(by: .seconds(65))
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard (errno == EWOULDBLOCK || errno == EINTR), ContinuousClock.now < deadline else {
                    throw ChatGPTSignInError.storage
                }
                try await Task.sleep(for: .milliseconds(75))
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }
}
