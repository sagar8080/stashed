import Foundation
import FinanceCore

public struct RewardCard: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// Cashback per currency unit, e.g. 0.02 for two percent.
    public let baseRate: Decimal
    public let categoryRates: [String: Decimal]
    public let annualFee: Decimal
    public let terms: BonusTerms?
    /// Where the person moved categories between groups, so a bonus on a group follows those moves.
    public let placements: [String: String]

    public init(id: String, name: String, baseRate: Decimal, categoryRates: [String: Decimal] = [:], annualFee: Decimal = 0,
                terms: BonusTerms? = nil, placements: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.baseRate = baseRate
        self.categoryRates = categoryRates
        self.terms = terms
        self.annualFee = annualFee
        self.placements = placements
    }

    /// A rate on the category itself comes before a rate on its group, as in budgets.
    public func rate(for category: String) -> Decimal {
        let name = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = categoryRates.keys.sorted()
        let key = categoryRates[name] != nil ? name : names.first { $0.caseInsensitiveCompare(name) == .orderedSame }
            ?? names.first { CategoryCatalog.covers($0, category: name, placements: placements) }
        let rate = key.flatMap { categoryRates[$0] } ?? baseRate
        return min(1, max(0, rate))
    }

    func eligible(_ category: String, _ date: Date, _ calendar: Calendar) -> Bool {
        if let start = terms?.from, calendar.startOfDay(for: date) < calendar.startOfDay(for: start) { return false }
        if let end = terms?.through, calendar.startOfDay(for: date) > calendar.startOfDay(for: end) { return false }
        return rate(for: category) != baseRate
    }

    func cashback(on amount: Decimal, category: String, fractionDigits: Int, date: Date, used: Decimal, calendar: Calendar) -> Decimal {
        let available = terms?.monthlySpendCap.map { max(0, $0 - used) } ?? abs(amount)
        let bonus = eligible(category, date, calendar) ? min(abs(amount), available) * (amount < 0 ? -1 : 1) : 0
        var exact = bonus * rate(for: category) + (amount - bonus) * min(1, max(0, baseRate))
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
    public static func rankedCards(amount: Decimal, category: String, cards: [RewardCard], fractionDigits: Int = 2, date: Date = Date(), used: [String:Decimal] = [:], calendar: Calendar = .current) -> [PurchaseReward] {
        guard amount > 0 else { return [] }
        return cards.map { card in
            PurchaseReward(card: card, reward: card.cashback(on: amount, category: category, fractionDigits: fractionDigits, date: date, used: used[card.id] ?? 0, calendar: calendar))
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
    public func recordedRewards(on rows: [LedgerTransaction], accountID: String, fractionDigits: Int, calendar: Calendar = .current) -> [RecordedReward] {
        var usage = [Date:Decimal]()
        let ordered = terms?.monthlySpendCap == nil ? Array(rows.indices) : rows.indices.sorted {
            rows[$0].date == rows[$1].date ? rows[$0].id < rows[$1].id : rows[$0].date < rows[$1].date
        }
        var results = [Int:RecordedReward]()
        for index in ordered {
            let row = rows[index]
            let key = SpendingCategory.key(row.category)
            guard row.accountID == accountID, !row.isPending, row.amount != 0,
                  row.contributesToEarningsOrSpending, !CashTotals.isIncome(row),
                  !["income", "salary", "payroll", "investment income", "cash advance", "cash advances"].contains(key),
                  !ProblemFinder.feeCategories.contains(key),
                  // A statement credit is not a purchase returned: it takes no cashback back.
                  key != "card credit",
                  row.amount < 0 || !SpendingCategory.isIncome(key) else { continue }
            let month = calendar.dateInterval(of: .month, for: row.date)?.start ?? row.date
            let used = usage[month, default: 0]
            let reward = cashback(on: -row.amount, category: key, fractionDigits: fractionDigits,
                                  date: row.date, used: row.amount > 0 ? 0 : used, calendar: calendar)
            if row.amount < 0 && eligible(key, row.date, calendar) { usage[month] = used - row.amount }
            results[index] = RecordedReward(transaction: row, reward: reward)
        }
        return rows.indices.compactMap { results[$0] }
    }
}

extension RewardCard {
    public func bonusSpend(_ rows: [LedgerTransaction], accountID: String, asOf: Date, calendar: Calendar = .current) -> Decimal {
        guard terms?.monthlySpendCap != nil, let start = calendar.dateInterval(of: .month, for: asOf)?.start else { return 0 }
        let purchases = rows.filter { $0.date >= start && $0.date <= asOf && $0.amount < 0 && eligible($0.category,$0.date,calendar) }
        return recordedRewards(on: purchases, accountID: accountID, fractionDigits: 2, calendar: calendar)
            .reduce(Decimal.zero) { $0 - $1.transaction.amount }
    }
}

extension PurchaseOptimizer {
    /// Replay transactions in time order with a separate monthly budget for each card.
    /// Reverse refunds at the best eligible rate without replenishing the cap. Use complete calendar months of input,
    /// including the part before the requested range so early purchases use the cap.
    public static func comparison(rows: [LedgerTransaction], linked: [String:RewardCard], cards: [RewardCard],
                                  from start: Date, through end: Date, calendar: Calendar, digits: Int) -> (Decimal,[LedgerTransaction]) {
        guard cards.count > 1, let month = calendar.dateInterval(of: .month, for: start)?.start else { return (0,[]) }
        let grouped = Dictionary(grouping: rows.filter { $0.date >= month && $0.date <= end }, by: \.accountID)
        var activity = [RecordedReward]()
        for (id, card) in linked {
            activity += card.recordedRewards(on: grouped[id] ?? [], accountID: id, fractionDigits: digits, calendar: calendar)
        }
        var usage = [Date:[String:Decimal]](), gain = Decimal.zero, evidence = [LedgerTransaction]()
        for record in activity.sorted(by: {
            let a = $0.transaction, b = $1.transaction
            return (a.date,a.accountID,a.id) < (b.date,b.accountID,b.id)
        }) {
            let row = record.transaction
            if row.amount > 0, row.date >= start,
               let reversal = rankedCards(amount: row.amount, category: row.category, cards: cards, fractionDigits: digits,
                                          date: row.date, calendar: calendar).first {
                let delta = -reversal.reward - record.reward
                if delta != 0 { gain += delta; evidence.append(row) }
                continue
            }
            guard row.amount < 0, let month = calendar.dateInterval(of: .month, for: row.date)?.start else { continue }
            let chosen: RewardCard
            if row.date < start, let card = linked[row.accountID] { chosen = card }
            else {
                guard let best = rankedCards(amount: -row.amount, category: row.category, cards: cards, fractionDigits: digits,
                                             date: row.date, used: usage[month] ?? [:], calendar: calendar).first else { continue }
                chosen = best.card
                if best.reward != record.reward {
                    gain += best.reward - record.reward
                    evidence.append(row)
                }
            }
            if chosen.eligible(row.category, row.date, calendar) {
                usage[month,default:[:]][chosen.id,default:0] -= row.amount
            }
        }
        return (max(0,gain),evidence)
    }
}
