import FinanceCore
import Foundation
import UserNotifications

/// A refresh may suspend inside UNUserNotificationCenter.add. Queue complete mutations
/// so a subsequent clear cannot be overtaken by the tail of an earlier refresh.
@MainActor
final class ReminderOperations {
    private var tail: Task<Void, Error>?

    func submit(_ work: @escaping @MainActor () async throws -> Void) async throws {
        let previous = tail
        let operation = Task {
            _ = await previous?.result
            try await work()
        }
        tail = operation
        try await operation.value
    }
}

@MainActor
public enum PaymentNotifications {
    private static let changes = ReminderOperations()
    private static let prefix = "payment-"
    private static let dayPrefix = "payment-day-v1-"

    /// `excluding` holds the IDs of recurring charges the person said aren't recurring.
    public static func refresh(_ snapshot: LedgerSnapshot, now: Date, excluding: Set<String> = [], bufferDates: [Date] = []) async throws {
        let dates = Set(snapshot.accounts.map { $0.currency.uppercased() }).flatMap { currency in
            LedgerAnalytics(snapshot: snapshot, currency: currency).recurring(asOf: now).filter { !excluding.contains($0.id) }.map(\.nextDate)
        }
        let requests = reminders(on: dates, now: now, bufferDates: bufferDates)
        try await changes.submit {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let retained = Set(requests.map(\.identifier))
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter {
                $0.hasPrefix(prefix) && !retained.contains($0)
            })
            for request in requests { try await center.add(request) }
        }
    }

    public static func clear() async {
        try? await changes.submit {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
            center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) })
        }
    }

    /// Replace reminders from earlier releases without opening the ledger or requesting notification permission.
    public static func prepare(enabled: Bool) async {
        guard enabled else { await clear(); return }
        try? await changes.submit {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            let legacy = pending.filter { isLegacy($0.identifier) }
            center.removePendingNotificationRequests(withIdentifiers: legacy.map(\.identifier))
            center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter(isLegacy))
            let dates = legacy.compactMap { ($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() }
            for request in reminders(on: dates, now: .now) { try? await center.add(request) }
        }
    }

    private static func isLegacy(_ id: String) -> Bool { id.hasPrefix(prefix) && !id.hasPrefix(dayPrefix) }

    /// One generic reminder per due day. Its visible content, metadata and identifier
    /// contain no merchant, account, balance, or transaction details.
    static func reminders(on dates: [Date], now: Date, calendar: Calendar = .current, bufferDates: [Date] = []) -> [UNNotificationRequest] {
        let payments = Set(dates.map { calendar.startOfDay(for: $0) })
        let buffers = Set(bufferDates.compactMap { calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: $0)) })
        let days = payments.union(buffers).sorted()
        let requests = days.compactMap { day -> UNNotificationRequest? in
            var date = calendar.dateComponents([.year, .month, .day], from: day)
            date.hour = 9
            guard let fire = calendar.date(from: date), fire > now,
                  let year = date.year, let month = date.month, let day = date.day else { return nil }
            let content = UNMutableNotificationContent()
            content.title = "Upcoming payment"
            content.body = "Open Stashed to review your payment reminders."
            if let fireDay = calendar.date(from: date), buffers.contains(calendar.startOfDay(for: fireDay)) {
                content.title = "Upcoming forecast"
                content.body = payments.contains(calendar.startOfDay(for: fireDay)) ?
                    "Open Stashed to review your forecast and payments." : "Open Stashed to review your forecast."
            }
            let id = dayPrefix + "\(year)-\(month)-\(day)"
            return UNNotificationRequest(identifier: id, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: date, repeats: false))
        }
        return Array(requests.prefix(32))
    }
}
