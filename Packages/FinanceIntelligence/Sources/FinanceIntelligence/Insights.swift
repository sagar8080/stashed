import FinanceCore
import Foundation

public struct FinancialInsight: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let detail: String

    public let evidence: [LedgerTransaction]
    public let goalIndex: Int?

    public init(id: String, title: String, detail: String, evidence: [LedgerTransaction] = [], goalIndex: Int? = nil) {
        self.evidence = evidence.sorted { a, b in
            if a.date != b.date { return a.date > b.date }
            if a.accountID != b.accountID { return a.accountID < b.accountID }
            return a.id < b.id
        }
        self.goalIndex = goalIndex
        self.id = id
        self.title = title
        self.detail = detail
    }
}

public struct FinancialContext: Sendable {
    public let analytics: LedgerAnalytics
    public let asOf: Date
    public let recurring: [RecurringPayment]
    public let goals: [SavingsGoal]
    /// Maps a ledger account ID to its rewards program.
    public let cards: [String: RewardCard]
    /// All owned programs eligible for purchases in this currency, including unlinked alternatives.
    public let availableCards: [RewardCard]

    public init(snapshot: LedgerSnapshot, currency: String = "USD", asOf: Date = .now,
                calendar: Calendar = .current, goals: [SavingsGoal] = [], cards: [String: RewardCard] = [:], availableCards: [RewardCard] = [],
                notRecurring: Set<String> = []) {
        self.analytics = LedgerAnalytics(snapshot: snapshot, currency: currency, calendar: calendar)
        self.asOf = asOf
        // Charges the person has said are not recurring stay out of every finding, as they do on Recurring.
        self.recurring = analytics.recurring(asOf: asOf).filter { !notRecurring.contains($0.id) }
        self.goals = goals
        let accountIDs = Set(snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }.map(\.id))
        self.cards = cards.filter { accountIDs.contains($0.key) }
        let programs = Array(self.cards.values) + availableCards
        self.availableCards = Dictionary(programs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values.sorted { $0.id < $1.id }
    }

    func supportingRows(for payments: [RecurringPayment]) -> [LedgerTransaction] {
        let rows = postedTransactions(since: .distantPast)
        return payments.flatMap { payment in
            rows.filter {
                $0.accountID == payment.accountID && $0.amount < 0 &&
                $0.merchantMatchKey == payment.merchantKey
            }.sorted { $0.date > $1.date }.prefix(3)
        }
    }

    var fractionDigits: Int {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = analytics.currency
        return formatter.maximumFractionDigits
    }

    func money(_ amount: Decimal) -> String { amount.formatted(.currency(code: analytics.currency)) }

    func postedTransactions(since date: Date) -> [LedgerTransaction] {
        let ids = Set(analytics.snapshot.accounts.filter { $0.currency.uppercased() == analytics.currency }.map(\.id))
        return analytics.snapshot.transactions.filter {
            ids.contains($0.accountID) && !$0.isPending && $0.date >= date && $0.date <= asOf && $0.contributesToEarningsOrSpending
        }
    }
}

public protocol FinancialInsightRule: Sendable {
    var id: String { get }
    func evaluate(context: FinancialContext) async throws -> [FinancialInsight]
}

public enum InsightEngine {
    public static let standardRules: [any FinancialInsightRule] = [
        BillIncreaseRule(), DuplicateSubscriptionRule(), CashFlowRiskRule(), OverspendingRule(),
        SavingsOpportunityRule(), SubscriptionDetectionRule(), GoalProjectionRule(), MissedRewardsRule(), AnnualFeeRule()
    ]

    public static func evaluate(snapshot: LedgerSnapshot, currency: String = "USD", asOf: Date = .now) async throws -> [FinancialInsight] {
        try await evaluate(context: FinancialContext(snapshot: snapshot, currency: currency, asOf: asOf))
    }

    public static func evaluate(context: FinancialContext, rules: [any FinancialInsightRule] = standardRules) async throws -> [FinancialInsight] {
        var insights: [FinancialInsight] = []
        for rule in rules {
            try Task.checkCancellation()
            insights += try await rule.evaluate(context: context)
        }
        return insights
    }
}

public struct SubscriptionDetectionRule: FinancialInsightRule {
    public let id = "subscriptions.detected"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        let subscriptions = context.recurring.filter { BillIncreaseRule.reviewable($0) && $0.category.lowercased() == "subscriptions" && $0.frequency == .monthly }
        guard !subscriptions.isEmpty else { return [] }
        let total = subscriptions.reduce(0) { $0 + $1.amount }
        return [FinancialInsight(id: id, title: "Monthly subscriptions",
                                 detail: "\(subscriptions.count) recurring subscription charges total \(context.money(total)) per month.", evidence: context.supportingRows(for: subscriptions))]
    }
}

public struct DuplicateSubscriptionRule: FinancialInsightRule {
    public let id = "subscriptions.duplicate"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        let grouped = Dictionary(grouping: context.recurring.filter { $0.category.lowercased() == "subscriptions" }) { $0.merchantKey }
        return grouped.keys.sorted().compactMap { merchant in
            guard let payments = grouped[merchant], let first = payments.first, Set(payments.map(\.accountID)).count > 1 else { return nil }
            return FinancialInsight(id: id + "." + merchant, title: "Check \(first.merchantName) billing",
                                    detail: "Recurring charges appear on multiple accounts. Check whether each subscription is still needed.", evidence: context.supportingRows(for: payments))
        }
    }
}

public struct BillIncreaseRule: FinancialInsightRule {
    public let id = "bills.increase"
    public init() {}

    // These descriptors identify the billing platform. Two charges may be for different services.
    private static let sharedBilling: Set<String> = ["apple.com", "itunes.com", "apple", "apple services", "apl", "apl itunes"]

    static func sharesBilling(_ merchantKey: String) -> Bool { sharedBilling.contains(merchantKey) }

    public static func reviewable(_ payment: RecurringPayment) -> Bool {
        payment.merchant != LedgerOverlay.privateLabel && !sharesBilling(payment.merchantKey)
    }

    public static func increased(_ payment: RecurringPayment) -> Bool {
        let change = payment.amount - payment.previousAmount
        return reviewable(payment) && change >= 1 && change >= payment.previousAmount / 20
    }

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        context.recurring.compactMap { payment in
            guard Self.increased(payment) else { return nil }
            return FinancialInsight(id: id + "." + payment.id, title: "\(payment.merchantName) charged more",
                                    detail: "The last charge was \(context.money(payment.amount)), up from \(context.money(payment.previousAmount)).", evidence: context.supportingRows(for: [payment]))
        }
    }
}

public struct OverspendingRule: FinancialInsightRule {
    public let id = "spending.unusual"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        let analytics = context.analytics
        let previous = analytics.wholeMonths(before: context.asOf, count: 3)
        guard previous.count == 3 else { return [] }
        let current = analytics.cashFlow(containing: context.asOf, through: context.asOf)
        return current.breakdown(for: "Spent").compactMap { category in
            let amounts = previous.compactMap { month in month.spending.first { $0.category.caseInsensitiveCompare(category.category) == .orderedSame }?.amount }
            guard amounts.count == 3 else { return nil }
            let average = amounts.reduce(0, +) / 3
            guard category.amount > average * 5 / 4, category.amount - average >= 50 else { return nil }
            return FinancialInsight(id: id + "." + category.category, title: "\(category.category) is above its usual level",
                                    detail: "\(context.asOf.formatted(.dateTime.month(.wide)))'s \(context.money(category.amount)) exceeds the prior three-month average of \(context.money(average)).",
                                    evidence: analytics.budgetActivity(category: category.category, month: context.asOf, through: context.asOf).rows)
        }
    }
}

public struct SavingsOpportunityRule: FinancialInsightRule {
    public let id = "savings.subscriptions"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        let subscriptions = context.recurring.filter { BillIncreaseRule.reviewable($0) && $0.category.lowercased() == "subscriptions" && $0.frequency == .monthly }
        guard let largest = subscriptions.max(by: { $0.amount < $1.amount }) else { return [] }
        return [FinancialInsight(id: id + "." + largest.id, title: "Review \(largest.merchantName)",
                                 detail: "At the latest monthly rate, this subscription would cost \(context.money(largest.amount * 12)) over a year.", evidence: context.supportingRows(for: [largest]))]
    }
}

public struct CashFlowRiskRule: FinancialInsightRule {
    public let id = "cashflow.coverage"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        let calendar = context.analytics.calendar
        guard let end = calendar.date(byAdding: .day, value: 30, to: context.asOf) else { return [] }
        return context.analytics.reportedAccounts(asOf: context.asOf).sorted { $0.id < $1.id }.compactMap { account in
            guard [.checking, .savings].contains(account.kind) else { return nil }
            var due: Decimal = 0
            for payment in context.recurring where payment.accountID == account.id {
                var next = payment.nextDate
                while next <= end {
                    due += payment.amount
                    guard let date = payment.following(next, calendar: calendar), date > next else { break }
                    next = date
                }
            }
            guard due > 0, due > account.balance else { return nil }
            return FinancialInsight(id: id + "." + account.id, title: "Check \(account.name)'s balance",
                                    detail: "Estimated bills of \(context.money(due)) over the next 30 days exceed the reported \(context.money(account.balance)) balance before future deposits.", evidence: context.supportingRows(for: context.recurring.filter { $0.accountID == account.id && $0.nextDate <= end }))
        }
    }
}

public struct GoalProjectionRule: FinancialInsightRule {
    public let id = "savings.goal"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        context.goals.enumerated().compactMap { index, goal in
            guard goal.saved < goal.target, let date = goal.projectedDate(from: context.asOf, calendar: context.analytics.calendar) else { return nil }
            return FinancialInsight(id: id + ".\(index)", title: goal.name,
                                    detail: "Contributing \(context.money(goal.monthlyContribution)) each month would reach \(context.money(goal.target)) in \(date.formatted(.dateTime.month(.wide).year())).", goalIndex: index)
        }
    }
}
