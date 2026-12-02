import Foundation
import Security

/// Nonsynchronizing generic-password items. The database key is created once and never updated.
public enum KeychainVault {
    private static let service = "com.stashed.finance.credentials"
    private static let databaseAccount = "ledger-key.v1"
    private static let simpleFINAccount = "simplefin-access-url.v1"

    public static func databaseKey(createIfMissing: Bool = true) throws -> Data {
        try databaseKey(createIfMissing: createIfMissing, read: { try read(databaseAccount) },
                        insert: { insert($0, account: databaseAccount) })
    }

    static func databaseKey(createIfMissing: Bool, read: () throws -> Data?, insert: (Data) -> OSStatus) throws -> Data {
        if let existing = try read() {
            return try checkedKey(existing)
        }
        guard createIfMissing else { throw VaultError.missingDatabaseKey }

        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        try check(status)

        // Two launches may both observe an absent item. Only the winning key may encrypt the file.
        let insertStatus = insert(key)
        if insertStatus == errSecDuplicateItem, let winner = try read() {
            return try checkedKey(winner)
        }
        try check(insertStatus)
        return key
    }

    /// Check connection status without requesting the bank secret's bytes.
    public static func hasAccessURL() throws -> Bool {
        var lookup = query(simpleFINAccount)
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(lookup as CFDictionary, nil)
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
            let status = SecItemDelete(lookup as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let bytes = Data(value.utf8)
        let change = [kSecValueData as String: bytes] as CFDictionary
        let status = SecItemUpdate(lookup as CFDictionary, change)
        if status == errSecItemNotFound {
            let insertStatus = insert(bytes, account: simpleFINAccount)
            if insertStatus == errSecDuplicateItem {
                try check(SecItemUpdate(lookup as CFDictionary, change))
            } else {
                try check(insertStatus)
            }
        } else {
            try check(status)
        }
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
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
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
        return SecItemAdd(item as CFDictionary, nil)
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }
}

private enum VaultError: LocalizedError {
    case keychain(OSStatus)
    case invalidItem
    case missingDatabaseKey

    var errorDescription: String? {
        switch self {
        case .keychain(let status): "Keychain access failed (\(status))."
        case .invalidItem: "A stored Stashed credential could not be read."
        case .missingDatabaseKey: "The existing ledger’s encryption key was not found in Keychain."
        }
    }
}
