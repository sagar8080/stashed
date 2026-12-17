import CryptoKit
import Foundation
import Security
import LocalAuthentication
import Synchronization

/// The production vault belongs to the bank service's sandbox. The key is
/// random per profile and never supplied by the main application.
protocol BankKeys: Sendable {
    func get(_ profile: UUID, manualSync: Bool) throws -> SymmetricKey?
    func create(_ profile: UUID) throws -> SymmetricKey
    func delete(_ profile: UUID) throws
}

struct BankKeychain: BankKeys {
    // Report only a recovery category across XPC. OS messages can include
    // details about the Keychain item and the current login.
    static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecInteractionNotAllowed, errSecInteractionRequired:
            throw BankFailure("KEYCHAIN_INTERACTION")
        case errSecUserCanceled: throw BankFailure("KEYCHAIN_CANCELLED")
        case errSecAuthFailed: throw BankFailure("KEYCHAIN_DENIED")
        case errSecMissingEntitlement: throw BankFailure("KEYCHAIN_SIGNING")
        case errSecNotAvailable, errSecNoDefaultKeychain, errSecNoSuchKeychain, errSecInvalidKeychain:
            throw BankFailure("KEYCHAIN_UNAVAILABLE")
        case errSecDuplicateItem: throw BankFailure("KEYCHAIN_CONFLICT")
        default: throw BankFailure("KEYCHAIN")
        }
    }

    private func query(_ profile: UUID) -> [String: Any] {
        // A login Keychain item with the helper's default access control.
        // No access group, synchronization, or secret in the label or account.
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.stashed.personal.BankHelper.vault.v1",
         kSecAttrAccount as String: profile.uuidString]
    }

    // The helper is a separate process. Serialize even unrelated XPC clients
    // while suppressing login-keychain UI. Only an explicit sync may read interactively.
    private static let gate = NSLock()
    static func perform(_ query: [String: Any], manualSync: Bool = false, _ operation: (CFDictionary) -> OSStatus) throws -> OSStatus {
        gate.lock()
        defer { gate.unlock() }
        // Let macOS handle the login Keychain password if required. Never
        // override an existing OS restriction or request a password ourselves.
        if manualSync { return operation(query as CFDictionary) }
        var previous = DarwinBoolean(false)
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            throw BankFailure("KEYCHAIN_INTERACTION")
        }
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }
        var request = query
        request[kSecUseAuthenticationContext as String] = context
        return operation(request as CFDictionary)
    }

    func get(_ profile: UUID, manualSync: Bool = false) throws -> SymmetricKey? {
        var query = query(profile)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = try Self.perform(query, manualSync: manualSync) { SecItemCopyMatching($0, &result) }
        if status == errSecItemNotFound { return nil }
        try Self.check(status)
        guard var data = result as? Data else { throw BankFailure("KEYCHAIN_INVALID") }
        result = nil
        defer { data.resetBytes(in: 0..<data.count) }
        guard data.count == 32 else { throw BankFailure("KEYCHAIN_INVALID") }
        return SymmetricKey(data: data)
    }

    func create(_ profile: UUID) throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        var attributes = query(profile)
        attributes[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        // Creation must never overwrite an existing vault key.
        try Self.check(Self.perform(attributes) { SecItemAdd($0, nil) })
        return key
    }

    func delete(_ profile: UUID) throws {
        let status = try Self.perform(query(profile)) { SecItemDelete($0) }
        if status != errSecItemNotFound { try Self.check(status) }
    }
}

// BankSession opens a new vault for each request. A write can reuse its own
// authenticated key across checkpoints, particularly after a single-use exchange.
final class BankVault: BankStore {
    /// Only an authenticated read of this exact sealed file can issue a read
    /// key. It carries no decoded state and cannot authorize a write.
    struct ReadKey: Sendable {
        fileprivate let profile: UUID
        fileprivate let fileID: UInt64
        fileprivate let digest: SHA256.Digest
        fileprivate let key: SymmetricKey
    }

    final class Reader: BankStore {
        private let vault: BankVault
        private let access: Mutex<ReadKey?>

        private let manualSync: Mutex<Bool>

        init(_ vault: BankVault, reusing previous: ReadKey?, manualSync: Bool = false) {
            self.manualSync = Mutex(manualSync)
            self.vault = vault
            access = Mutex(previous?.profile == vault.profile ? previous : nil)
        }

        func takeKey() -> ReadKey? {
            access.withLock { value in
                defer { value = nil }
                return value
            }
        }

        func load() throws -> BankState? {
            let manual = manualSync.withLock { value in defer { value = false }; return value }
            guard let (state, verified) = try vault.open(reusing: takeKey(), manualSync: manual) else { return nil }
            try Task.checkCancellation()
            access.withLock { $0 = verified }
            return state
        }

        func save(_ state: BankState?) throws { throw BankFailure("BAD_REQUEST") }
    }

    private let requestKey = Mutex<SymmetricKey?>(nil)
    let profile: UUID
    let folder: URL
    let keys: any BankKeys
    private var file: URL { folder.appendingPathComponent(profile.uuidString + ".sealed") }
    private var scope: Data { Data(("Stashed.Bank.v1.production." + profile.uuidString).utf8) }

    init(profile: UUID, folder: URL, keys: any BankKeys) throws {
        self.profile = profile
        self.folder = folder
        self.keys = keys
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attributes = try fm.attributesOfItem(atPath: folder.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              attributes[.ownerAccountID] as? UInt32 == getuid(),
              let mode = attributes[.posixPermissions] as? Int, mode & 0o077 == 0 else { throw BankFailure("VAULT") }
    }

    static func production(_ profile: UUID) throws -> Self {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = root.appendingPathComponent("StashedBank", isDirectory: true)
        let store = try Self(profile: profile, folder: folder, keys: BankKeychain())
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return store
    }

    func load() throws -> BankState? {
        requestKey.withLock { $0 = nil }
        guard let (state, verified) = try open(reusing: nil) else { return nil }
        requestKey.withLock { $0 = verified.key }
        return state
    }

    private func sealedFile() throws -> (bytes: Data, id: UInt64) {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let id = attributes[.systemFileNumber] as? UInt64,
              let size = attributes[.size] as? Int, size <= 4_194_304 else { throw BankFailure("VAULT") }
        let sealed = try Data(contentsOf: file)
        guard sealed.count == size else { throw BankFailure("VAULT") }
        return (sealed, id)
    }

    private func open(reusing previous: ReadKey?, manualSync: Bool = false) throws -> (BankState, ReadKey)? {
        do {
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let sealed = try sealedFile()
            let digest = SHA256.hash(data: sealed.bytes)
            let key: SymmetricKey
            if let previous, previous.profile == profile, previous.fileID == sealed.id, previous.digest == digest {
                key = previous.key
            } else {
                guard let current = try keys.get(profile, manualSync: manualSync) else { throw BankFailure("KEYCHAIN_MISSING") }
                // A concurrent change must invalidate this read.
                guard try sealedFile() == sealed else { throw BankFailure("VAULT") }
                key = current
            }
            let box = try AES.GCM.SealedBox(combined: sealed.bytes)
            var data = try AES.GCM.open(box, using: key, authenticating: scope)
            defer { data.resetBytes(in: 0..<data.count) }
            let state = try JSONDecoder().decode(BankState.self, from: data)
            return (state, ReadKey(profile: profile, fileID: sealed.id, digest: digest, key: key))
        } catch let error as BankFailure { throw error }
        catch { throw BankFailure("VAULT") }
    }

    func save(_ state: BankState?) throws {
        do {
            guard let state else {
                // The engine only removes the vault after the last link is gone.
                requestKey.withLock { $0 = nil }
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                try keys.delete(profile)
                return
            }
            let key: SymmetricKey
            if let authenticated = requestKey.withLock({ $0 }) {
                key = authenticated
            } else if let existing = try keys.get(profile, manualSync: false) {
                key = existing
            } else {
                guard !FileManager.default.fileExists(atPath: file.path) else { throw BankFailure("KEYCHAIN_MISSING") }
                let created = try keys.create(profile)
                // A successful add alone does not prove that the helper can
                // reopen the item. Verify before saving state or returning Link.
                guard let verified = try keys.get(profile, manualSync: false), verified == created else { throw BankFailure("KEYCHAIN_INVALID") }
                key = verified
            }
            var bytes = try JSONEncoder().encode(state)
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            guard let sealed = try AES.GCM.seal(bytes, using: key, authenticating: scope).combined,
                  sealed.count <= 4_194_304 else { throw BankFailure("VAULT") }
            try sealed.write(to: file, options: .atomic)
        } catch let error as BankFailure { throw error }
        catch { throw BankFailure("VAULT") }
    }
}

/// Sandbox has no reference to the Keychain or the production filesystem.
/// It is released together with the authenticated IPC session.
final class BankPreviewStore: BankStore {
    private let state = Mutex<BankState?>(nil)
    func load() throws -> BankState? { state.withLock { $0 } }
    func save(_ value: BankState?) throws { state.withLock { $0 = value } }
}
