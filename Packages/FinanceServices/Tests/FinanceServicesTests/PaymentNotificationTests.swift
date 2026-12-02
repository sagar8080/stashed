import Foundation
import Testing
import UserNotifications
@testable import FinanceServices

@MainActor @Test func sameDayRemindersShareOneGenericNotification() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    func day(_ n: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 7, day: n, hour: hour))!
    }

    let requests = PaymentNotifications.reminders(on: [day(4), day(4, hour: 16), day(3), day(5)], now: day(3, hour: 10), calendar: calendar)
    #expect(requests.map(\.identifier) == ["payment-day-v1-2026-7-4", "payment-day-v1-2026-7-5"])
    for request in requests {
        #expect(request.content.title == "Upcoming payment")
        #expect(request.content.body == "Open Stashed to review your payment reminders.")
        #expect(request.content.userInfo.isEmpty && request.content.attachments.isEmpty && request.content.subtitle.isEmpty)
        #expect(request.content.threadIdentifier.isEmpty)
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        #expect(trigger.dateComponents.hour == 9 && !trigger.repeats)
    }
}

@MainActor @Test func clearingRemindersCannotOvertakeSuspendedRefresh() async throws {
    let operations = ReminderOperations()
    let (started, signal) = AsyncStream.makeStream(of: Void.self)
    let (gate, release) = AsyncStream.makeStream(of: Void.self)
    var scheduled: [String] = []
    let refresh = Task {
        try await operations.submit {
            signal.yield(())
            for await _ in gate { break }
            scheduled.append("reminder")
        }
    }
    for await _ in started { break }
    let clear = Task { try await operations.submit { scheduled.removeAll() } }
    await Task.yield()
    release.yield(())
    try await refresh.value
    try await clear.value
    #expect(scheduled.isEmpty)
}
