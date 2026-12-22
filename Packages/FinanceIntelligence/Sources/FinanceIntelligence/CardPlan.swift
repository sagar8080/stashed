import FinanceCore
import Foundation

/// Which card to use for what, what the past year earned and missed, and whether each card is worth keeping.
/// Every figure comes from posted transactions and the terms saved for each card.
public struct CardPlan: Sendable {
    /// The best card for one category today, with limits already used taken into account.
    public struct Pick: Sendable, Equatable, Identifiable {
        public var id: String { category }
        public let category: String
        public let card: String
        /// Rewards per currency unit on the next purchase.
        public let rate: Decimal
        public let rule: EarningRule?
        /// Card purchases in this category over the period.
        public let spent: Decimal
    }

    /// How much of a spending limit is used in the current month, quarter or year.
    public struct Limit: Sendable, Equatable, Identifiable {
        public var id: String { card + cap.id.uuidString }
        public let card: String
        public let cap: EarningCap
        public let used: Decimal
        /// The last day of the current period.
        public let lastDay: Date
        public var left: Decimal { max(0, cap.amount - used) }
        public var share: Decimal { cap.amount > 0 ? used / cap.amount : 1 }
    }

    /// Purchases less refunds on linked cards in one category.
    public struct CategoryResult: Sendable, Equatable, Identifiable {
        public var id: String { SpendingCategory.key(category) }
        public let category: String
        public let spent: Decimal
        public let earned: Decimal
        public let missed: Decimal
        public let rows: [LedgerTransaction]
    }

    public enum Advice: Sendable, Equatable {
        /// No account is linked, so there is nothing to judge.
        case unlinked
        /// It has a fee and less than a year of records to weigh it against.
        case tooEarly(since: Date?)
        case keepNoFee
        /// Its extra rewards and the credits used cover the fee.
        case keep
        /// It earns something extra, but less than its fee.
        case downgrade
        /// Another card held would have earned as much without it.
        case cancel
    }

    public struct Review: Sendable, Identifiable {
        public var id: String { card.id }
        public let card: RewardCard
        public let value: CardValue?
        public let advice: Advice
        public let check: CashbackCheck?
    }

    public enum Reminder: Sendable, Equatable, Identifiable {
        case limit(Limit)
        case activate(card: String, rule: EarningRule)
        case fee(card: String, amount: Decimal, due: Date)
        /// Credits with something left that end on the same day.
        case credits(card: String, [CardCredits.Status], last: Date)
        /// A welcome bonus that spending so far won't reach.
        case bonus(card: String, CardCredits.Bonus)

        public var id: String {
            switch self {
            case .limit(let limit): "limit." + limit.id
            case .activate(let card, let rule): "activate." + card + rule.id.uuidString
            case .fee(let card, _, _): "fee." + card
            case .credits(let card, _, let last): "credits." + card + String(Int(last.timeIntervalSinceReferenceDate))
            case .bonus(let card, _): "bonus." + card
            }
        }
    }

    public let from: Date
    public let through: Date
    public let cards: [RewardCard]
    /// Categories where one card beats the best everyday rate, by spending.
    public let picks: [Pick]
    /// The card for everything else.
    public let everythingElse: Pick?
    public let limits: [Limit]
    public let categories: [CategoryResult]
    public let reviews: [Review]
    public let reminders: [Reminder]
    /// Each card's credits and welcome bonus.
    public let credits: [CardCredits]
    public let usage: CapUsage
    /// Purchases on every credit account in the period, linked to a card's terms or not.
    public let cardSpending: Decimal
    /// The categories behind `cardSpending`, largest first.
    public let topCategories: [String]
    /// Rewards payouts that could belong to more than one card.
    public let unmatchedPayouts: [LedgerTransaction]

    public var earned: Decimal { categories.reduce(0) { $0 + $1.earned } }
    /// Never negative: a refund can take back more on the best card than on the one used.
    public var missed: Decimal { max(0, categories.reduce(0) { $0 + $1.missed }) }

    /// - Parameters:
    ///   - fees: the next known fee date for each card, by card ID.
    ///   - credits: each card's credits, whose use in the last 12 months counts against its fee.
    public init(analytics: LedgerAnalytics, cards held: [RewardCard], linked links: [String: RewardCard], fees: [String: Date] = [:],
                credits: [CardCredits] = [], through end: Date, digits: Int) {
        let used = Dictionary(credits.map { ($0.card, $0.use.amount) }, uniquingKeysWith: { first, _ in first })
        let cards = held.map { card in used[card.id].map(card.crediting) ?? card }
        let linked = links.mapValues { card in used[card.id].map(card.crediting) ?? card }
        let calendar = analytics.calendar, today = calendar.startOfDay(for: end)
        let start = calendar.date(byAdding: .day, value: 1, to: calendar.date(byAdding: .year, value: -1, to: today) ?? today) ?? today
        let accounts = analytics.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(analytics.currency) == .orderedSame }
        let ids = Set(accounts.map(\.id)), credit = Set(accounts.filter { $0.kind == .credit }.map(\.id))
        let rows = analytics.snapshot.transactions.filter { ids.contains($0.accountID) && !$0.isPending && $0.date <= end }
        let recent = rows.filter { $0.date >= start }
        from = start
        through = end
        self.cards = cards
        self.credits = credits

        var usage = CapUsage()
        for (account, card) in linked { usage.add(card.capUsage(rows, accountID: account, calendar: calendar)) }
        self.usage = usage

        // Only categories already paid by card: rent from checking can't move to one.
        let purchases = recent.filter { credit.contains($0.accountID) && $0.amount < 0 && RewardCard.earns($0) }
        let byCategory = Dictionary(grouping: purchases) { SpendingCategory.key($0.category) }
        var spending: [(name: String, spent: Decimal)] = []
        for rows in byCategory.values {
            let spent: Decimal = rows.reduce(Decimal.zero) { $0 - $1.amount }
            spending.append((name: rows[0].category, spent: spent))
        }
        spending.sort { $0.spent == $1.spent ? $0.name < $1.name : $0.spent > $1.spent }
        cardSpending = spending.reduce(Decimal.zero) { $0 + $1.spent }
        topCategories = spending.map { $0.name }

        func best(_ category: String, spent: Decimal) -> Pick? {
            // One unit of spending gives the rate the next purchase starts at.
            PurchaseOptimizer.rankedCards(amount: 1, category: category, cards: cards, fractionDigits: 9, date: end, usage: usage, calendar: calendar).first
                .map { Pick(category: category, card: $0.id, rate: $0.reward, rule: $0.earning.rule, spent: spent) }
        }
        let other = best("", spent: 0)
        everythingElse = other
        picks = spending.compactMap { best($0.name, spent: $0.spent) }.filter { $0.rate > (other?.rate ?? 0) }

        limits = cards.flatMap { card in
            card.caps.filter { cap in card.rules.contains { $0.capID == cap.id && $0.isInEffect(on: end, calendar: calendar) } }.map { cap in
                let next = cap.period.end(containing: end, calendar: calendar)
                return Limit(card: card.id, cap: cap, used: usage.spent(on: cap, card: card.id, at: end, calendar: calendar),
                             lastDay: calendar.date(byAdding: .day, value: -1, to: next) ?? next)
            }
        }

        let choices = PurchaseOptimizer.choices(rows: rows, linked: linked, cards: cards, from: start, through: end, calendar: calendar, digits: digits)
        var results: [CategoryResult] = []
        for group in Dictionary(grouping: choices, by: { SpendingCategory.key($0.transaction.category) }).values {
            let entries: [LedgerTransaction] = group.map { $0.transaction }
            let spent: Decimal = entries.reduce(Decimal.zero) { $0 - $1.amount }
            let earned: Decimal = group.reduce(Decimal.zero) { $0 + $1.earned }
            let missed: Decimal = group.reduce(Decimal.zero) { $0 + $1.missed }
            results.append(CategoryResult(category: entries[0].category, spent: spent, earned: earned, missed: missed,
                                          rows: entries.sorted { ($0.date, $0.id) > ($1.date, $1.id) }))
        }
        categories = results.sorted { $0.spent == $1.spent ? $0.category < $1.category : $0.spent > $1.spent }

        let payouts = CashbackDeposits.find(in: recent, accounts: accounts, linked: linked)
        unmatchedPayouts = payouts.filter { $0.card == nil }.map(\.transaction)
        reviews = cards.map { card in
            guard let account = linked.first(where: { $0.value.id == card.id })?.key else {
                return Review(card: card, value: nil, advice: .unlinked, check: nil)
            }
            let value = PurchaseOptimizer.value(of: card, rows: rows, linked: linked, cards: cards, from: start, through: end, calendar: calendar, digits: digits)
            let paid = payouts.filter { $0.card == card.id }.map(\.transaction)
            let first = rows.lazy.filter { $0.accountID == account }.map(\.date).min()
            let advice: Advice
            if card.annualFee <= 0 { advice = .keepNoFee }
            else if first.map({ calendar.startOfDay(for: $0) > start }) ?? true { advice = .tooEarly(since: first) }
            else if value.beyond + card.creditsUsed >= card.annualFee { advice = .keep }
            else { advice = value.beyond > 0 ? .downgrade : .cancel }
            return Review(card: card, value: value, advice: advice,
                          // Points are redeemed when the person likes, so a payout says nothing about a year's estimate.
                          check: paid.isEmpty || card.pointValue != nil ? nil : CashbackCheck(estimated: value.earned, payouts: paid))
        }

        let soon = calendar.date(byAdding: .day, value: 14, to: today) ?? today
        let month = calendar.date(byAdding: .day, value: 30, to: today) ?? today
        var reminders = limits.filter { $0.share >= Decimal(8) / 10 }.map(Reminder.limit)
        for card in cards {
            for rule in card.rules where rule.needsActivation && !rule.isActivated {
                // From two weeks before it starts until it ends.
                let begun = rule.from.map { calendar.startOfDay(for: $0) <= soon } ?? true
                let ended = rule.through.map { calendar.startOfDay(for: $0) < today } ?? false
                if begun && !ended { reminders.append(.activate(card: card.id, rule: rule)) }
            }
            if card.annualFee > 0, let due = fees[card.id].flatMap({ Self.next($0, after: today, calendar: calendar) }), due <= month {
                reminders.append(.fee(card: card.id, amount: card.annualFee, due: due))
            }
        }
        for item in credits {
            if let bonus = item.bonus, bonus.isAtRisk { reminders.append(.bonus(card: item.card, bonus)) }
            let ending = Dictionary(grouping: item.statuses.filter { $0.isExpiring(on: today, calendar: calendar) }) { $0.lastDay ?? today }
            for last in ending.keys.sorted() { reminders.append(.credits(card: item.card, ending[last] ?? [], last: last)) }
        }
        self.reminders = reminders
    }

    /// The first anniversary of a date that hasn't passed.
    static func next(_ date: Date, after today: Date, calendar: Calendar) -> Date? {
        let day = calendar.startOfDay(for: date)
        if day >= today { return day }
        let years = calendar.dateComponents([.year], from: day, to: today).year ?? 0
        return [years, years + 1].lazy.compactMap { calendar.date(byAdding: .year, value: $0, to: day) }.first { $0 >= today }
    }
}
