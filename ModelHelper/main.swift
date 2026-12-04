import Foundation
import FinanceLocalModels

/// Stashed's sealed model helper. It runs open models with MLX in a sandbox that has no network
/// access and no way to reach the ledger. Only Stashed can connect to it, because XPC services
/// inside an app bundle are private to that app.
final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = ModelHelperInterface.make()
        connection.exportedObject = ModelHelperService.shared
        // When Stashed goes away, so does everything it asked.
        connection.invalidationHandler = { exit(0) }
        connection.resume()
        return true
    }
}

let delegate = HelperListenerDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
