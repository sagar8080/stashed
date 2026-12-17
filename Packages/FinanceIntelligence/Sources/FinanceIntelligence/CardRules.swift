import FinanceCore
import Foundation

public struct MissedRewardsRule: FinancialInsightRule {
    public let id = "rewards.missed"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        guard !context.cards.isEmpty, context.availableCards.count > 1,
              let start = context.analytics.calendar.dateInterval(of: .month, for: context.asOf)?.start else { return [] }
        let cards = context.availableCards
        let digits = context.fractionDigits
        var difference: Decimal = 0
        var evidence: [LedgerTransaction] = []
        let rows = context.postedTransactions(since: start)
        for (accountID, used) in context.cards {
            for recorded in used.recordedRewards(on: rows, accountID: accountID, fractionDigits: digits) {
                let row = recorded.transaction
                guard let best = PurchaseOptimizer.rankedCards(amount: abs(row.amount), category: row.category, cards: cards, fractionDigits: digits).first else { continue }
                let delta = (row.amount < 0 ? best.reward : -best.reward) - recorded.reward
                if delta != 0 {
                    difference += delta
                    evidence.append(row)
                }
            }
        }
        guard difference > 0 else { return [] }
        return [FinancialInsight(id: id, title: "Compare card rewards",
                                 detail: "Using the highest eligible cashback rate for each purchase in \(context.asOf.formatted(.dateTime.month(.wide))) could have earned \(context.money(difference)) more, based on your card rules.", evidence: evidence)]
    }
}

public struct AnnualFeeRule: FinancialInsightRule {
    public let id = "rewards.annual-fee"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        guard let start = context.analytics.calendar.date(byAdding: .year, value: -1, to: context.asOf) else { return [] }
        let rows = context.postedTransactions(since: start)
        let snapshot = context.analytics.snapshot
        let digits = context.fractionDigits
        let accountIDs = Set(snapshot.accounts.filter { $0.currency.uppercased() == context.analytics.currency }.map(\.id))
        return context.cards.keys.sorted().compactMap { accountID in
            guard let card = context.cards[accountID], card.annualFee > 0, accountIDs.contains(accountID),
                  snapshot.transactions.contains(where: { $0.accountID == accountID && $0.date <= start }) else { return nil }
            let activity = card.recordedRewards(on: rows, accountID: accountID, fractionDigits: digits)
            let rewards = activity.reduce(Decimal.zero) { $0 + $1.reward }
            guard rewards < card.annualFee else { return nil }
            return FinancialInsight(id: id + "." + accountID, title: "Review \(card.name)'s annual fee",
                                    detail: "Estimated cashback on recorded activity in the last year was \(context.money(rewards)), against a \(context.money(card.annualFee)) fee. Other card benefits may add value.", evidence: activity.map(\.transaction))
        }
    }
}
