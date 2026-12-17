import Foundation
import LocalAuthentication
import Security
import Testing
@testable import FinanceServices

// Inject operations instead of asking macOS to read any credentials.
@Test func credentialRequestsSuppressInteractionEvenOnDenial() {
    for status in [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecSuccess] {
        let response = SilentKeychain.perform([:]) { query in
            let context = (query as NSDictionary)[kSecUseAuthenticationContext] as? LAContext
            #expect(context?.interactionNotAllowed == true)
            #if os(macOS)
            var enabled = DarwinBoolean(true)
            #expect(SecKeychainGetUserInteractionAllowed(&enabled) == errSecSuccess)
            #expect(!enabled.boolValue)
            #endif
            return status
        }
        #expect(response == status)
    }
}
