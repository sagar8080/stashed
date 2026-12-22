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

@MainActor @Test func forecastReminderCombinesDaysAndCarriesNoLedgerData() throws {
    let calendar = Calendar(identifier: .gregorian)
    func day(_ n: Int) -> Date { calendar.date(from: DateComponents(year:2025,month:3,day:n))! }
    let requests = PaymentNotifications.reminders(on:[day(8)],now:day(6),calendar:calendar,bufferDates:[day(9),day(9),day(10)])
    #expect(requests.count == 2)
    #expect(requests.first?.content.body == "Open Stashed to review your forecast and payments.")
    #expect(requests.last?.content.body == "Open Stashed to review your forecast.")
    #expect(requests.allSatisfy { $0.content.userInfo.isEmpty && $0.content.attachments.isEmpty })
}

@MainActor @Test func alertNotificationsCarryOnlyTheirWording() throws {
    let notice = AlertNotifications.Notice(title: "Large charge", body: "Open Stashed to see it.")
    let request = AlertNotifications.request(notice)
    #expect(request.trigger == nil && request.content.userInfo.isEmpty && request.content.attachments.isEmpty)
    #expect(request.content.title == "Large charge" && request.content.body == "Open Stashed to see it.")
    #expect(AlertNotifications.notice(request.identifier) == notice.id)
    #expect(AlertNotifications.notice("payment-day-v1-2026-7-4") == nil)
}
