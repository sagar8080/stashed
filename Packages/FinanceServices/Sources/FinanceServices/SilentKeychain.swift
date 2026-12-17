import Foundation
import LocalAuthentication
import Security

/// All app credential operations share this synchronous boundary, including
/// token rotation and deletion. No network or async work runs under the lock.
public enum SilentKeychain {
    private static let gate = NSLock()

    static func perform(_ query: [String: Any], _ operation: (CFDictionary) -> OSStatus) -> OSStatus {
        gate.lock()
        defer { gate.unlock() }
        #if os(macOS)
        // The login keychain has a process-wide UI switch. LAContext alone
        // only covers the data protection keychain.
        var previous = DarwinBoolean(false)
        guard SecKeychainGetUserInteractionAllowed(&previous) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return errSecInteractionNotAllowed }
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        #endif
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }
        var request = query
        request[kSecUseAuthenticationContext as String] = context
        return operation(request as CFDictionary)
    }

    public static func read(_ query: [String: Any], _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        perform(query) { SecItemCopyMatching($0, result) }
    }

    public static func add(_ item: [String: Any]) -> OSStatus {
        perform(item) { SecItemAdd($0, nil) }
    }

    public static func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        perform(query) { SecItemUpdate($0, attributes as CFDictionary) }
    }

    public static func delete(_ query: [String: Any]) -> OSStatus {
        perform(query) { SecItemDelete($0) }
    }
}
