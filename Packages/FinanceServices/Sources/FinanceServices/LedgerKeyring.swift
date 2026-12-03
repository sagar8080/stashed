import CryptoKit
import Darwin
import Foundation

/// The non-secret envelope beside an encrypted ledger. It holds the ledger's 256-bit
/// database key twice, each copy sealed with AES-GCM:
/// - `device` opens only on this Mac, through its Secure Enclave and the owner's authentication.
/// - `recovery` opens with the person's recovery key on any Mac.
/// A backup carries only the recovery copy.
public struct LedgerKeyring: Codable, Sendable, Equatable {
    static let formatName = "stashed.keyring"
    static let currentVersion = 1

    public var format = Self.formatName
    public var version = Self.currentVersion
    public let ledgerID: UUID
    public var device: DeviceWrap?
    public var recovery: SealedKey
    /// False until the person confirms that they stored the recovery key.
    public var recoveryConfirmed: Bool
    /// Set only in a backup's copy of the keyring.
    public var exportedAt: Date?

    init(ledgerID: UUID, device: DeviceWrap?, recovery: SealedKey, recoveryConfirmed: Bool) {
        self.ledgerID = ledgerID
        self.device = device
        self.recovery = recovery
        self.recoveryConfirmed = recoveryConfirmed
    }

    func validated() throws -> Self {
        guard format == Self.formatName, version == Self.currentVersion else { throw KeyringError.unsupportedKeyring }
        return self
    }
}

/// AES-GCM nonce, ciphertext and tag.
public struct SealedKey: Codable, Sendable, Equatable {
    public let combined: Data
}

public struct DeviceWrap: Codable, Sendable, Equatable {
    public enum Protection: String, Codable, Sendable {
        /// A Secure Enclave key that requires the owner's Touch ID or login password.
        case secureEnclave
        /// A wrapping key in the login Keychain, for Macs without a Secure Enclave such as virtual machines.
        case keychain
    }

    public let protection: Protection
    /// For the Secure Enclave, the key's device-bound representation, which only this Mac can use.
    /// For the Keychain fallback, the name of the item that holds the wrapping key.
    public let privateKey: Data?
    public let ephemeralPublicKey: Data?
    public let sealed: SealedKey
}

public enum KeyringError: LocalizedError, Equatable, Sendable {
    case invalidRecoveryKey
    case mistypedRecoveryKey
    case wrongRecoveryKey
    case recoveryRequired
    case missingLedgerKey
    case unsupportedKeyring
    case unsafeFile
    case invalidBackup
    case randomUnavailable
    case authenticationRequired

    public var errorDescription: String? {
        switch self {
        case .invalidRecoveryKey: "Enter the 56-character recovery key, including every group."
        case .mistypedRecoveryKey: "This recovery key contains a typing mistake. Check each group and try again."
        case .wrongRecoveryKey: "This recovery key doesn’t open this ledger."
        case .recoveryRequired: "This Mac can’t open the ledger with its own key. Enter your recovery key to continue."
        case .missingLedgerKey: "The ledger’s key wasn’t found on this Mac. Restore a backup with its recovery key."
        case .unsupportedKeyring: "The ledger key file was created by a newer version of Stashed."
        case .unsafeFile: "The ledger key file must be a regular file owned by this user."
        case .invalidBackup: "This isn’t a readable Stashed backup."
        case .randomUnavailable: "Stashed couldn’t generate a secure key."
        case .authenticationRequired: "Authenticate with Touch ID or your Mac password to continue."
        }
    }
}

/// Key derivation and sealing. Every sealed key is bound to its purpose and ledger.
enum KeyWrap {
    static func seal(_ secret: Data, with key: SymmetricKey, purpose: String, ledgerID: UUID) throws -> SealedKey {
        let box = try AES.GCM.seal(secret, using: key, authenticating: binding(purpose, ledgerID))
        guard let combined = box.combined else { throw KeyringError.randomUnavailable }
        return SealedKey(combined: combined)
    }

    static func open(_ sealed: SealedKey, with key: SymmetricKey, purpose: String, ledgerID: UUID) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: sealed.combined)
        let secret = try AES.GCM.open(box, using: key, authenticating: binding(purpose, ledgerID))
        guard secret.count == RecoveryKey.byteCount else { throw KeyringError.unsupportedKeyring }
        return secret
    }

    static func recoveryKey(_ recovery: RecoveryKey, ledgerID: UUID) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: recovery.bytes), salt: binding("salt", ledgerID),
                               info: Data("stashed.keyring.v1.recovery".utf8), outputByteCount: 32)
    }

    static func agreementKey(_ secret: SharedSecret, ephemeralPublicKey: Data, ledgerID: UUID) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeralPublicKey + binding("salt", ledgerID),
                                       sharedInfo: Data("stashed.keyring.v1.device".utf8), outputByteCount: 32)
    }

    static func sealRecovery(_ databaseKey: Data, recovery: RecoveryKey, ledgerID: UUID) throws -> SealedKey {
        try seal(databaseKey, with: recoveryKey(recovery, ledgerID: ledgerID), purpose: "recovery", ledgerID: ledgerID)
    }

    static func openRecovery(_ keyring: LedgerKeyring, recovery: RecoveryKey) throws -> Data {
        do {
            return try open(keyring.recovery, with: recoveryKey(recovery, ledgerID: keyring.ledgerID),
                            purpose: "recovery", ledgerID: keyring.ledgerID)
        } catch { throw KeyringError.wrongRecoveryKey }
    }

    private static func binding(_ purpose: String, _ ledgerID: UUID) -> Data {
        Data("stashed.keyring.v1|\(purpose)|\(ledgerID.uuidString)".utf8)
    }
}

/// Reads and writes the keyring as a private, regular file. Replacement is atomic.
enum KeyringFile {
    private static let sizeLimit = 64 * 1024

    static func read(_ url: URL) throws -> LedgerKeyring? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_size <= sizeLimit else { throw KeyringError.unsafeFile }
        let data = try Data(contentsOf: url, options: .uncached)
        do { return try JSONDecoder().decode(LedgerKeyring.self, from: data).validated() }
        catch let error as KeyringError { throw error }
        catch { throw KeyringError.unsupportedKeyring }
    }

    /// Returns false if another process created the keyring first.
    static func create(_ keyring: LedgerKeyring, at url: URL) throws -> Bool {
        let temporary = try stage(keyring, beside: url)
        defer { _ = unlink(temporary.path) }
        if renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return false
        }
        return true
    }

    static func replace(_ keyring: LedgerKeyring, at url: URL) throws {
        let temporary = try stage(keyring, beside: url)
        defer { _ = unlink(temporary.path) }
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func encode(_ keyring: LedgerKeyring) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(keyring)
    }

    private static func stage(_ keyring: LedgerKeyring, beside url: URL) throws -> URL {
        let data = try encode(keyring)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".stashed-keyring-" + UUID().uuidString)
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var written = 0
        let result: Int32 = data.withUnsafeBytes { buffer in
            while written < buffer.count {
                let count = write(fd, buffer.baseAddress! + written, buffer.count - written)
                if count < 0 { if errno == EINTR { continue }; return -1 }
                written += count
            }
            return fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 ? 0 : -1
        }
        let failure = errno
        close(fd)
        guard result == 0 else {
            _ = unlink(temporary.path)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return temporary
    }
}
