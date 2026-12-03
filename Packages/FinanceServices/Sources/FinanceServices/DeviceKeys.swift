import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// An `LAContext` the owner has already authenticated, passed to background key work.
/// The context is used by one unlock at a time and is invalidated by its creator afterward.
public struct OwnerAuthentication: @unchecked Sendable {
    public let context: LAContext
    public init(_ context: LAContext) { self.context = context }
}

/// Seals the ledger key so that only this Mac, after owner authentication, can open it.
public protocol DeviceKeyProtector: Sendable {
    var protection: DeviceWrap.Protection { get }
    /// Sealing uses only public or locally stored material and never asks for authentication.
    func protect(_ databaseKey: Data, ledgerID: UUID) throws -> DeviceWrap
    /// Throws `KeyringError.recoveryRequired` when this Mac can't use the wrap,
    /// and the LocalAuthentication error when the owner didn't authenticate.
    func reveal(_ wrap: DeviceWrap, ledgerID: UUID, authentication: OwnerAuthentication) throws -> Data
    /// Removes any per-ledger secret this protector stored outside the keyring.
    func discard(_ wrap: DeviceWrap, ledgerID: UUID)
}

public enum DeviceKeys {
    /// The Secure Enclave where available. Virtual machines fall back to the login Keychain.
    public static func standard() -> any DeviceKeyProtector {
        SecureEnclave.isAvailable ? SecureEnclaveKeyProtector() : KeychainKeyProtector()
    }
}

/// A P-256 key-agreement key in the Secure Enclave guards the ledger key. Its use requires
/// Touch ID or the login password, and its representation is useless on any other Mac.
public struct SecureEnclaveKeyProtector: DeviceKeyProtector {
    public let protection = DeviceWrap.Protection.secureEnclave
    private let flags: SecAccessControlCreateFlags

    public init() { self.init(flags: [.privateKeyUsage, .userPresence]) }

    /// Tests may omit `.userPresence` so that they run without a prompt.
    init(flags: SecAccessControlCreateFlags) { self.flags = flags }

    public func protect(_ databaseKey: Data, ledgerID: UUID) throws -> DeviceWrap {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error) else {
            throw error.map { $0.takeRetainedValue() as Error } ?? KeyringError.randomUnavailable
        }
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey)
        let sealed = try KeyWrap.seal(databaseKey, with: KeyWrap.agreementKey(secret, ephemeralPublicKey: ephemeralPublic, ledgerID: ledgerID),
                                      purpose: "device", ledgerID: ledgerID)
        return DeviceWrap(protection: protection, privateKey: enclaveKey.dataRepresentation,
                          ephemeralPublicKey: ephemeralPublic, sealed: sealed)
    }

    public func reveal(_ wrap: DeviceWrap, ledgerID: UUID, authentication: OwnerAuthentication) throws -> Data {
        guard wrap.protection == protection, let representation = wrap.privateKey, let ephemeral = wrap.ephemeralPublicKey,
              let peer = try? P256.KeyAgreement.PublicKey(x963Representation: ephemeral) else { throw KeyringError.recoveryRequired }
        let secret: SharedSecret
        do {
            let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: representation,
                                                                           authenticationContext: authentication.context)
            secret = try enclaveKey.sharedSecretFromKeyAgreement(with: peer)
        } catch {
            // LocalAuthentication errors mean the owner didn't authenticate. Anything else means
            // this Secure Enclave can't use the key, for example after moving to another Mac.
            if (error as NSError).domain == LAErrorDomain { throw error }
            throw KeyringError.recoveryRequired
        }
        do {
            return try KeyWrap.open(wrap.sealed, with: KeyWrap.agreementKey(secret, ephemeralPublicKey: ephemeral, ledgerID: ledgerID),
                                    purpose: "device", ledgerID: ledgerID)
        } catch { throw KeyringError.recoveryRequired }
    }

    public func discard(_ wrap: DeviceWrap, ledgerID: UUID) {}
}

/// Fallback for Macs without a Secure Enclave. A random wrapping key lives in the login
/// Keychain, so the app's authentication check, not the hardware, gates access.
/// Each wrap names its own Keychain item, so replacing a wrap can't remove the new one.
public struct KeychainKeyProtector: DeviceKeyProtector {
    public let protection = DeviceWrap.Protection.keychain
    public init() {}

    public func protect(_ databaseKey: Data, ledgerID: UUID) throws -> DeviceWrap {
        let account = "device-wrap.v1." + UUID().uuidString
        let wrapping = try KeyMaterial.random(32)
        try KeychainVault.store(wrapping, account: account)
        let sealed = try KeyWrap.seal(databaseKey, with: SymmetricKey(data: wrapping), purpose: "device", ledgerID: ledgerID)
        return DeviceWrap(protection: protection, privateKey: Data(account.utf8), ephemeralPublicKey: nil, sealed: sealed)
    }

    public func reveal(_ wrap: DeviceWrap, ledgerID: UUID, authentication: OwnerAuthentication) throws -> Data {
        guard wrap.protection == protection, let account = Self.account(wrap),
              let wrapping = try KeychainVault.item(account) else { throw KeyringError.recoveryRequired }
        do { return try KeyWrap.open(wrap.sealed, with: SymmetricKey(data: wrapping), purpose: "device", ledgerID: ledgerID) }
        catch { throw KeyringError.recoveryRequired }
    }

    public func discard(_ wrap: DeviceWrap, ledgerID: UUID) {
        guard let account = Self.account(wrap) else { return }
        try? KeychainVault.deleteItem(account)
    }

    private static func account(_ wrap: DeviceWrap) -> String? {
        guard let data = wrap.privateKey, let name = String(data: data, encoding: .utf8),
              name.hasPrefix("device-wrap.v1."), name.utf8.count <= 64 else { return nil }
        return name
    }
}

#if DEBUG
/// A software stand-in for the Secure Enclave, for disposable test ledgers only. It ignores
/// authentication, and its key disappears with the process.
public final class TestingKeyProtector: DeviceKeyProtector, Sendable {
    public let protection = DeviceWrap.Protection.secureEnclave
    private let secret = SymmetricKey(size: .bits256)
    private let reveals: @Sendable () -> Void

    public init(onReveal: @escaping @Sendable () -> Void = {}) { reveals = onReveal }

    public func protect(_ databaseKey: Data, ledgerID: UUID) throws -> DeviceWrap {
        DeviceWrap(protection: protection, privateKey: nil, ephemeralPublicKey: nil,
                   sealed: try KeyWrap.seal(databaseKey, with: secret, purpose: "device", ledgerID: ledgerID))
    }

    public func reveal(_ wrap: DeviceWrap, ledgerID: UUID, authentication: OwnerAuthentication) throws -> Data {
        reveals()
        do { return try KeyWrap.open(wrap.sealed, with: secret, purpose: "device", ledgerID: ledgerID) }
        catch { throw KeyringError.recoveryRequired }
    }

    public func discard(_ wrap: DeviceWrap, ledgerID: UUID) {}
}
#endif
