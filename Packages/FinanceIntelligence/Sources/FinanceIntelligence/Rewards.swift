import Foundation
import FinanceCore

public struct RewardCard: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// Cashback per currency unit, e.g. 0.02 for two percent. Rates in `rules` use the same unit.
    public let baseRate: Decimal
    public let rules: [EarningRule]
    public let caps: [EarningCap]
    public let annualFee: Decimal
    /// Where the person moved categories between groups, so a bonus on a group follows those moves.
    public let placements: [String: String]
    /// Cents a point is worth, when the rates came from points. Every figure is then an estimate.
    public let pointValue: Decimal?
    /// Yearly credits the person says they use.
    public let creditsUsed: Decimal

    public init(id: String, name: String, baseRate: Decimal, rules: [EarningRule], caps: [EarningCap] = [], annualFee: Decimal = 0,
                placements: [String: String] = [:], pointValue: Decimal? = nil, creditsUsed: Decimal = 0) {
        self.id = id
        self.name = name
        self.baseRate = min(1, max(0, baseRate))
        self.rules = rules.map { rule in
            var rule = rule
            rule.rate = min(1, max(0, rule.rate))
            return rule
        }
        self.caps = caps
        self.annualFee = annualFee
        self.placements = placements
        self.pointValue = pointValue
        self.creditsUsed = max(0, creditsUsed)
    }

    /// Points per currency unit behind a rate, or nil on a cashback card.
    public func points(for rate: Decimal) -> Decimal? { pointValue.flatMap { $0 > 0 ? rate * 100 / $0 : nil } }

    /// One rate per category, all sharing one monthly limit and one set of dates.
    public init(id: String, name: String, baseRate: Decimal, categoryRates: [String: Decimal] = [:], annualFee: Decimal = 0,
                terms: BonusTerms? = nil, placements: [String: String] = [:]) {
        func fixed(_ number: Int) -> UUID { UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(number / 256 % 256), UInt8(number % 256))) }
        let cap = terms?.monthlySpendCap.map { EarningCap(id: fixed(0), amount: $0, period: .month) }
        self.init(id: id, name: name, baseRate: baseRate, rules: categoryRates.keys.sorted().enumerated().map { offset, key in
            EarningRule(id: fixed(offset + 1), categories: [key], rate: categoryRates[key] ?? baseRate, from: terms?.from, through: terms?.through, capID: cap?.id)
        }, caps: cap.map { [$0] } ?? [], annualFee: annualFee, placements: placements)
    }

    /// The best rate for a category, ignoring dates and limits.
    public func rate(for category: String) -> Decimal {
        ranked(rules.filter { matches($0, category: category, merchant: "") }).first?.rate ?? baseRate
    }

    private func matches(_ rule: EarningRule, category: String, merchant: String) -> Bool {
        if rule.excluded.contains(where: { MerchantRule.names($0, merchant) }) { return false }
        if rule.included.contains(where: { MerchantRule.names($0, merchant) }) { return true }
        if rule.categories.isEmpty { return rule.included.isEmpty }
        return rule.categories.contains { CategoryCatalog.covers($0, category: category, placements: placements) }
    }

    /// Best rate first. A rule that pays less than the base rate only counts when nothing better applies.
    private func ranked(_ matching: [EarningRule]) -> [EarningRule] {
        let ordered = matching.sorted { $0.rate == $1.rate ? $0.id.uuidString < $1.id.uuidString : $0.rate > $1.rate }
        let better = ordered.filter { $0.rate > baseRate }
        return better.isEmpty ? Array(ordered.prefix(1)) : better
    }

    /// What a purchase earns. Spending over a rule's limit moves to the next rule that covers it, then to the base rate.
    /// Pass a negative amount for a refund: it takes back the best rate and leaves limits alone.
    public func earn(on amount: Decimal, category: String, merchant: String, date: Date, usage: CapUsage = .init(),
                     fractionDigits: Int, calendar: Calendar = .current) -> RewardEarning {
        var left = abs(amount), exact = Decimal.zero, spent = CapUsage()
        var used: EarningRule?
        for rule in ranked(rules.filter { $0.isInEffect(on: date, calendar: calendar) && matches($0, category: category, merchant: merchant) }) where left > 0 {
            var part = left
            if let cap = rule.capID.flatMap({ id in caps.first { $0.id == id } }) {
                let key = CapUsage.Key(card: id, cap: cap.id, start: cap.period.start(containing: date, calendar: calendar))
                part = min(left, max(0, cap.amount - usage[key] - spent[key]))
                spent[key] += part
            }
            guard part > 0 else { continue }
            if used == nil { used = rule }
            exact += part * rule.rate
            left -= part
        }
        exact += left * baseRate
        if amount < 0 { exact.negate() }
        var rounded: Decimal = 0
        NSDecimalRound(&rounded, &exact, min(9, max(0, fractionDigits)), .plain)
        return RewardEarning(reward: rounded, rule: used, spent: amount > 0 ? spent : .init())
    }

    /// The first day whose purchases can affect a limit on `date`.
    public func historyStart(for date: Date, calendar: Calendar = .current) -> Date {
        (caps.map { $0.period.start(containing: date, calendar: calendar) } +
            [EarningCap.Period.month.start(containing: date, calendar: calendar)]).min() ?? date
    }
}

/// Finds a merchant the person or a catalog named inside a bank's text: "Walmart" matches "WAL-MART #1234 AUSTIN TX".
enum MerchantRule {
    /// Short forms banks print in place of the full name.
    private static let shortForms = ["amazon": ["AMZN"], "wholefoods": ["WHOLEFDS"], "southwestairlines": ["SOUTHWES"],
                                     "deltaairlines": ["DELTA AIR"], "americanairlines": ["AMERICAN AIR"]]

    static func names(_ name: String, _ merchant: String) -> Bool {
        let key = name.lowercased().filter(\.isLetter)
        return starts(name, merchant) || (shortForms[key] ?? []).contains { starts($0, merchant) }
    }

    private static func starts(_ name: String, _ merchant: String) -> Bool {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
                .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        }
        let wanted = words(name).joined()
        guard !wanted.isEmpty, !merchant.isEmpty else { return false }
        var prefix = ""
        for word in words(MerchantName.key(merchant)) {
            prefix += word
            if prefix == wanted { return true }
            if prefix.count > wanted.count { return false }
        }
        return false
    }
}

/// Spending counted against each card's limits, by period.
public struct CapUsage: Sendable, Equatable {
    public struct Key: Hashable, Sendable {
        public let card: String
        public let cap: UUID
        public let start: Date
    }
    private var amounts: [Key: Decimal] = [:]
    public init() {}

    public subscript(key: Key) -> Decimal {
        get { amounts[key] ?? 0 }
        set { amounts[key] = newValue }
    }
    public mutating func add(_ other: CapUsage) { amounts.merge(other.amounts, uniquingKeysWith: +) }

    public func spent(on cap: EarningCap, card: String, at date: Date, calendar: Calendar = .current) -> Decimal {
        self[Key(card: card, cap: cap.id, start: cap.period.start(containing: date, calendar: calendar))]
    }
}

public struct RewardEarning: Sendable, Equatable {
    public let reward: Decimal
    /// The best rule that applied. Nil when only the base rate did.
    public let rule: EarningRule?
    public let spent: CapUsage
}

public struct PurchaseReward: Sendable, Equatable, Identifiable {
    public var id: String { card.id }
    public let card: RewardCard
    public let reward: Decimal
    public let earning: RewardEarning
}

public enum PurchaseOptimizer {
    /// Computes standalone cashback on a purchase from the terms the person recorded for their cards.
    public static func rankedCards(amount: Decimal, category: String, merchant: String = "", cards: [RewardCard], fractionDigits: Int = 2,
                                   date: Date = Date(), usage: CapUsage = .init(), calendar: Calendar = .current) -> [PurchaseReward] {
        guard amount > 0 else { return [] }
        return cards.map { card in
            let earning = card.earn(on: amount, category: category, merchant: merchant, date: date, usage: usage,
                                    fractionDigits: fractionDigits, calendar: calendar)
            return PurchaseReward(card: card, reward: earning.reward, earning: earning)
        }.sorted { a, b in
            if a.reward != b.reward { return a.reward > b.reward }
            // Cash is certain and a point's value is an estimate, so cash wins a tie.
            if (a.card.pointValue == nil) != (b.card.pointValue == nil) { return a.card.pointValue == nil }
            return (a.card.name, a.card.id) < (b.card.name, b.card.id)
        }
    }
}

/// Cashback uses individually rounded eligible purchases and category-tagged refunds.
/// Exclude transfers, card payments, income, fees and cash advances.
public struct RecordedReward: Sendable, Equatable {
    public let transaction: LedgerTransaction
    public let reward: Decimal
    public let rule: EarningRule?
}

extension RewardCard {
    static func earns(_ row: LedgerTransaction) -> Bool {
        let key = SpendingCategory.key(row.category)
        return !row.isPending && row.amount != 0 && row.contributesToEarningsOrSpending && !CashTotals.isIncome(row) &&
            !["income", "salary", "payroll", "investment income", "cash advance", "cash advances"].contains(key) &&
            !ProblemFinder.feeCategories.contains(key) &&
            // A statement credit is not a purchase returned: it takes no cashback back.
            key != "card credit" && (row.amount < 0 || !SpendingCategory.isIncome(key))
    }

    /// Replays purchases in posting order. Give rows from `historyStart(for:)` so earlier spending counts toward limits.
    public func recordedRewards(on rows: [LedgerTransaction], accountID: String, fractionDigits: Int, calendar: Calendar = .current) -> [RecordedReward] {
        replay(rows, accountID: accountID, fractionDigits: fractionDigits, calendar: calendar).rewards
    }

    /// How much of each limit posted purchases have used.
    public func capUsage(_ rows: [LedgerTransaction], accountID: String, calendar: Calendar = .current) -> CapUsage {
        caps.isEmpty ? .init() : replay(rows, accountID: accountID, fractionDigits: 2, calendar: calendar).usage
    }

    private func replay(_ rows: [LedgerTransaction], accountID: String, fractionDigits: Int, calendar: Calendar) -> (rewards: [RecordedReward], usage: CapUsage) {
        var usage = CapUsage()
        let ordered = caps.isEmpty ? Array(rows.indices) : rows.indices.sorted {
            rows[$0].date == rows[$1].date ? rows[$0].id < rows[$1].id : rows[$0].date < rows[$1].date
        }
        var results = [Int: RecordedReward]()
        for index in ordered where rows[index].accountID == accountID && Self.earns(rows[index]) {
            let row = rows[index]
            let earning = earn(on: -row.amount, category: row.category, merchant: row.merchant, date: row.date,
                               usage: row.amount > 0 ? .init() : usage, fractionDigits: fractionDigits, calendar: calendar)
            usage.add(earning.spent)
            results[index] = RecordedReward(transaction: row, reward: earning.reward, rule: earning.rule)
        }
        return (rows.indices.compactMap { results[$0] }, usage)
    }
}

/// One purchase or refund, with what it earned and what the best card held would have earned.
public struct RewardChoice: Sendable, Equatable {
    public let transaction: LedgerTransaction
    public let earned: Decimal
    public let best: Decimal
    public let bestCard: String
    public var missed: Decimal { best - earned }
}

/// What a card earned beyond what the person's other cards would have on the same purchases.
public struct CardValue: Sendable, Equatable {
    public let earned: Decimal
    /// The same purchases on the best other card, or zero with no other card.
    public let otherwise: Decimal
    public let purchases: [LedgerTransaction]
    public var beyond: Decimal { earned - otherwise }
}

extension PurchaseOptimizer {
    /// Replay transactions in time order with a separate limit for each card.
    /// Reverse refunds at the best eligible rate without replenishing the cap. Give rows from the earliest
    /// `historyStart(for:)`, so purchases before the requested range use up limits.
    public static func choices(rows: [LedgerTransaction], linked: [String: RewardCard], cards: [RewardCard],
                               from start: Date, through end: Date, calendar: Calendar, digits: Int) -> [RewardChoice] {
        guard !cards.isEmpty else { return [] }
        let first = historyStart(for: start, cards: cards + Array(linked.values), calendar: calendar)
        var usage = CapUsage(), result = [RewardChoice]()
        for record in replay(rows.filter { $0.date >= first && $0.date <= end }, linked: linked, calendar: calendar, digits: digits) {
            let row = record.transaction
            if row.amount > 0 {
                guard row.date >= start,
                      let reversal = rankedCards(amount: row.amount, category: row.category, merchant: row.merchant, cards: cards,
                                                 fractionDigits: digits, date: row.date, calendar: calendar).first else { continue }
                result.append(RewardChoice(transaction: row, earned: record.reward, best: -reversal.reward, bestCard: reversal.id))
                continue
            }
            if row.date < start {
                guard let card = linked[row.accountID] else { continue }
                usage.add(card.earn(on: -row.amount, category: row.category, merchant: row.merchant, date: row.date, usage: usage,
                                    fractionDigits: digits, calendar: calendar).spent)
                continue
            }
            guard let best = rankedCards(amount: -row.amount, category: row.category, merchant: row.merchant, cards: cards,
                                         fractionDigits: digits, date: row.date, usage: usage, calendar: calendar).first else { continue }
            usage.add(best.earning.spent)
            result.append(RewardChoice(transaction: row, earned: record.reward, best: best.reward, bestCard: best.id))
        }
        return result
    }

    /// The cashback missed by not using the best card each time, and the entries behind it.
    public static func comparison(rows: [LedgerTransaction], linked: [String: RewardCard], cards: [RewardCard],
                                  from start: Date, through end: Date, calendar: Calendar, digits: Int) -> (Decimal, [LedgerTransaction]) {
        guard cards.count > 1 else { return (0, []) }
        let different = choices(rows: rows, linked: linked, cards: cards, from: start, through: end, calendar: calendar, digits: digits)
            .filter { $0.missed != 0 }
        return (max(0, different.reduce(0) { $0 + $1.missed }), different.map(\.transaction))
    }

    /// What keeping one card was worth: its cashback less what the best other card would have paid for the same
    /// purchases, counting what those cards' own purchases already used of their limits.
    public static func value(of card: RewardCard, rows: [LedgerTransaction], linked: [String: RewardCard], cards: [RewardCard],
                             from start: Date, through end: Date, calendar: Calendar, digits: Int) -> CardValue {
        let others = cards.filter { $0.id != card.id }
        let first = historyStart(for: start, cards: cards + [card], calendar: calendar)
        var usage = CapUsage(), earned = Decimal.zero, otherwise = Decimal.zero, purchases = [LedgerTransaction]()
        for record in replay(rows.filter { $0.date >= first && $0.date <= end }, linked: linked, calendar: calendar, digits: digits) {
            let row = record.transaction
            guard let holder = linked[row.accountID] else { continue }
            if holder.id != card.id {
                guard row.amount < 0 else { continue }
                usage.add(holder.earn(on: -row.amount, category: row.category, merchant: row.merchant, date: row.date, usage: usage,
                                      fractionDigits: digits, calendar: calendar).spent)
                continue
            }
            let refund = row.amount > 0
            let next = rankedCards(amount: abs(row.amount), category: row.category, merchant: row.merchant, cards: others, fractionDigits: digits,
                                   date: row.date, usage: refund ? .init() : usage, calendar: calendar).first
            if !refund, let next { usage.add(next.earning.spent) }
            guard row.date >= start else { continue }
            earned += record.reward
            otherwise += (next?.reward ?? 0) * (refund ? -1 : 1)
            purchases.append(row)
        }
        return CardValue(earned: earned, otherwise: otherwise, purchases: purchases)
    }

    public static func historyStart(for date: Date, cards: [RewardCard], calendar: Calendar = .current) -> Date {
        cards.map { $0.historyStart(for: date, calendar: calendar) }.min() ?? EarningCap.Period.month.start(containing: date, calendar: calendar)
    }

    private static func replay(_ rows: [LedgerTransaction], linked: [String: RewardCard], calendar: Calendar, digits: Int) -> [RecordedReward] {
        let grouped = Dictionary(grouping: rows, by: \.accountID)
        return linked.flatMap { id, card in
            card.recordedRewards(on: grouped[id] ?? [], accountID: id, fractionDigits: digits, calendar: calendar)
        }.sorted {
            let a = $0.transaction, b = $1.transaction
            return (a.date, a.accountID, a.id) < (b.date, b.accountID, b.id)
        }
    }
}
