import Foundation
import FinanceCore
import FinanceIntelligence

/// Recurring charges and possible problems found in one revision of the ledger on one day.
/// Rebuilt when either changes, never saved, dropped on lock.
struct WatchedLedger {
    let revision: UInt64
    let day: Date
    /// Every currency's recurring charges, before the person's decisions.
    let recurring: [RecurringPayment]
    let problems: [PossibleProblem]
}

extension AppState {
    private var watchedLedger: WatchedLedger {
        let day = Calendar.current.startOfDay(for: reference)
        if let watched, watched.revision == ledgerRevision, watched.day == day { return watched }
        let ledger = snapshot
        let recurring = Set(ledger.accounts.map { $0.currency.uppercased() }).sorted().flatMap {
            LedgerAnalytics(snapshot: ledger, currency: $0).recurring(asOf: reference)
        }
        let state = WatchedLedger(revision: ledgerRevision, day: day, recurring: recurring,
                                  problems: ProblemFinder.find(in: ledger, recurring: recurring, asOf: reference))
        watched = state
        return state
    }

    // MARK: Possible problems

    /// What the rules found in the last 60 days that the person hasn't set aside, newest first.
    var possibleProblems: [PossibleProblem] {
        guard isReady else { return [] }
        return watchedLedger.problems.filter { !reviewDecisions.notProblems.contains($0.id) }
    }

    func setAside(_ problem: PossibleProblem) -> ReviewUndo? {
        guard updateDecisions({ $0.notProblems.insert(problem.id) }) else { return nil }
        return ReviewUndo(summary: "Marked “\(problem.title)” as not a problem.", steps: [.notProblem(problem.id)])
    }

    // MARK: Recurring charges

    /// Recurring charges the person hasn't confirmed or set aside, soonest first.
    var recurringToReview: [RecurringPayment] {
        guard isReady else { return [] }
        return watchedLedger.recurring.filter { !reviewDecisions.bills.contains($0.id) && !reviewDecisions.notBills.contains($0.id) }
            .sorted { ($0.nextDate, $0.merchantName) < ($1.nextDate, $1.merchantName) }
    }

    /// Recurring charges in one currency, without the ones the person said aren't recurring.
    func recurring(asOf date: Date) -> [RecurringPayment] {
        analytics.recurring(asOf: date).filter { !reviewDecisions.notBills.contains($0.id) }
    }

    /// How many detected schedules the person set aside, in the current currency.
    var setAsideRecurringCount: Int {
        analytics.recurring(asOf: periodEnd).filter { reviewDecisions.notBills.contains($0.id) }.count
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
        let bills = watchedLedger.recurring.filter { !reviewDecisions.notBills.contains($0.id) }
        return PaydayForecaster.forecasts(snapshot: snapshot, bills: bills, asOf: reference)
            .filter { forecast in snapshot.accounts.first { $0.id == forecast.accountID }?.currency.uppercased() == currency }
    }
}
