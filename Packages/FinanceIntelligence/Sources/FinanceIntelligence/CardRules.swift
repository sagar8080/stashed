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
        let first = PurchaseOptimizer.historyStart(for: start, cards: cards, calendar: context.analytics.calendar)
        let (difference, evidence) = PurchaseOptimizer.comparison(rows: context.postedTransactions(since: first),
            linked: context.cards, cards: cards, from: start, through: context.asOf, calendar: context.analytics.calendar, digits: digits)
        guard difference > 0 else { return [] }
        return [FinancialInsight(id: id, title: "Compare card rewards",
                                 detail: "Choosing the highest estimated rewards for each purchase in \(context.asOf.formatted(.dateTime.month(.wide))) could have earned \(context.money(difference)) more, based on your card rules.", evidence: evidence)]
    }
}

public struct AnnualFeeRule: FinancialInsightRule {
    public let id = "rewards.annual-fee"
    public init() {}

    public func evaluate(context: FinancialContext) async throws -> [FinancialInsight] {
        guard let start = context.analytics.calendar.date(byAdding: .year, value: -1, to: context.asOf) else { return [] }
        let calendar = context.analytics.calendar
        let rows = context.postedTransactions(since: PurchaseOptimizer.historyStart(for: start, cards: context.availableCards, calendar: calendar))
        let snapshot = context.analytics.snapshot
        let digits = context.fractionDigits
        let accountIDs = Set(snapshot.accounts.filter { $0.currency.uppercased() == context.analytics.currency }.map(\.id))
        return context.cards.keys.sorted().compactMap { accountID in
            guard let card = context.cards[accountID], card.annualFee > 0, accountIDs.contains(accountID),
                  snapshot.transactions.contains(where: { $0.accountID == accountID && $0.date <= start }) else { return nil }
            let value = PurchaseOptimizer.value(of: card, rows: rows, linked: context.cards, cards: context.availableCards,
                                                from: start, through: context.asOf, calendar: calendar, digits: digits)
            // Another card would have earned most of the same cashback, so only the extra pays for the fee.
            guard value.beyond + card.creditsUsed < card.annualFee else { return nil }
            let others = context.availableCards.count > 1
            return FinancialInsight(id: id + "." + accountID, title: "Review \(card.name)'s annual fee",
                                    detail: "Estimated rewards on recorded activity in the last year was \(context.money(value.earned)), against a \(context.money(card.annualFee)) fee\(card.creditsUsed > 0 ? " and \(context.money(card.creditsUsed)) in credits you use" : "")." +
                                        (others ? " Your next-best card would have earned \(context.money(value.otherwise)) on the same purchases." : "") +
                                        " Other card benefits may add value.", evidence: value.purchases)
        }
    }
}
