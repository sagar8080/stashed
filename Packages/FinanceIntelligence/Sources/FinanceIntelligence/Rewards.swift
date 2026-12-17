import Foundation
import FinanceCore

public struct RewardCard: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// Cashback per currency unit, e.g. 0.02 for two percent.
    public let baseRate: Decimal
    public let categoryRates: [String: Decimal]
    public let annualFee: Decimal

    public init(id: String, name: String, baseRate: Decimal, categoryRates: [String: Decimal] = [:], annualFee: Decimal = 0) {
        self.id = id
        self.name = name
        self.baseRate = baseRate
        self.categoryRates = categoryRates
        self.annualFee = annualFee
    }

    public func rate(for category: String) -> Decimal {
        let name = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = categoryRates[name] != nil ? name : categoryRates.keys.sorted().first { $0.caseInsensitiveCompare(name) == .orderedSame }
        let rate = key.flatMap { categoryRates[$0] } ?? baseRate
        return min(1, max(0, rate))
    }

    func cashback(on amount: Decimal, category: String, fractionDigits: Int) -> Decimal {
        var exact = amount * rate(for: category)
        var rounded: Decimal = 0
        NSDecimalRound(&rounded, &exact, min(9, max(0, fractionDigits)), .plain)
        return rounded
    }
}

public struct PurchaseReward: Sendable, Equatable, Identifiable {
    public var id: String { card.id }
    public let card: RewardCard
    public let reward: Decimal
}

public enum PurchaseOptimizer {
    /// Computes standalone cashback on a purchase. Rates belong to the user's
    /// active cards, with any issuer-specific promotions already applied.
    public static func rankedCards(amount: Decimal, category: String, cards: [RewardCard], fractionDigits: Int = 2) -> [PurchaseReward] {
        guard amount > 0 else { return [] }
        return cards.map { card in
            PurchaseReward(card: card, reward: card.cashback(on: amount, category: category, fractionDigits: fractionDigits))
        }.sorted { $0.reward == $1.reward ? $0.card.id < $1.card.id : $0.reward > $1.reward }
    }
}

/// Cashback uses individually rounded eligible purchases and category-tagged refunds.
/// Exclude transfers, card payments, income, fees and cash advances.
public struct RecordedReward: Sendable, Equatable {
    public let transaction: LedgerTransaction
    public let reward: Decimal
}

extension RewardCard {
    public func recordedRewards(on rows: [LedgerTransaction], accountID: String, fractionDigits: Int) -> [RecordedReward] {
        rows.compactMap { row in
            let key = SpendingCategory.key(row.category)
            guard row.accountID == accountID, !row.isPending, row.amount != 0,
                  row.contributesToEarningsOrSpending, !CashTotals.isIncome(row),
                  !["income", "salary", "payroll", "investment income", "cash advance", "cash advances"].contains(key),
                  !ProblemFinder.feeCategories.contains(key),
                  // A statement credit is not a purchase returned: it takes no cashback back.
                  key != "card credit",
                  row.amount < 0 || !SpendingCategory.isIncome(key) else { return nil }
            return RecordedReward(transaction: row, reward: cashback(on: -row.amount, category: key, fractionDigits: fractionDigits))
        }
    }
}
