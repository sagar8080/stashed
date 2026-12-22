import FinanceCore
import Foundation

/// Card terms that ship with the app. Nothing is looked up online: a lookup would tell a server which
/// cards someone holds. Each entry was read on the issuer's page on `checked`; a card whose terms
/// couldn't be read there in full is left out.
public struct CardTemplate: Identifiable, Sendable, Equatable {
    public struct Day: Sendable, Equatable {
        let year: Int, month: Int, day: Int
        func date(_ calendar: Calendar) -> Date? { calendar.date(from: DateComponents(year: year, month: month, day: day)) }
    }
    public struct Rule: Sendable, Equatable {
        let categories: [String]
        /// Percent.
        let rate: Decimal
        var from: Day?
        var through: Day?
        var needsActivation = false
        var included: [String] = []
        var excluded: [String] = []
        /// Draws from the card's shared limit.
        var isCapped = false
        /// The holder picks this rule's categories from `choices`.
        var isChoice = false
    }
    public struct Choice: Identifiable, Sendable, Equatable {
        public var id: String { name }
        public let name: String
        public let categories: [String]
    }

    public let id: String
    public let issuer: String
    public let name: String
    public let baseRate: Decimal
    let rules: [Rule]
    let cap: (amount: Decimal, period: EarningCap.Period)?
    public let choices: [Choice]
    public let annualFee: Decimal
    /// What the entry doesn't model, in plain words.
    public let notes: [String]
    public let source: URL
    let checked: Day

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    public func checkedOn(_ calendar: Calendar = .current) -> Date { checked.date(calendar) ?? .distantPast }

    /// Issuers change offers through the year, so terms older than three months ask to be checked again.
    public static func isStale(_ checked: Date?, asOf date: Date, calendar: Calendar = .current) -> Bool {
        guard let checked, let limit = calendar.date(byAdding: .month, value: 3, to: checked) else { return true }
        return date > limit
    }

    public func program(choice: Choice? = nil, calendar: Calendar = .current) -> CardProgram {
        let shared = cap.map { EarningCap(amount: $0.amount, period: $0.period) }
        let picked = choice ?? choices.first
        return CardProgram(rules: rules.map { rule in
            EarningRule(categories: rule.isChoice ? picked?.categories ?? [] : rule.categories, rate: rule.rate,
                        from: rule.from?.date(calendar), through: rule.through?.date(calendar), needsActivation: rule.needsActivation,
                        included: rule.included, excluded: rule.excluded, capID: rule.isCapped ? shared?.id : nil)
        }, caps: shared.map { [$0] } ?? [], catalogID: id, checkedOn: checkedOn(calendar))
    }
}

public enum CardCatalog {
    private static let december = CardTemplate.Day(year: 2026, month: 12, day: 21)
    private static let dining = ["Dining", "Coffee", "Delivery", "Food & Drink"]

    public static func template(_ id: String?) -> CardTemplate? { id.flatMap { id in all.first { $0.id == id } } }

    public static let all: [CardTemplate] = [
        CardTemplate(id: "boa.customized-cash", issuer: "Bank of America", name: "Customized Cash Rewards", baseRate: 1, rules: [
            .init(categories: [], rate: 3, isCapped: true, isChoice: true),
            .init(categories: ["Groceries"], rate: 2, included: ["Costco", "Sam's Club", "BJ's Wholesale"], isCapped: true)
        ], cap: (2500, .quarter), choices: [
            .init(name: "Gas and EV charging", categories: ["Gas"]),
            .init(name: "Online shopping", categories: ["Online Marketplaces", "Internet", "Phone", "Streaming"]),
            .init(name: "Dining", categories: dining),
            .init(name: "Travel", categories: ["Travel"]),
            .init(name: "Drug stores", categories: ["Pharmacy"]),
            .init(name: "Home improvement and furnishings", categories: ["Hardware", "Furniture"])
        ], annualFee: 0, notes: ["The 3% category pays 6% in the first year. Change that rate yourself if it applies.",
                                 "Purchases online at a store outside these categories aren’t recognized as online shopping.",
                                 "Preferred Rewards bonuses aren’t included."],
           source: URL(string: "https://www.bankofamerica.com/credit-cards/products/cash-back-credit-card/")!, checked: december),
        CardTemplate(id: "boa.unlimited-cash", issuer: "Bank of America", name: "Unlimited Cash Rewards", baseRate: 1.5, rules: [], cap: nil, choices: [],
                     annualFee: 0, notes: ["Preferred Rewards bonuses aren’t included."],
                     source: URL(string: "https://www.bankofamerica.com/credit-cards/products/unlimited-cash-back-credit-card/")!, checked: december),
        CardTemplate(id: "chase.freedom-flex", issuer: "Chase", name: "Freedom Flex", baseRate: 1, rules: [
            .init(categories: dining, rate: 3), .init(categories: ["Pharmacy"], rate: 3),
            .init(categories: ["Groceries", "Streaming"], rate: 5, from: .init(year: 2027, month: 1, day: 1), through: .init(year: 2027, month: 3, day: 31),
                  needsActivation: true, excluded: ["Walmart", "Target"], isCapped: true)
        ], cap: (1500, .quarter), choices: [], annualFee: 0, notes: ["Travel booked through Chase pays 5%, which bank records don’t show.",
                                                                     "Quarterly categories are listed for January to March 2027. Add later quarters when Chase announces them."],
           source: URL(string: "https://creditcards.chase.com/cash-back-credit-cards/freedom/flex")!, checked: december),
        CardTemplate(id: "chase.freedom-unlimited", issuer: "Chase", name: "Freedom Unlimited", baseRate: 1.5, rules: [
            .init(categories: dining, rate: 3), .init(categories: ["Pharmacy"], rate: 3)
        ], cap: nil, choices: [], annualFee: 0, notes: ["Travel booked through Chase pays 5%, which bank records don’t show."],
           source: URL(string: "https://creditcards.chase.com/cash-back-credit-cards/freedom/unlimited")!, checked: december),
        CardTemplate(id: "citi.double-cash", issuer: "Citi", name: "Double Cash", baseRate: 2, rules: [], cap: nil, choices: [], annualFee: 0,
                     notes: ["Pays 1% when you buy and 1% as you pay the bill.", "Some travel booked through Citi pays more, which bank records don’t show."],
                     source: URL(string: "https://www.citi.com/credit-cards/citi-double-cash-credit-card")!, checked: december),
        CardTemplate(id: "wellsfargo.active-cash", issuer: "Wells Fargo", name: "Active Cash", baseRate: 2, rules: [], cap: nil, choices: [], annualFee: 0,
                     notes: [], source: URL(string: "https://creditcards.wellsfargo.com/active-cash-credit-card/")!, checked: december),
        CardTemplate(id: "capitalone.quicksilver", issuer: "Capital One", name: "Quicksilver", baseRate: 1.5, rules: [], cap: nil, choices: [], annualFee: 0,
                     notes: ["Hotels and cars booked through Capital One pay 5%, which bank records don’t show."],
                     source: URL(string: "https://www.capitalone.com/credit-cards/quicksilver/")!, checked: december),
        CardTemplate(id: "capitalone.savor", issuer: "Capital One", name: "Savor", baseRate: 1, rules: [
            .init(categories: ["Groceries"], rate: 3, excluded: ["Walmart", "Target"]),
            .init(categories: dining + ["Entertainment", "Streaming"], rate: 3)
        ], cap: nil, choices: [], annualFee: 0, notes: ["Travel and tickets booked through Capital One pay more, which bank records don’t show.",
                                                        "Some entertainment, such as golf and college sports, doesn’t earn 3%."],
           source: URL(string: "https://www.capitalone.com/credit-cards/savor/")!, checked: december)
    ]
}
