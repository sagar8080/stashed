import Foundation
import Synchronization

/// One session per authenticated IPC connection. The listener serializes
/// requests, including the upstream call and its durable checkpoints.
final class BankSession: Sendable {
    private struct State {
        var preview: (UUID, BankPreviewStore)?
        var readKey: BankVault.ReadKey?
        var closed = false
    }

    private let state = Mutex(State())
    private let engine: BankEngine
    private let openVault: @Sendable (UUID) throws -> BankVault

    init(sender: any BankSender = BankHTTPS(),
         openVault: @escaping @Sendable (UUID) throws -> BankVault = BankVault.production) {
        engine = BankEngine(sender: sender)
        self.openVault = openVault
    }

    func close() {
        state.withLock { $0 = State(closed: true) }
    }

    /// Take the last read key before decoding. Every failure, preview, profile
    /// change or edit drops it. Only a successful read can put one back.
    private func store(for request: BankRequest, reusing previous: BankVault.ReadKey?) throws -> any BankStore {
        if request.environment == "sandbox" {
            return try state.withLock { current -> BankPreviewStore in
                guard !current.closed else { throw BankFailure("BAD_REQUEST") }
                if let existing = current.preview, existing.0 == request.profile { return existing.1 }
                guard request.action == .start && request.secret != nil else { throw BankFailure("PREVIEW_EXPIRED") }
                let memory = BankPreviewStore()
                current.preview = (request.profile, memory)
                return memory
            }
        }
        let vault: BankVault
        do { vault = try openVault(request.profile) }
        catch let error as BankFailure { throw error }
        catch { throw BankFailure("VAULT") }
        guard vault.profile == request.profile else { throw BankFailure("VAULT") }
        switch request.action {
        case .accounts, .sync, .status, .trialRefresh:
            let manual = request.action == .status && request.interaction == "manualSync"
            return BankVault.Reader(vault, reusing: previous, manualSync: manual)
        case .start, .finish, .forget, .remove, .rotate: return vault
        }
    }

    func exchange(_ data: Data) async -> Data {
        do {
            let previous = try state.withLock { current -> BankVault.ReadKey? in
                guard !current.closed else { throw BankFailure("BAD_REQUEST") }
                defer { current.readKey = nil }
                return current.readKey
            }
            try Task.checkCancellation()
            let request = try BankRequest.decode(data)
            let store = try store(for: request, reusing: previous)
            try Task.checkCancellation()
            let reply = try await engine.run(request, store: store)
            try Task.checkCancellation()
            guard reply.count <= 16 * 1024 * 1024 else { throw BankFailure("UPSTREAM_ERROR") }
            let verified = (store as? BankVault.Reader)?.takeKey()
            try state.withLock { current in
                guard !current.closed else { throw BankFailure("BAD_REQUEST") }
                current.readKey = verified
            }
            return reply
        } catch let error as BankFailure {
            // Never return a Plaid response body, OS error text or credential.
            return Self.failure(error.code)
        } catch { return Self.failure("UPSTREAM_ERROR") }
    }

    private static func failure(_ code: String) -> Data {
        let allowed: Set<String> = [
            "BAD_REQUEST", "KEYCHAIN", "VAULT", "PREVIEW_EXPIRED", "CREDENTIALS_REQUIRED", "CLIENT_MISMATCH",
            "KEYCHAIN_INTERACTION", "KEYCHAIN_CANCELLED", "KEYCHAIN_DENIED", "KEYCHAIN_SIGNING",
            "KEYCHAIN_UNAVAILABLE", "KEYCHAIN_CONFLICT", "KEYCHAIN_INVALID", "KEYCHAIN_MISSING",
            "EXCHANGE_UNCERTAIN", "DUPLICATE_ITEM", "LINK_LIMIT", "LINK_NOT_FOUND", "LINK_NOT_READY", "UPSTREAM_ERROR",
            "CONNECTION_FAILED", "ENVIRONMENT_MISMATCH", "INVALID_API_KEYS", "INVALID_CLIENT_ID", "INVALID_SECRET",
            "INVALID_LINK_TOKEN", "INVALID_PUBLIC_TOKEN", "ITEM_NOT_FOUND", "NO_ACCOUNTS", "INVALID_ACCESS_TOKEN",
            "ITEM_LOGIN_REQUIRED", "USER_PERMISSION_REVOKED", "PRODUCT_NOT_READY", "RATE_LIMIT_EXCEEDED",
            "TEMPORARY_BANK_ERROR", "INSTITUTION_DOWN", "INSTITUTION_NOT_RESPONDING",
            "PRODUCTS_NOT_SUPPORTED", "PRODUCT_NOT_ENABLED", "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"
        ]
        return (try? JSONEncoder().encode(["error": allowed.contains(code) ? code : "UPSTREAM_ERROR"])) ?? Data()
    }
}
