import Foundation
import SwiftUI
import FinanceCore
import FinanceIntelligence

/// Recurring charges and possible problems found in one revision of the ledger on one day.
/// Rebuilt when either changes, never saved, dropped on lock.
struct WatchedLedger: Sendable {
    let revision: UInt64
    let through: Date
    var day: Date { Calendar.current.startOfDay(for: through) }
    /// Every currency's recurring charges, before the person's decisions.
    let recurring: [RecurringPayment]
    let priorIncome: [String: Decimal]
    let problems: [PossibleProblem]
    /// Late bills, stopped charges and renewals, before the person's decisions.
    let schedule: [PossibleProblem]
    private(set) var expected: [ExpectedRefund] = []
    private var overdue: [PossibleProblem] = []
    private(set) var cancelled: [CancelledSubscription] = []
    private var chargedAfter: [PossibleProblem] = []

    static func make(snapshot: LedgerSnapshot, revision: UInt64, through: Date) -> Self {
        var priorIncome = [String: Decimal]()
        let previous = Calendar.current.dateInterval(of: .month, for: through)?.start.addingTimeInterval(-1) ?? through
        let recurring = Set(snapshot.accounts.map { $0.currency.uppercased() }).sorted().flatMap { currency in
            let analytics = LedgerAnalytics(snapshot: snapshot, currency: currency)
            priorIncome[currency] = analytics.month(containing: previous, through: through).income
            return analytics.recurring(asOf: through)
        }
        return Self(revision: revision, through: through, recurring: recurring, priorIncome: priorIncome,
                    problems: ProblemFinder.find(in: snapshot, recurring: recurring, asOf: through),
                    schedule: ScheduleWatch.find(in: snapshot, asOf: through))
    }

    /// Marking a refund does not change the ledger revision. Refresh this part independently.
    mutating func updateRefunds(_ refunds: [ExpectedRefund], in snapshot: LedgerSnapshot) {
        guard expected != refunds else { return }
        expected = refunds
        overdue = refunds.isEmpty ? [] : RefundTracker.problems(RefundTracker.status(of: refunds, in: snapshot, asOf: through), in: snapshot)
    }

    /// Cancelling a subscription doesn't change the ledger either.
    mutating func updateCancelled(_ items: [CancelledSubscription], in snapshot: LedgerSnapshot) {
        guard cancelled != items else { return }
        cancelled = items
        chargedAfter = items.isEmpty ? [] : SubscriptionWatch.problems(items, in: snapshot, asOf: through)
    }

    private func unresolved(_ problem: PossibleProblem, _ decisions: ReviewDecisions) -> Bool {
        !decisions.notProblems.contains(problem.id) && decisions.muted[problem.mute.key] == nil &&
            (decisions.snoozed[problem.id].map { $0 <= day } ?? true) &&
            (problem.recurringID.map { !decisions.notBills.contains($0) } ?? true)
    }

    private func unconfirmed(_ bill: RecurringPayment, _ decisions: ReviewDecisions) -> Bool {
        !decisions.bills.contains(bill.id) && !decisions.notBills.contains(bill.id) &&
            !decisions.isPutOff(ReviewItem.id(of: bill), on: day)
    }

    func reviewCount(decisions: ReviewDecisions) -> Int {
        let issues = problems.count { unresolved($0, decisions) } + schedule.count { unresolved($0, decisions) }
        return issues + (overdue + chargedAfter).count { unresolved($0, decisions) } + recurring.count { unconfirmed($0, decisions) }
    }

    func possibleProblems(decisions: ReviewDecisions) -> [PossibleProblem] {
        (problems + schedule + overdue + chargedAfter).filter { unresolved($0, decisions) }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    func recurringToReview(decisions: ReviewDecisions) -> [RecurringPayment] {
        recurring.filter { unconfirmed($0, decisions) }.sorted { ($0.nextDate, $0.merchantName) < ($1.nextDate, $1.merchantName) }
    }
}

extension AppState {
    var watchedLedger: WatchedLedger {
        let through = throughToday
        let refunds = records.refunds, stopped = subscriptions.cancelled
        var result: WatchedLedger
        if let watched, watched.revision == ledgerRevision, watched.through == through {
            if watched.expected == refunds, watched.cancelled == stopped { return watched }
            result = watched
        } else {
            result = WatchedLedger.make(snapshot: snapshot, revision: ledgerRevision, through: through)
        }
        result.updateRefunds(refunds, in: snapshot)
        result.updateCancelled(stopped, in: snapshot)
        watched = result
        return result
    }

    // MARK: Possible problems

    /// What the rules found that the person hasn't set aside, newest first: charges from the
    /// last 60 days, recurring charges that are late, stopped or about to renew, and refunds
    /// that are overdue. A charge the person said isn't recurring raises nothing.
    var possibleProblems: [PossibleProblem] {
        guard isReady else { return [] }
        return watchedLedger.possibleProblems(decisions: settledDecisions)
    }

    /// Recurring charges the person hasn't set aside, in every currency.
    var activeBills: [RecurringPayment] {
        guard isReady else { return [] }
        let hidden = notRecurring
        return watchedLedger.recurring.filter { !hidden.contains($0.id) }
    }

    func setAside(_ problem: PossibleProblem) -> ReviewUndo? {
        guard updateDecisions({ $0.notProblems.insert(problem.id) }) else { return nil }
        return ReviewUndo(summary: "Dismissed \(problem.subject).", steps: [.notProblem(problem.id)])
    }

    /// Hides an alert until the start of a later day.
    func snooze(_ problem: PossibleProblem, days: Int) -> ReviewUndo? {
        snooze(problem.id, subject: problem.subject, days: days)
    }

    func snooze(_ id: String, subject: String, days: Int) -> ReviewUndo? {
        let calendar = Calendar.current, today = calendar.startOfDay(for: throughToday)
        guard let until = calendar.date(byAdding: .day, value: days, to: today) else { return nil }
        let before = reviewDecisions.snoozed[id]
        // Dates that have passed no longer hide anything, so they go.
        guard updateDecisions({ $0.snoozed = $0.snoozed.filter { $0.value > today }; $0.snoozed[id] = until }) else { return nil }
        return ReviewUndo(summary: "\(subject) comes back \(until.formatted(.dateTime.month(.abbreviated).day())).", steps: [.snoozed(id, until: before)])
    }

    /// Turns off every alert like this one.
    func mute(_ problem: PossibleProblem) -> ReviewUndo? {
        let (key, name) = problem.mute
        guard updateDecisions({ $0.muted[key] = name }) else { return nil }
        return ReviewUndo(summary: "No more alerts for \(name).", steps: [.muted(key)])
    }

    func unmute(_ key: String) { updateDecisions { $0.muted[key] = nil } }

    /// Shows what was just decided, with Undo, over whichever screen is open.
    func announce(_ action: ReviewUndo?) {
        guard let action else { return }
        recentDecision = action
        lastDecision = action
        decisionCount += 1
        AccessibilityNotification.Announcement(action.summary).post()
    }

    // MARK: Recurring charges

    /// Recurring charges the person hasn't confirmed or set aside, soonest first.
    var recurringToReview: [RecurringPayment] {
        guard isReady else { return [] }
        return watchedLedger.recurringToReview(decisions: settledDecisions)
    }

    /// Recurring charges in one currency, without the ones the person said aren't recurring.
    func recurring(asOf date: Date) -> [RecurringPayment] {
        let hidden = notRecurring
        if let watched, watched.revision == ledgerRevision, watched.through == date {
            let unit = currency.uppercased()
            return watched.recurring.filter { $0.currency.uppercased() == unit && !hidden.contains($0.id) }
        }
        return analytics.recurring(asOf: date).filter { !hidden.contains($0.id) }
    }

    /// How many detected schedules the person set aside, in the current currency.
    var setAsideRecurringCount: Int {
        let hidden = reviewDecisions.notBills
        guard !hidden.isEmpty else { return 0 }
        let unit = currency.uppercased()
        return watchedLedger.recurring.count { $0.currency.uppercased() == unit && hidden.contains($0.id) }
    }

    func confirm(_ payments: [RecurringPayment]) -> ReviewUndo? {
        let ids = Set(payments.map(\.id)).subtracting(reviewDecisions.bills)
        guard !ids.isEmpty, updateDecisions({ $0.bills.formUnion(ids) }) else { return nil }
        let summary = payments.count == 1 ? "Confirmed \(payments[0].merchantName) as recurring." :
            "Confirmed \(AppState.count(payments.count, "recurring charge"))."
        return ReviewUndo(summary: summary, steps: [.confirmedRecurring(ids)])
    }

    func setAside(_ payment: RecurringPayment) -> ReviewUndo? {
        guard !reviewDecisions.notBills.contains(payment.id), updateDecisions({ $0.notBills.insert(payment.id) }) else { return nil }
        Task { await refreshReminders() }
        return ReviewUndo(summary: "\(payment.merchantName) won’t show in Recurring or get reminders.", steps: [.notRecurring(payment.id)])
    }

    /// Brings back every schedule the person set aside, in every currency.
    func restoreSetAsideRecurring() {
        guard updateDecisions({ $0.notBills.removeAll() }) else { return }
        Task { await refreshReminders() }
    }

    // MARK: Until payday

    /// A forecast for each checking or savings account that receives pay. Bills are every
    /// recurring charge the person hasn't set aside.
    var paydayForecasts: [PaydayForecast] {
        guard isReady else { return [] }
        return PaydayForecaster.forecasts(snapshot: forecastLedger, bills: activeBills, asOf: throughToday)
            .filter { forecast in snapshot.accounts.first { $0.id == forecast.accountID }?.currency.uppercased() == currency }
    }
}
