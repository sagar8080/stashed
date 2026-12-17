import Foundation
import Security

/// Nonsynchronizing generic-password items in the login Keychain: the SimpleFIN access URL,
/// the pre-keyring ledger key, and wrapping keys on Macs without a Secure Enclave.
public enum KeychainVault {
    private static let service = "com.stashed.finance.credentials"
    private static let databaseAccount = "ledger-key.v1"
    private static let simpleFINAccount = "simplefin-access-url.v1"

    /// The ledger key stored by releases before the keyring. Read only to migrate that ledger.
    public static func legacyDatabaseKey() throws -> Data? {
        try read(databaseAccount).map(checkedKey)
    }

    /// Remove the pre-keyring copy once the person has confirmed their recovery key.
    public static func deleteLegacyDatabaseKey() throws {
        try deleteItem(databaseAccount)
    }

    /// Check connection status without requesting the bank secret's bytes.
    public static func hasAccessURL() throws -> Bool {
        var lookup = query(simpleFINAccount)
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SilentKeychain.read(lookup, nil)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    public static func accessURL() throws -> String? {
        guard let bytes = try read(simpleFINAccount) else { return nil }
        guard let string = String(data: bytes, encoding: .utf8) else { throw VaultError.invalidItem }
        return string
    }

    public static func setAccessURL(_ value: String?) throws {
        let lookup = query(simpleFINAccount)
        guard let value else {
            let status = SilentKeychain.delete(lookup)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let bytes = Data(value.utf8)
        let change = [kSecValueData as String: bytes]
        let status = SilentKeychain.update(lookup, change)
        if status == errSecItemNotFound {
            let insertStatus = insert(bytes, account: simpleFINAccount)
            if insertStatus == errSecDuplicateItem {
                try check(SilentKeychain.update(lookup, change))
            } else {
                try check(insertStatus)
            }
        } else {
            try check(status)
        }
    }

    /// A developer's private service password. This is never a Plaid
    /// developer secret or Item token. Bind it to both workspace and origin.
    public static func bridgePassword(profile: UUID, origin: URL) throws -> String? {
        guard let data = try read(bridgeAccount(profile, origin)) else { return nil }
        guard let value = String(data: data, encoding: .utf8) else { throw VaultError.invalidItem }
        return value
    }

    public static func setBridgePassword(_ password: String?, profile: UUID, origin: URL) throws {
        let account = bridgeAccount(profile, origin)
        if let password { try store(Data(password.utf8), account: account) }
        else { try deleteItem(account) }
    }

    private static func bridgeAccount(_ profile: UUID, _ origin: URL) -> String {
        "plaid-bridge.v1." + profile.uuidString + "." + origin.absoluteString
    }

    /// Old API keys can only be removed. New connections use their own
    /// credential lifecycle and cannot import or read a legacy secret.
    public enum ModelService: String, Sendable { case openAI, anthropic }

    public static func deleteModelKey(_ provider: ModelService, reference: UUID) throws {
        try deleteItem("model.v1." + provider.rawValue + "." + reference.uuidString)
    }

    static func item(_ account: String) throws -> Data? { try read(account) }

    static func store(_ data: Data, account: String) throws {
        let status = insert(data, account: account)
        if status == errSecDuplicateItem {
            try check(SilentKeychain.update(query(account), [kSecValueData as String: data]))
        } else {
            try check(status)
        }
    }

    static func deleteItem(_ account: String) throws {
        let status = SilentKeychain.delete(query(account))
        if status != errSecItemNotFound { try check(status) }
    }

    private static func checkedKey(_ key: Data) throws -> Data {
        guard key.count == 32 else { throw VaultError.invalidItem }
        return key
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func read(_ account: String) throws -> Data? {
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SilentKeychain.read(lookup, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw VaultError.invalidItem }
        return data
    }

    private static func insert(_ data: Data, account: String) -> OSStatus {
        var item = query(account)
        item[kSecValueData as String] = data
        // The locally signed macOS app uses its existing login-keychain items and their native ACLs.
        // kSecAttrAccessible applies to the Data Protection Keychain.
        #if !os(macOS)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        return SilentKeychain.add(item)
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }
}

private enum VaultError: LocalizedError {
    case keychain(OSStatus)
    case invalidItem

    var errorDescription: String? {
        switch self {
        case .keychain(let status): "Keychain access failed (\(status))."
        case .invalidItem: "A stored Stashed credential could not be read."
        }
    }
}
