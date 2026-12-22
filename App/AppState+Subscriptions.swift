import FinanceCore
import FinanceIntelligence
import Foundation

/// What the person said about recurring charges: which are subscriptions, and which they cancelled.
struct SubscriptionBook: WorkspaceFeature {
    static let key = "plan.subscriptions"
    var cancelled: [CancelledSubscription] = []
    /// By recurring charge: true for a subscription, false for a bill.
    var kinds: [String: Bool] = [:]

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        cancelled = try values.decodeIfPresent([CancelledSubscription].self, forKey: .cancelled) ?? []
        kinds = try values.decodeIfPresent([String: Bool].self, forKey: .kinds) ?? [:]
    }
}

extension SubscriptionBook {
    /// Moves what was said about one account's charges to the account it was merged into.
    mutating func follow(from source: String, into target: String) {
        let known = Set(cancelled.map(\.id))
        cancelled = cancelled.compactMap { item in
            guard item.accountID == source else { return item }
            var moved = item
            moved.accountID = target
            moved.id = RecurringPayment.id(item.id, movedFrom: source, to: target)
            return known.contains(moved.id) ? nil : moved
        }
        for (id, kind) in kinds {
            let moved = RecurringPayment.id(id, movedFrom: source, to: target)
            guard moved != id else { continue }
            kinds[id] = nil
            if kinds[moved] == nil { kinds[moved] = kind }
        }
    }
}

extension AppState {
    /// Read on every pass over the recurring charges, so it is decoded once for each saved version.
    var subscriptions: SubscriptionBook {
        let saved = records.features[SubscriptionBook.key]
        if let cache = subscriptionCache, cache.saved == saved { return cache.book }
        let book = feature(SubscriptionBook.self)
        subscriptionCache = (saved, book)
        return book
    }

    /// Charges no longer expected: the ones set aside in Review and the subscriptions cancelled.
    var notRecurring: Set<String> { reviewDecisions.notBills.union(subscriptions.cancelled.map(\.id)) }

    /// The person's decisions, with cancelled subscriptions out of the recurring charges.
    var settledDecisions: ReviewDecisions {
        var decisions = reviewDecisions
        decisions.notBills = notRecurring
        return decisions
    }

    /// Records that the person cancelled it with the company. Stashed itself cancels nothing.
    func markCancelled(_ payment: RecurringPayment) -> ReviewUndo? {
        let item = CancelledSubscription(payment, on: reference)
        guard updateFeature(SubscriptionBook.self, { book in
            book.cancelled.removeAll { $0.id == item.id }
            book.cancelled.append(item)
        }) else { return nil }
        Task { await refreshReminders() }
        return ReviewUndo(summary: "Watching \(payment.merchantName) for any later charge.", steps: [.cancelled(payment.id)])
    }

    func restoreSubscription(_ id: String) {
        guard updateFeature(SubscriptionBook.self, { $0.cancelled.removeAll { $0.id == id } }) else { return }
        Task { await refreshReminders() }
    }

    func setSubscription(_ id: String, to isSubscription: Bool) { updateFeature(SubscriptionBook.self) { $0.kinds[id] = isSubscription } }
}
