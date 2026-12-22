import FinanceCore
import Foundation

/// A subscription the person says they cancelled with the company. Later charges are checked against it.
public struct CancelledSubscription: Identifiable, Codable, Equatable, Sendable {
    /// The recurring charge's `RecurringPayment.id`.
    public var id: String
    public var accountID: String
    public var merchantKey: String
    public var merchant: String
    public var category: String
    public var currency: String
    /// What it last charged, and how many times a year.
    public var amount: Decimal
    public var perYear: Decimal
    public var on: Date

    public init(_ payment: RecurringPayment, on: Date) {
        id = payment.id
        accountID = payment.accountID
        merchantKey = payment.merchantKey
        merchant = payment.merchant
        category = payment.category
        currency = payment.currency
        amount = payment.amount
        perYear = payment.frequency.perYear
        self.on = on
    }

    public var merchantName: String { MerchantName.display(merchant) }
}

/// A recurring charge a person could stop, with the prices it has charged.
public struct Subscription: Identifiable, Sendable, Equatable {
    public struct Rise: Sendable, Equatable {
        public let on: Date
        public let from: Decimal
        public let to: Decimal
    }

    public var id: String { payment.id }
    public let payment: RecurringPayment
    /// Every posted charge from this merchant on this account, oldest first.
    public let charges: [LedgerTransaction]
    /// The last price rise still in force.
    public let rise: Rise?
    /// The latest charge repeated for a year.
    public var yearly: Decimal { payment.amount * payment.frequency.perYear }
}

public struct SubscriptionReport: Sendable {
    public struct Cancelled: Identifiable, Sendable, Equatable {
        public var id: String { subscription.id }
        public let subscription: CancelledSubscription
        /// Posted after the day it was cancelled, newest first.
        public let later: [LedgerTransaction]
        /// Whether the account has records from after that day. Without them, no charge proves nothing.
        public let hasNewerRecords: Bool
    }

    /// The most expensive over a year first.
    public let subscriptions: [Subscription]
    /// Recurring charges counted as bills, for the person to correct.
    public let bills: [RecurringPayment]
    public let cancelled: [Cancelled]
    public var yearly: Decimal { subscriptions.reduce(0) { $0 + $1.yearly } }
    /// What rises in the last 12 months add over a year.
    public let risen: Decimal

    /// - Parameters:
    ///   - payments: one currency's recurring charges, without cancelled ones.
    ///   - kinds: what the person said each charge is, by payment: true for a subscription.
    public init(payments: [RecurringPayment], cancelled: [CancelledSubscription] = [], kinds: [String: Bool] = [:], rows: [LedgerTransaction],
                through end: Date, calendar: Calendar = .current) {
        let stopped = Set(cancelled.map(\.id)), live = payments.filter { !stopped.contains($0.id) }
        let wanted = Set(live.map { Series(account: $0.accountID, merchant: $0.merchantKey) })
        var charges: [Series: [LedgerTransaction]] = [:]
        let accounts = Set(live.map(\.accountID))
        for row in rows where row.amount < 0 && !row.isPending && row.date <= end && row.contributesToEarningsOrSpending && accounts.contains(row.accountID) {
            let series = Series(account: row.accountID, merchant: row.merchantMatchKey)
            if wanted.contains(series) { charges[series, default: []].append(row) }
        }
        var found: [Subscription] = [], bills: [RecurringPayment] = []
        for payment in live {
            let series = (charges[Series(account: payment.accountID, merchant: payment.merchantKey)] ?? []).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            if kinds[payment.id] ?? Self.isSubscription(payment, charges: series) {
                found.append(Subscription(payment: payment, charges: series, rise: BillIncreaseRule.reviewable(payment) ? Self.rise(in: series) : nil))
            } else { bills.append(payment) }
        }
        subscriptions = found.sorted { ($1.yearly, $0.payment.merchantName, $0.id) < ($0.yearly, $1.payment.merchantName, $1.id) }
        self.bills = bills.sorted { ($0.merchantName, $0.id) < ($1.merchantName, $1.id) }
        let year = calendar.date(byAdding: .year, value: -1, to: end) ?? end
        risen = found.reduce(0) { total, item in
            guard let rise = item.rise, rise.on > year else { return total }
            return total + (rise.to - rise.from) * item.payment.frequency.perYear
        }
        self.cancelled = cancelled.sorted { ($1.on, $0.id) < ($0.on, $1.id) }.map { item in
            let day = calendar.startOfDay(for: item.on)
            return Cancelled(subscription: item, later: SubscriptionWatch.charges(after: item, in: rows, through: end, calendar: calendar),
                             hasNewerRecords: rows.contains { $0.accountID == item.accountID && !$0.isPending && $0.date <= end && calendar.startOfDay(for: $0.date) > day })
        }
    }

    private struct Series: Hashable { let account: String; let merchant: String }

    private static let subscriptionCategories: Set<String> = ["subscriptions", "subscription", "streaming", "software", "fitness", "storage"]
    /// Costs a household can't simply cancel, or that follow use rather than a plan.
    private static let billGroups: Set<String> = ["Income", "Housing", "Transport", "Bills", "Food", "Health", "Travel", "Financial", "Government", "Transfers", "Adjustments"]

    /// By category first. A charge no category settles is a subscription when its price holds still.
    static func isSubscription(_ payment: RecurringPayment, charges: [LedgerTransaction]) -> Bool {
        let category = SpendingCategory.key(payment.category)
        if subscriptionCategories.contains(category) { return true }
        let group = CategoryCatalog.builtInGroup(of: payment.category)
        if group == "Entertainment" { return true }
        if category == "savings" || ["childcare", "education", "charity"].contains(category) || group.map(billGroups.contains) == true { return false }
        let changes = zip(charges, charges.dropFirst()).count { $0.amount != $1.amount }
        return charges.count >= 2 && changes * 2 <= charges.count - 1
    }

    /// The day the current price began, when it is the highest yet and at least 1% above the one before.
    static func rise(in charges: [LedgerTransaction]) -> Subscription.Rise? {
        guard let now = charges.last.map({ -$0.amount }), let index = charges.lastIndex(where: { -$0.amount != now }), index + 1 < charges.count else { return nil }
        let before = -charges[index].amount
        guard charges[...index].allSatisfy({ -$0.amount < now }), now - before >= before / 100 else { return nil }
        return .init(on: charges[index + 1].date, from: before, to: now)
    }
}

/// Looks for charges after a subscription was cancelled.
public enum SubscriptionWatch {
    static func charges(after item: CancelledSubscription, in rows: [LedgerTransaction], through end: Date, calendar: Calendar) -> [LedgerTransaction] {
        let day = calendar.startOfDay(for: item.on)
        // One billing platform charges for many services, so there only the same price is the same one.
        let shared = BillIncreaseRule.sharesBilling(item.merchantKey)
        return rows.filter {
            $0.accountID == item.accountID && $0.amount < 0 && !$0.isPending && $0.date <= end && calendar.startOfDay(for: $0.date) > day &&
                $0.merchantMatchKey == item.merchantKey && $0.contributesToEarningsOrSpending && (!shared || -$0.amount == item.amount)
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// One finding for each charge, so putting one aside doesn't hide the next.
    public static func problems(_ cancelled: [CancelledSubscription], in snapshot: LedgerSnapshot, asOf: Date, calendar: Calendar = .current) -> [PossibleProblem] {
        cancelled.flatMap { item in
            charges(after: item, in: snapshot.transactions, through: asOf, calendar: calendar).map { row in
                let amount = (-row.amount).formatted(.currency(code: item.currency)), name = item.merchantName
                let day = row.date.formatted(.dateTime.month(.abbreviated).day()), stopped = item.on.formatted(.dateTime.month(.abbreviated).day())
                return PossibleProblem(id: "cancelled|" + ProblemFinder.rowID(row), kind: .chargedAfterCancel, title: "Charged after you cancelled", subject: name,
                                       brief: "\(amount) on \(day), cancelled \(stopped)",
                                       detail: "\(name) charged \(amount) on \(day). You marked it cancelled on \(stopped). It could be a final bill. If not, ask the company for a refund.",
                                       evidence: [row])
            }
        }
    }
}
