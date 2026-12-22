import AppKit
import FinanceServices
import UserNotifications

/// Takes an opened notification to its screen, after unlocking if the workspace is locked.
@MainActor
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    /// Brings back a closed workspace window.
    var showWorkspace: (() -> Void)?

    func install() { UNUserNotificationCenter.current().delegate = self }

    /// Alerts show even while Stashed is in front: the change usually arrived from a sync the person isn't watching.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identifier = response.notification.request.identifier
        await open(identifier)
    }

    private func open(_ identifier: String) {
        NSApp.activate(ignoringOtherApps: true)
        showWorkspace?()
        if let alert = AlertNotifications.notice(identifier) { QuickNavigation.shared.alert = alert }
        else { QuickNavigation.shared.pending = .bills }
    }
}
