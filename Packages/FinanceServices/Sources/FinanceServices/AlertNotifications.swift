import Foundation
import UserNotifications

/// Notifications about things that already happened. They go out at once and carry no ledger data in
/// their identifier or metadata: only the title and body, whose wording the caller chooses.
@MainActor
public enum AlertNotifications {
    /// One notification. `id` lets the app find what it was about in the encrypted workspace.
    public struct Notice: Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let body: String

        public init(id: UUID = UUID(), title: String, body: String) {
            self.id = id
            self.title = title
            self.body = body
        }
    }

    public enum Permission: Sendable { case notAsked, allowed, denied }

    private static let changes = ReminderOperations()
    nonisolated private static let prefix = "alert-v1-"

    public static func permission() async -> Permission {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
    }

    /// Asks once. Call it only when the person turns something on.
    public static func requestPermission() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    public static func post(_ notices: [Notice]) async {
        guard !notices.isEmpty else { return }
        try? await changes.submit {
            for notice in notices { try? await UNUserNotificationCenter.current().add(request(notice)) }
        }
    }

    /// Takes back everything shown or waiting.
    public static func clear() async {
        try? await changes.submit {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests().map(\.identifier)
            let delivered = await center.deliveredNotifications().map(\.request.identifier)
            center.removePendingNotificationRequests(withIdentifiers: pending.filter { $0.hasPrefix(prefix) })
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter { $0.hasPrefix(prefix) })
        }
    }

    /// The notice an opened notification belongs to. Nil for a payment reminder.
    public nonisolated static func notice(_ identifier: String) -> UUID? {
        identifier.hasPrefix(prefix) ? UUID(uuidString: String(identifier.dropFirst(prefix.count))) : nil
    }

    static func request(_ notice: Notice) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        return UNNotificationRequest(identifier: prefix + notice.id.uuidString, content: content, trigger: nil)
    }
}
