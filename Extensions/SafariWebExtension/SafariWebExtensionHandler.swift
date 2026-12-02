import AppKit
import SafariServices
import FinanceCore

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        guard context.inputItems.count == 1, let item = context.inputItems.first as? NSExtensionItem,
              let message = item.userInfo?[SFExtensionMessageKey] as? [String: String],
              let handoff = ShoppingHandoff(message: message) else {
            Self.reply(to: context, opened: false)
            return
        }
        // Address this extension's containing app, even if another app registers the same scheme.
        let application = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard application.pathExtension.lowercased() == "app" else {
            Self.reply(to: context, opened: false)
            return
        }
        // After dispatch, only Launch Services’ single completion accesses this request.
        nonisolated(unsafe) let replyContext = context
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        configuration.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.open([handoff.url], withApplicationAt: application, configuration: configuration) { _, error in
            Self.reply(to: replyContext, opened: error == nil)
        }
    }

    private static func reply(to context: NSExtensionContext, opened: Bool) {
        let item = NSExtensionItem()
        item.userInfo = [SFExtensionMessageKey: ["opened": opened]]
        context.completeRequest(returningItems: [item], completionHandler: nil)
    }
}
