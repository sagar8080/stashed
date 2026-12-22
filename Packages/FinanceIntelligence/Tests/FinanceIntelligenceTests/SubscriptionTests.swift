import FinanceCore
import Foundation
import Testing
@testable import FinanceIntelligence

@Suite struct SubscriptionTests {
    let calendar = Calendar(identifier: .gregorian)

    func day(_ month: Int, _ day: Int, _ year: Int = 2027) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))! }

    func row(_ id: String, _ date: Date, _ merchant: String, _ amount: Decimal, _ category: String, pending: Bool = false) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: "card", date: date, merchant: merchant, amount: amount, category: category, isPending: pending)
    }

    func monthly(_ merchant: String, _ amounts: [Decimal], _ category: String, day number: Int = 10) -> [LedgerTransaction] {
        amounts.enumerated().map { row(merchant + String($0.offset), day($0.offset + 1, number), merchant, -$0.element, category) }
    }

    func snapshot(_ rows: [LedgerTransaction], _ today: Date) -> LedgerSnapshot {
        LedgerSnapshot(accounts: [.init(id: "card", name: "Card", institution: "Harbor Bank", kind: .credit, currency: "USD", balance: 0, asOf: today)], transactions: rows)
    }

    func payments(_ rows: [LedgerTransaction], _ today: Date) -> [RecurringPayment] {
        LedgerAnalytics(snapshot: snapshot(rows, today), currency: "USD", calendar: calendar).recurring(asOf: today)
    }

    func report(_ rows: [LedgerTransaction], on today: Date, cancelled: [CancelledSubscription] = [], kinds: [String: Bool] = [:]) -> SubscriptionReport {
        SubscriptionReport(payments: payments(rows, today), cancelled: cancelled, kinds: kinds, rows: rows, through: today, calendar: calendar)
    }

    @Test func addsUpAYearAndShowsWhatRoseAndWhen() throws {
        let rows = monthly("Harbor Stream", [10, 10, 10, 12, 12], "Streaming") + monthly("Elm Gym", [40, 40, 40, 40, 40], "Fitness", day: 5)
        let found = report(rows, on: day(5, 20))
        #expect(found.subscriptions.map(\.payment.merchantName) == ["Elm Gym", "Harbor Stream"])
        #expect(found.subscriptions.map(\.yearly) == [480, 144] && found.yearly == 624)
        #expect(found.subscriptions[1].charges.map(\.amount) == [-10, -10, -10, -12, -12])
        #expect(found.subscriptions[1].rise == .init(on: day(4, 10), from: 10, to: 12) && found.subscriptions[0].rise == nil)
        #expect(found.risen == 24)
    }

    @Test func aPriceThatFellBackOrOnceWasHigherIsNotARise() {
        func rise(_ amounts: [Decimal]) -> Subscription.Rise? { SubscriptionReport.rise(in: monthly("Harbor Stream", amounts, "Streaming")) }
        #expect(rise([10, 12, 10]) == nil && rise([12, 10, 11]) == nil && rise([10, 10]) == nil)
        // A few cents of tax or exchange rate isn't a new price.
        #expect(rise([20, Decimal(string: "20.05")!]) == nil)
        #expect(rise([10, 12, 15])?.from == 12)
    }

    @Test func aBigRiseKeepsItsScheduleAndUnevenChargesDoNotGainOne() {
        #expect(payments(monthly("Harbor Stream", [10, 10, 18], "Streaming"), day(3, 20)).map(\.amount) == [18])
        #expect(payments(monthly("Harbor Stream", [10, 18, 18], "Streaming"), day(3, 20)).map(\.previousAmount) == [18])
        #expect(payments(monthly("Harbor Stream", [10, 14, 18], "Streaming"), day(3, 20)).isEmpty)
        #expect(payments(monthly("Harbor Stream", [10, 10, 31], "Streaming"), day(3, 20)).isEmpty)
        #expect(payments(monthly("Harbor Foods", [10, 10, 18], "Groceries"), day(3, 20)).isEmpty)
    }

    @Test func billsAreKeptApartUntilThePersonSaysOtherwise() throws {
        let rows = monthly("City Power", [60, 60, 60], "Utilities") + monthly("Elm Insurance", [90, 90, 90], "Car Insurance", day: 3)
            + monthly("Harbor Box", [25, 25, 25], "Shopping", day: 7) + monthly("Harbor Phone", [50, 50, 50], "Phone", day: 8)
        let found = report(rows, on: day(3, 20))
        #expect(found.subscriptions.map(\.payment.merchantName) == ["Harbor Box"])
        #expect(found.bills.map(\.merchantName) == ["City Power", "Elm Insurance", "Harbor Phone"])
        let phone = try #require(found.bills.last), box = try #require(found.subscriptions.first)
        let moved = report(rows, on: day(3, 20), kinds: [phone.id: true, box.id: false])
        #expect(moved.subscriptions.map(\.id) == [phone.id] && moved.bills.contains { $0.id == box.id })
    }

    @Test func aChargeAfterCancellingIsFlaggedOnce() throws {
        let before = monthly("Harbor Stream", [10, 10, 10], "Streaming")
        let payment = try #require(payments(before, day(3, 20)).first)
        let cancelled = CancelledSubscription(payment, on: day(3, 20))
        #expect(try JSONDecoder().decode(CancelledSubscription.self, from: JSONEncoder().encode(cancelled)) == cancelled)
        let rows = before + [row("same", day(3, 20), "Harbor Stream", -10, "Streaming"), row("refund", day(3, 25), "Harbor Stream", 10, "Streaming"),
                             row("late", day(4, 10), "Harbor Stream", -10, "Streaming"), row("pending", day(5, 10), "Harbor Stream", -10, "Streaming", pending: true)]
        let found = SubscriptionWatch.problems([cancelled], in: snapshot(rows, day(5, 11)), asOf: day(5, 11), calendar: calendar)
        #expect(found.map(\.kind) == [.chargedAfterCancel] && found.first?.evidence.map(\.id) == ["late"])
        #expect(found.first?.mute.name == "charges after cancelling from Harbor Stream" && found.first?.recurringID == nil)
        let status = report(rows, on: day(5, 11), cancelled: [cancelled])
        #expect(status.cancelled.first?.hasNewerRecords == true && report(before, on: day(3, 21), cancelled: [cancelled]).cancelled.first?.hasNewerRecords == false)
        #expect(status.subscriptions.isEmpty && status.cancelled.first?.later.map(\.id) == ["late"])
    }

    @Test func aSharedBillingNameOnlyMatchesTheSamePrice() throws {
        let before = monthly("APPLE.COM/BILL", [10, 10, 10], "Subscriptions")
        let cancelled = CancelledSubscription(try #require(payments(before, day(3, 20)).first), on: day(3, 20))
        let rows = before + [row("other", day(4, 1), "APPLE.COM/BILL", -3, "Subscriptions"), row("same", day(4, 10), "APPLE.COM/BILL", -10, "Subscriptions")]
        #expect(SubscriptionWatch.problems([cancelled], in: snapshot(rows, day(4, 11)), asOf: day(4, 11), calendar: calendar).flatMap(\.evidence).map(\.id) == ["same"])
    }
}
