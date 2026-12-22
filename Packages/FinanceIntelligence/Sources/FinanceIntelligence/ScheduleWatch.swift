import Foundation
import FinanceCore

/// Findings about recurring charges for Review: a bill that hasn't arrived, a charge that
/// stopped, and a yearly or quarterly renewal coming up. Rules on the Mac, in neutral words.
public enum ScheduleWatch {
    /// Findings in every currency, newest first. `setAside` holds the `RecurringPayment.id`s the
    /// person said aren't recurring.
    public static func find(in snapshot: LedgerSnapshot, asOf: Date, setAside: Set<String> = [], renewalDays: Int = 30,
                            calendar: Calendar = .current) -> [PossibleProblem] {
        let names = Dictionary(snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let rows = Dictionary(grouping: snapshot.transactions.filter { !$0.isPending && $0.amount < 0 }) {
            $0.accountID + "\u{1F}" + $0.merchantMatchKey
        }
        func evidence(_ payment: RecurringPayment) -> [LedgerTransaction] {
            Array((rows[payment.accountID + "\u{1F}" + payment.merchantKey] ?? []).sorted { $0.date > $1.date }.prefix(payment.occurrences))
        }
        func money(_ amount: Decimal, _ payment: RecurringPayment) -> String { amount.formatted(.currency(code: payment.currency)) }
        func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
        func stamp(_ date: Date) -> String { String(Int(date.timeIntervalSinceReferenceDate)) }

        var found: [PossibleProblem] = []
        for currency in Set(snapshot.accounts.map { $0.currency.uppercased() }).sorted() {
            let analytics = LedgerAnalytics(snapshot: snapshot, currency: currency, calendar: calendar)
            for lapse in analytics.lapsedRecurring(asOf: asOf) where !setAside.contains(lapse.payment.id) {
                let payment = lapse.payment
                let account = names[payment.accountID] ?? "its account"
                switch lapse.kind {
                case .late:
                    found.append(PossibleProblem(
                        id: "late|" + payment.id + "|" + stamp(payment.nextDate), kind: .billLate, title: "\(payment.merchantName) hasn’t charged yet",
                        subject: payment.merchantName, brief: "Expected around \(day(payment.nextDate)), not here yet",
                        detail: "A charge of about \(money(payment.amount, payment)) was expected on \(account) around \(day(payment.nextDate)). The last one was on \(day(payment.lastDate)). If it is a bill, it may not have been paid.",
                        evidence: evidence(payment), recurringID: payment.id))
                case .stopped:
                    found.append(PossibleProblem(
                        id: "stopped|" + payment.id + "|" + stamp(payment.lastDate), kind: .chargeStopped, title: "\(payment.merchantName) stopped charging",
                        subject: payment.merchantName, brief: "Last charge \(day(payment.lastDate))",
                        detail: "The last charge on \(account) was \(money(payment.amount, payment)) on \(day(payment.lastDate)), and \(lapse.missed == 1 ? "the next one hasn’t" : "the next \(lapse.missed) haven’t") arrived. If you cancelled, there is nothing to do.",
                        evidence: evidence(payment), recurringID: payment.id))
                }
            }
            for payment in analytics.renewals(asOf: asOf, within: renewalDays) where !setAside.contains(payment.id) {
                let basis = payment.occurrences == 2 ? "going by the last two years" : "going by its earlier charges"
                found.append(PossibleProblem(
                    id: "renewal|" + payment.id + "|" + stamp(payment.nextDate), kind: .renewalDue, title: "\(payment.merchantName) renews soon",
                    subject: payment.merchantName, brief: "Renews around \(day(payment.nextDate))",
                    detail: "About \(money(payment.amount, payment)) is expected on \(names[payment.accountID] ?? "its account") around \(day(payment.nextDate)), \(basis). It charges \(payment.frequency == .annually ? "once a year" : "every three months").",
                    evidence: evidence(payment), recurringID: payment.id))
            }
        }
        return found.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }
}
