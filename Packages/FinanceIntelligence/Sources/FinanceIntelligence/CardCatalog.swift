import FinanceCore
import Foundation

/// Card terms that ship with the app. Nothing is looked up online: a lookup would tell a server which
/// cards someone holds. Each entry was read on the issuer's page on `checked`. What that page didn't state,
/// such as a fee or what a point is worth, is left nil for the person to fill in, never guessed.
public struct CardTemplate: Identifiable, Sendable, Equatable {
    public struct Day: Sendable, Equatable {
        let year: Int, month: Int, day: Int
        init(_ year: Int, _ month: Int, _ day: Int) { self.year = year; self.month = month; self.day = day }
        func date(_ calendar: Calendar) -> Date? { calendar.date(from: DateComponents(year: year, month: month, day: day)) }
    }
    public struct Rule: Sendable, Equatable {
        /// Percent, or points per dollar.
        let rate: Decimal
        /// The bonus in a few words.
        let label: String
        let categories: [String]
        var from: Day?
        var through: Day?
        var needsActivation = false
        var included: [String] = []
        var excluded: [String] = []
        /// The card's limit it draws from, by position in `caps`.
        var cap: Int?
        /// The holder picks this rule's categories from `choices`.
        var isChoice = false

        init(_ rate: Decimal, _ label: String, _ categories: [String] = [], at included: [String] = [], not excluded: [String] = [],
             from: Day? = nil, through: Day? = nil, needsActivation: Bool = false, cap: Int? = nil, isChoice: Bool = false) {
            self.rate = rate
            self.label = label
            self.categories = categories
            self.included = included
            self.excluded = excluded
            self.from = from
            self.through = through
            self.needsActivation = needsActivation
            self.cap = cap
            self.isChoice = isChoice
        }
    }
    public struct Cap: Sendable, Equatable {
        let amount: Decimal
        let period: EarningCap.Period
        init(_ amount: Decimal, _ period: EarningCap.Period) { self.amount = amount; self.period = period }
    }
    public struct Choice: Identifiable, Sendable, Equatable {
        public var id: String { name }
        public let name: String
        public let categories: [String]
        init(_ name: String, _ categories: [String]) { self.name = name; self.categories = categories }
    }
    /// A card that pays in points or miles.
    public struct Points: Sendable, Equatable {
        /// Cents each, where the issuer states it.
        public let value: Decimal?
        /// Where that value comes from, or why there isn't one.
        public let basis: String
    }
    public struct Highlight: Sendable, Equatable, Identifiable {
        public var id: String { label }
        public let rate: Decimal
        public let label: String
    }

    public let id: String
    public let issuer: String
    public let name: String
    public let baseRate: Decimal
    let rules: [Rule]
    let caps: [Cap]
    public let choices: [Choice]
    public let points: Points?
    /// Nil when the issuer's page didn't show it.
    public let annualFee: Decimal?
    /// What the entry doesn't model, in plain words.
    public let notes: [String]
    public let source: URL
    let checked: Day

    init(_ id: String, _ issuer: String, _ name: String, base: Decimal, _ rules: [Rule] = [], caps: [Cap] = [], choices: [Choice] = [],
         points: Points? = nil, fee: Decimal?, notes: [String] = [], source: String, checked: Day = Day(2026, 12, 21)) {
        self.id = id
        self.issuer = issuer
        self.name = name
        baseRate = base
        self.rules = rules
        self.caps = caps
        self.choices = choices
        self.points = points
        annualFee = fee
        self.notes = notes
        self.source = URL(string: source)!
        self.checked = checked
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    public func checkedOn(_ calendar: Calendar = .current) -> Date { checked.date(calendar) ?? .distantPast }

    /// Issuers change offers through the year, so terms older than three months ask to be checked again.
    public static func isStale(_ checked: Date?, asOf date: Date, calendar: Calendar = .current) -> Bool {
        guard let checked, let limit = calendar.date(byAdding: .month, value: 3, to: checked) else { return true }
        return date > limit
    }

    /// The bonuses running on a date, best first, then the rate on everything else.
    public func highlights(on date: Date, calendar: Calendar = .current) -> [Highlight] {
        let running = rules.filter { rule in
            EarningRule(categories: [], rate: 0, from: rule.from?.date(calendar), through: rule.through?.date(calendar)).isDated(on: date, calendar: calendar)
        }
        // Equal rates keep the catalog's order, which leads with the bonus the card is known for.
        return running.enumerated().sorted { $0.element.rate == $1.element.rate ? $0.offset < $1.offset : $0.element.rate > $1.element.rate }
            .map { Highlight(rate: $0.element.rate, label: $0.element.label) }
            + [Highlight(rate: baseRate, label: rules.isEmpty ? "Every purchase" : "Everything else")]
    }

    /// The short name of a saved bonus, while it still covers what the catalog says.
    public func label(categories: Set<String>, included: Set<String>) -> String? {
        if let picked = choices.first(where: { Set($0.categories) == categories }), included.isEmpty { return picked.name }
        return rules.first { !$0.isChoice && Set($0.categories) == categories && Set($0.included) == included }?.label
    }

    /// True when every word typed appears in the issuer or the name.
    public func matches(_ search: String) -> Bool {
        let text = SpendingCategory.key(issuer + " " + name + (issuer == "American Express" ? " amex" : ""))
        return SpendingCategory.key(search).split(separator: " ").allSatisfy { text.contains($0) }
    }

    public func program(choice: Choice? = nil, calendar: Calendar = .current) -> CardProgram {
        let limits = caps.map { EarningCap(amount: $0.amount, period: $0.period) }
        let picked = choice ?? choices.first
        return CardProgram(rules: rules.map { rule in
            EarningRule(categories: rule.isChoice ? picked?.categories ?? [] : rule.categories, rate: rule.rate,
                        from: rule.from?.date(calendar), through: rule.through?.date(calendar), needsActivation: rule.needsActivation,
                        included: rule.included, excluded: rule.excluded, capID: rule.cap.map { limits[$0].id })
        }, caps: limits, catalogID: id, checkedOn: checkedOn(calendar), pointValue: points?.value)
    }
}

public enum CardCatalog {
    public static let all: [CardTemplate] = americanExpress + bankOfAmerica + capitalOne + chase + citi + discover + wellsFargo + others

    public static func template(_ id: String?) -> CardTemplate? { id.flatMap { id in all.first { $0.id == id } } }

    private typealias Day = CardTemplate.Day
    private typealias Points = CardTemplate.Points

    // MARK: What the bonuses cover

    private static let dining = ["Dining", "Coffee", "Delivery", "Food & Drink"]
    /// Issuers that say drinking places count.
    private static let diningAndBars = dining + ["Bars"]
    private static let transit = ["Public Transit", "Rideshare"]
    private static let transitAndTolls = transit + ["Parking & Tolls"]
    private static let superstores = ["Walmart", "Target"]
    private static let notSupermarkets = ["Walmart", "Target", "Costco", "Sam's Club", "BJ's Wholesale"]
    private static let marriott = ["Marriott", "Courtyard", "Residence Inn", "Fairfield Inn", "Sheraton", "Westin", "Ritz-Carlton", "SpringHill Suites", "TownePlace Suites"]
    private static let hilton = ["Hilton", "Hampton Inn", "DoubleTree", "Embassy Suites", "Homewood Suites", "Home2 Suites", "Waldorf Astoria"]
    private static let ihg = ["IHG", "Holiday Inn", "InterContinental", "Crowne Plaza", "Kimpton", "Staybridge Suites", "Candlewood Suites", "Hotel Indigo"]

    // MARK: What a point is worth

    private static let membershipRewards = Points(value: Decimal(string: "0.6"), basis: "0.6¢ is what American Express gives when points cover charges. Flights booked through Amex Travel give 1¢.")
    private static let ultimateRewards = Points(value: 1, basis: "1¢ is Chase’s cash back rate on its Freedom cards, where 100 points equal $1. Travel partners can give more.")
    private static let capitalOneMiles = Points(value: 1, basis: "1¢ is Capital One’s own example for miles spent on travel. Cash back gives less.")
    private static let thankYou = Points(value: nil, basis: "Citi’s page doesn’t say what a point is worth. Enter what you usually get.")
    private static let oneCent = Points(value: 1, basis: "1¢ a point, from the issuer’s page.")
    private static func loyalty(_ program: String) -> Points {
        Points(value: nil, basis: "\(program) has no fixed cash value. Enter what you usually get.")
    }

    // MARK: Notes several cards share

    private static let portal = "Travel booked through the issuer pays more, which bank records don’t show."
    private static let credits = "Its credits count against the fee once they are used. Mark them under Credits."
    private static let anniversary = "The limit resets on your card’s anniversary. Stashed counts the calendar year."
    private static let brands = "Hotels are recognized by name, so a brand your bank words differently may be missed."
    private static let firstYear = "The first year has no fee."

    // MARK: American Express

    private static let americanExpress: [CardTemplate] = [
        CardTemplate("amex.blue-cash-everyday", "American Express", "Blue Cash Everyday", base: 1, [
            .init(3, "U.S. supermarkets", ["Groceries"], not: notSupermarkets, cap: 0),
            .init(3, "U.S. online shopping", ["Online Marketplaces"], at: ["Amazon"], cap: 1),
            .init(3, "U.S. gas stations", ["Gas"], not: notSupermarkets, cap: 2)
        ], caps: [.init(6000, .year), .init(6000, .year), .init(6000, .year)], fee: 0,
           notes: ["Online shopping is recognized only at marketplaces such as Amazon. Orders from other stores also earn 3%."],
           source: "https://www.americanexpress.com/us/credit-cards/card/blue-cash-everyday/"),
        CardTemplate("amex.blue-cash-preferred", "American Express", "Blue Cash Preferred", base: 1, [
            .init(6, "U.S. supermarkets", ["Groceries"], not: notSupermarkets, cap: 0),
            .init(6, "Streaming", ["Streaming"]),
            .init(3, "U.S. gas stations", ["Gas"], not: notSupermarkets),
            .init(3, "Transit", transitAndTolls)
        ], caps: [.init(6000, .year)], fee: 95, notes: [firstYear, "Only streaming services on American Express’s list earn 6%."],
           source: "https://www.americanexpress.com/us/credit-cards/card/blue-cash-preferred/"),
        CardTemplate("amex.gold", "American Express", "Gold Card", base: 1, [
            .init(4, "Restaurants", dining, cap: 0),
            .init(4, "U.S. supermarkets", ["Groceries"], not: notSupermarkets, cap: 1),
            .init(3, "Flights", ["Flights"])
        ], caps: [.init(50000, .year), .init(25000, .year)], points: membershipRewards, fee: 325,
           notes: [credits, "Flights must be booked with the airline or American Express.", portal],
           source: "https://www.americanexpress.com/us/credit-cards/card/gold-card/"),
        CardTemplate("amex.platinum", "American Express", "Platinum Card", base: 1, [
            .init(5, "Flights", ["Flights"], cap: 0)
        ], caps: [.init(500000, .year)], points: membershipRewards, fee: 895,
           notes: [credits, "Flights must be booked with the airline or American Express.", "Prepaid hotels booked through American Express also earn 5x, which bank records don’t show."],
           source: "https://www.americanexpress.com/us/credit-cards/card/platinum/"),
        CardTemplate("amex.delta-gold", "American Express", "Delta SkyMiles Gold", base: 1, [
            .init(2, "Delta", at: ["Delta Air Lines"]), .init(2, "Restaurants", dining),
            .init(2, "U.S. supermarkets", ["Groceries"], not: notSupermarkets)
        ], points: loyalty("SkyMiles"), fee: 150, notes: [firstYear],
           source: "https://www.americanexpress.com/us/credit-cards/card/delta-skymiles-gold-american-express-card/"),
        CardTemplate("amex.delta-platinum", "American Express", "Delta SkyMiles Platinum", base: 1, [
            .init(3, "Delta", at: ["Delta Air Lines"]), .init(3, "Hotels", ["Hotels"]), .init(2, "Restaurants", dining),
            .init(2, "U.S. supermarkets", ["Groceries"], not: notSupermarkets)
        ], points: loyalty("SkyMiles"), fee: 350, notes: [credits, "Hotels must be booked with the hotel."],
           source: "https://www.americanexpress.com/us/credit-cards/card/delta-skymiles-platinum-american-express-card/"),
        CardTemplate("amex.hilton", "American Express", "Hilton Honors", base: 3, [
            .init(7, "Hilton", at: hilton), .init(5, "U.S. restaurants", dining),
            .init(5, "U.S. supermarkets", ["Groceries"], not: notSupermarkets), .init(5, "U.S. gas stations", ["Gas"], not: notSupermarkets)
        ], points: loyalty("Hilton Honors"), fee: 0, notes: [brands],
           source: "https://www.americanexpress.com/us/credit-cards/card/hilton-honors/"),
        CardTemplate("amex.hilton-surpass", "American Express", "Hilton Honors Surpass", base: 3, [
            .init(12, "Hilton", at: hilton), .init(6, "U.S. restaurants", dining),
            .init(6, "U.S. supermarkets", ["Groceries"], not: notSupermarkets), .init(6, "U.S. gas stations", ["Gas"], not: notSupermarkets),
            .init(4, "U.S. online shopping", ["Online Marketplaces"], at: ["Amazon"])
        ], points: loyalty("Hilton Honors"), fee: 150, notes: [credits, brands, "Online shopping is recognized only at marketplaces such as Amazon."],
           source: "https://www.americanexpress.com/us/credit-cards/card/hilton-honors-surpass/")
    ]

    // MARK: Bank of America

    private static let preferredRewards = "Preferred Rewards bonuses aren’t included."
    private static let bankOfAmerica: [CardTemplate] = [
        CardTemplate("boa.customized-cash", "Bank of America", "Customized Cash Rewards", base: 1, [
            .init(3, "Your choice", cap: 0, isChoice: true),
            .init(2, "Groceries and warehouse clubs", ["Groceries"], at: ["Costco", "Sam's Club", "BJ's Wholesale"], cap: 0)
        ], caps: [.init(2500, .quarter)], choices: [
            .init("Gas and EV charging", ["Gas"]),
            .init("Online shopping", ["Online Marketplaces", "Internet", "Phone", "Streaming"]),
            .init("Dining", dining),
            .init("Travel", ["Travel"]),
            .init("Drug stores", ["Pharmacy"]),
            .init("Home improvement and furnishings", ["Hardware", "Furniture"])
        ], fee: 0, notes: ["The 3% category pays 6% in the first year. Change that rate yourself if it applies.",
                           "Purchases online at a store outside these categories aren’t recognized as online shopping.", preferredRewards],
           source: "https://www.bankofamerica.com/credit-cards/products/cash-back-credit-card/"),
        CardTemplate("boa.premium-rewards", "Bank of America", "Premium Rewards", base: 1.5, [
            .init(2, "Travel", ["Travel"]), .init(2, "Dining", dining)
        ], points: oneCent, fee: 95, notes: [credits, preferredRewards],
           source: "https://www.bankofamerica.com/credit-cards/products/premium-rewards-credit-card/"),
        CardTemplate("boa.travel-rewards", "Bank of America", "Travel Rewards", base: 1.5, points: oneCent, fee: 0,
                     notes: ["Points count at 1¢ toward travel and dining.", preferredRewards],
                     source: "https://www.bankofamerica.com/credit-cards/products/travel-rewards-credit-card/"),
        CardTemplate("boa.unlimited-cash", "Bank of America", "Unlimited Cash Rewards", base: 1.5, fee: 0, notes: [preferredRewards],
                     source: "https://www.bankofamerica.com/credit-cards/products/unlimited-cash-back-credit-card/")
    ]

    // MARK: Capital One

    private static let capitalOne: [CardTemplate] = [
        CardTemplate("capitalone.quicksilver", "Capital One", "Quicksilver", base: 1.5, fee: 0,
                     notes: ["Hotels and cars booked through Capital One pay 5%, which bank records don’t show."],
                     source: "https://www.capitalone.com/credit-cards/quicksilver/"),
        CardTemplate("capitalone.quicksilver-one", "Capital One", "QuicksilverOne", base: 1.5, fee: 39,
                     source: "https://www.capitalone.com/credit-cards/quicksilverone/"),
        CardTemplate("capitalone.savor", "Capital One", "Savor", base: 1, [
            .init(3, "Groceries", ["Groceries"], not: superstores),
            .init(3, "Dining, entertainment and streaming", dining + ["Entertainment", "Streaming"])
        ], fee: 0, notes: ["Travel and tickets booked through Capital One pay more, which bank records don’t show.",
                           "Some entertainment, such as golf and college sports, doesn’t earn 3%."],
           source: "https://www.capitalone.com/credit-cards/savor/"),
        CardTemplate("capitalone.venture", "Capital One", "Venture", base: 2, points: capitalOneMiles, fee: 95, notes: [portal],
                     source: "https://www.capitalone.com/credit-cards/venture/"),
        CardTemplate("capitalone.venture-x", "Capital One", "Venture X", base: 2, points: capitalOneMiles, fee: 395, notes: [credits, portal],
                     source: "https://www.capitalone.com/credit-cards/venture-x/"),
        CardTemplate("capitalone.venture-one", "Capital One", "VentureOne", base: 1.25, points: capitalOneMiles, fee: 0, notes: [portal],
                     source: "https://www.capitalone.com/credit-cards/ventureone/")
    ]

    // MARK: Chase

    private static let lyftEnds = Day(2027, 9, 30), southwestLyftEnds = Day(2027, 12, 31)
    private static let chaseTravel = "Travel booked through Chase pays more, which bank records don’t show."
    private static let amazonNotes = ["Chase Travel earns the same rate, which bank records don’t show.", "Amazon Pay at other stores doesn’t earn the Amazon rate."]
    private static let unitedNotes = ["Tickets count when they’re bought from United."]

    private static let chase: [CardTemplate] = [
        CardTemplate("chase.sapphire-preferred", "Chase", "Sapphire Preferred", base: 1, [
            .init(5, "Lyft", at: ["Lyft"], through: lyftEnds), .init(3, "Dining", dining), .init(3, "Gas and EV charging", ["Gas"]),
            .init(3, "Streaming", ["Streaming"]), .init(2, "Travel", ["Travel"])
        ], points: ultimateRewards, fee: 95, notes: [chaseTravel, "Online grocery orders earn 3x. Bank records don’t separate them from store purchases, so they count at 1x.",
                                                     "Vacation homes at some brands earn 3x. They count as travel here."],
           source: "https://creditcards.chase.com/rewards-credit-cards/sapphire/preferred"),
        CardTemplate("chase.sapphire-reserve", "Chase", "Sapphire Reserve", base: 1, [
            .init(5, "Lyft", at: ["Lyft"], through: lyftEnds), .init(4, "Flights and hotels booked direct", ["Flights", "Hotels"]), .init(3, "Dining", dining)
        ], points: ultimateRewards, fee: 795, notes: [credits, chaseTravel],
           source: "https://creditcards.chase.com/rewards-credit-cards/sapphire/reserve"),
        CardTemplate("chase.prime-visa", "Chase", "Prime Visa", base: 1, [
            .init(5, "Amazon and Whole Foods", at: ["Amazon", "Whole Foods", "Prime Video"], not: ["Amazon Pay", "Amazon Web Services"]),
            .init(2, "Gas", ["Gas"]), .init(2, "Restaurants", dining), .init(2, "Transit", transit)
        ], fee: 0, notes: ["Needs an eligible Prime membership, whose price isn’t counted."] + amazonNotes,
           source: "https://creditcards.chase.com/cash-back-credit-cards/amazon-prime-rewards"),
        CardTemplate("chase.amazon-visa", "Chase", "Amazon Visa", base: 1, [
            .init(3, "Amazon and Whole Foods", at: ["Amazon", "Whole Foods", "Prime Video"], not: ["Amazon Pay", "Amazon Web Services"]),
            .init(2, "Gas", ["Gas"]), .init(2, "Restaurants", dining), .init(2, "Transit", transit)
        ], fee: 0, notes: amazonNotes, source: "https://creditcards.chase.com/cash-back-credit-cards/amazon-rewards"),
        CardTemplate("chase.freedom-flex", "Chase", "Freedom Flex", base: 1, [
            .init(3, "Dining", dining), .init(3, "Drug stores", ["Pharmacy"]),
            .init(5, "Groceries and streaming, Jan to Mar", ["Groceries", "Streaming"], not: superstores, from: Day(2027, 1, 1), through: Day(2027, 3, 31),
                  needsActivation: true, cap: 0)
        ], caps: [.init(1500, .quarter)], fee: 0,
           notes: ["Travel booked through Chase pays 5%, which bank records don’t show.",
                   "Quarterly categories are listed for January to March 2027. Add later quarters when Chase announces them."],
           source: "https://creditcards.chase.com/cash-back-credit-cards/freedom/flex"),
        CardTemplate("chase.freedom-unlimited", "Chase", "Freedom Unlimited", base: 1.5, [
            .init(3, "Dining", dining), .init(3, "Drug stores", ["Pharmacy"])
        ], fee: 0, notes: ["Travel booked through Chase pays 5%, which bank records don’t show."],
           source: "https://creditcards.chase.com/cash-back-credit-cards/freedom/unlimited"),
        CardTemplate("chase.freedom-rise", "Chase", "Freedom Rise", base: 1.5, [.init(2, "Lyft", at: ["Lyft"], through: lyftEnds)], fee: 0,
                     source: "https://creditcards.chase.com/cash-back-credit-cards/freedom/rise"),
        CardTemplate("chase.southwest-plus", "Chase", "Southwest Rapid Rewards Plus", base: 1, [
            .init(2, "Southwest", at: ["Southwest Airlines"]), .init(2, "Gas and groceries", ["Gas", "Groceries"], cap: 0),
            .init(2, "Lyft", at: ["Lyft"], through: southwestLyftEnds)
        ], caps: [.init(5000, .year)], points: loyalty("Rapid Rewards"), fee: 99, notes: [anniversary],
           source: "https://creditcards.chase.com/travel-credit-cards/southwest/plus"),
        CardTemplate("chase.southwest-premier", "Chase", "Southwest Rapid Rewards Premier", base: 1, [
            .init(3, "Southwest", at: ["Southwest Airlines"]), .init(2, "Groceries and restaurants", ["Groceries"] + dining, cap: 0),
            .init(3, "Lyft", at: ["Lyft"], through: southwestLyftEnds)
        ], caps: [.init(8000, .year)], points: loyalty("Rapid Rewards"), fee: 149, notes: [anniversary],
           source: "https://creditcards.chase.com/travel-credit-cards/southwest/premier"),
        CardTemplate("chase.southwest-priority", "Chase", "Southwest Rapid Rewards Priority", base: 1, [
            .init(5, "Lyft", at: ["Lyft"], through: southwestLyftEnds), .init(4, "Southwest", at: ["Southwest Airlines"]),
            .init(2, "Gas and restaurants", ["Gas"] + dining)
        ], points: loyalty("Rapid Rewards"), fee: 229, notes: [credits],
           source: "https://creditcards.chase.com/travel-credit-cards/southwest/priority"),
        CardTemplate("chase.united-explorer", "Chase", "United Explorer", base: 1, [
            .init(3, "United", at: ["United Airlines"]), .init(2, "Restaurants", dining), .init(2, "Hotels booked direct", ["Hotels"])
        ], points: loyalty("MileagePlus"), fee: 150, notes: [firstYear, credits] + unitedNotes,
           source: "https://creditcards.chase.com/travel-credit-cards/united/united-explorer"),
        CardTemplate("chase.united-quest", "Chase", "United Quest", base: 1, [
            .init(4, "United", at: ["United Airlines"]), .init(2, "Travel and transit", ["Travel"] + transitAndTolls),
            .init(2, "Dining", dining), .init(2, "Streaming", ["Streaming"])
        ], points: loyalty("MileagePlus"), fee: 350, notes: [credits] + unitedNotes,
           source: "https://creditcards.chase.com/travel-credit-cards/united/united-quest"),
        CardTemplate("chase.marriott-boundless", "Chase", "Marriott Bonvoy Boundless", base: 2, [
            .init(6, "Marriott", at: marriott), .init(3, "Gas, groceries and restaurants", ["Gas", "Groceries"] + dining, cap: 0)
        ], caps: [.init(6000, .year)], points: loyalty("Marriott Bonvoy"), fee: 95, notes: [brands, "The yearly free night isn’t counted until you enter what it is worth."],
           source: "https://creditcards.chase.com/travel-credit-cards/marriott-bonvoy/boundless"),
        CardTemplate("chase.world-of-hyatt", "Chase", "World of Hyatt", base: 1, [
            .init(4, "Hyatt", at: ["Hyatt", "Grand Hyatt", "Park Hyatt", "Andaz"]), .init(2, "Restaurants", dining), .init(2, "Flights booked direct", ["Flights"]),
            .init(2, "Transit", transit), .init(2, "Gyms", ["Fitness"])
        ], points: loyalty("World of Hyatt"), fee: 95, notes: [brands],
           source: "https://creditcards.chase.com/travel-credit-cards/world-of-hyatt-credit-card"),
        CardTemplate("chase.ihg-premier", "Chase", "IHG One Rewards Premier", base: 3, [
            .init(10, "IHG hotels", at: ihg), .init(5, "Groceries, gas and restaurants", ["Groceries", "Gas"] + dining),
            .init(5, "Travel", ["Travel"], through: Day(2026, 12, 31)), .init(5, "Flights and car rental", ["Flights", "Car Rental"], from: Day(2027, 1, 1))
        ], points: loyalty("IHG One Rewards"), fee: 150, notes: [brands, "From January 2027 only flights bought from the airline and car rental keep 5x travel."],
           source: "https://creditcards.chase.com/travel-credit-cards/ihg-rewards-club-premier")
    ]

    // MARK: Citi

    private static let citi: [CardTemplate] = [
        CardTemplate("citi.double-cash", "Citi", "Double Cash", base: 2, fee: 0,
                     notes: ["Pays 1% when you buy and 1% as you pay the bill.", "Some travel booked through Citi pays more, which bank records don’t show."],
                     source: "https://www.citi.com/credit-cards/citi-double-cash-credit-card"),
        CardTemplate("citi.strata", "Citi", "Strata", base: 1, [
            .init(3, "Your choice", isChoice: true), .init(3, "Supermarkets", ["Groceries"]), .init(3, "Gas and transit", ["Gas", "Public Transit"]),
            .init(2, "Restaurants", dining)
        ], choices: [
            .init("Streaming", ["Streaming"]), .init("Fitness clubs", ["Fitness"]), .init("Live entertainment", ["Events"]),
            .init("Cosmetics, barbers and salons", ["Hair & Beauty"]), .init("Pet supplies", ["Pets"])
        ], points: thankYou, fee: 0, notes: [portal], source: "https://www.citi.com/credit-cards/citi-strata-credit-card"),
        CardTemplate("citi.strata-premier", "Citi", "Strata Premier", base: 1, [
            .init(3, "Flights and hotels", ["Flights", "Hotels"]), .init(3, "Restaurants", dining), .init(3, "Supermarkets", ["Groceries"]),
            .init(3, "Gas and EV charging", ["Gas"])
        ], points: thankYou, fee: 95, notes: [credits, portal], source: "https://www.citi.com/credit-cards/citi-strata-premier-credit-card"),
        CardTemplate("citi.strata-elite", "Citi", "Strata Elite", base: 1.5, [.init(3, "Restaurants", dining)], points: thankYou, fee: nil,
                     notes: ["Citi’s page didn’t show the annual fee. Enter yours.", "Restaurants earn 6x on Friday and Saturday nights. Bank records don’t show the time, so they count at 3x.", credits, portal],
                     source: "https://www.citi.com/credit-cards/citi-strata-elite-credit-card"),
        CardTemplate("citi.costco", "Citi", "Costco Anywhere Visa", base: 1, [
            .init(5, "Gas at Costco", at: ["Costco Gas"], cap: 0), .init(4, "Other gas and EV charging", ["Gas"], cap: 0),
            .init(3, "Restaurants", diningAndBars), .init(3, "Travel", ["Travel"]), .init(2, "Costco", at: ["Costco"], not: ["Costco Gas"])
        ], caps: [.init(7000, .year)], fee: 0, notes: ["Needs a Costco membership, whose price isn’t counted.",
                                                       "Gas at Costco counts at 5% when your bank names it Costco Gas, and at 4% otherwise.",
                                                       "Cash back is paid once a year, after the February statement."],
           source: "https://www.citi.com/credit-cards/citi-costco-anywhere-visa-credit-card"),
        CardTemplate("citi.aadvantage-platinum", "Citi", "AAdvantage Platinum Select", base: 1, [
            .init(2, "American Airlines", at: ["American Airlines"]), .init(2, "Restaurants", dining), .init(2, "Gas", ["Gas"])
        ], points: loyalty("AAdvantage"), fee: nil, notes: ["Citi’s page didn’t show the annual fee. Enter yours.", firstYear],
           source: "https://www.citi.com/credit-cards/citi-aadvantage-platinum-select-world-elite-mastercard")
    ]

    // MARK: Discover

    private static let discover: [CardTemplate] = [
        CardTemplate("discover.it-cash-back", "Discover", "Discover it Cash Back", base: 1, [
            .init(5, "Restaurants, entertainment and utilities, to Dec 31",
                  dining + ["Events", "Movies & Music", "Utilities", "Electricity", "Water", "Gas & Electricity", "Internet", "Phone"],
                  from: Day(2026, 10, 1), through: Day(2026, 12, 31), needsActivation: true, cap: 0),
            .init(5, "Groceries, home improvement and department stores, Jan to Mar", ["Groceries", "Hardware", "Furniture", "Department Stores"], not: notSupermarkets,
                  from: Day(2027, 1, 1), through: Day(2027, 3, 31), needsActivation: true, cap: 0)
        ], caps: [.init(1500, .quarter)], fee: 0,
           notes: ["Discover matches all cash back at the end of your first year. That isn’t counted.",
                   "Quarterly categories are listed through March 2027. Discover announces the next on March 1."],
           source: "https://www.discover.com/credit-cards/cash-back/cashback-calendar.html")
    ]

    // MARK: Wells Fargo

    private static let wellsFargo: [CardTemplate] = [
        CardTemplate("wellsfargo.active-cash", "Wells Fargo", "Active Cash", base: 2, fee: 0, source: "https://creditcards.wellsfargo.com/active-cash-credit-card/"),
        CardTemplate("wellsfargo.autograph", "Wells Fargo", "Autograph", base: 1, [
            .init(3, "Restaurants", diningAndBars), .init(3, "Travel", ["Travel"]), .init(3, "Gas and transit", ["Gas"] + transitAndTolls),
            .init(3, "Streaming", ["Streaming"]), .init(3, "Phone plans", ["Phone"])
        ], points: oneCent, fee: 0, source: "https://creditcards.wellsfargo.com/autograph-visa-credit-card/"),
        CardTemplate("wellsfargo.autograph-journey", "Wells Fargo", "Autograph Journey", base: 1, [
            .init(5, "Hotels", ["Hotels"]), .init(4, "Flights", ["Flights"]), .init(3, "Restaurants", diningAndBars), .init(3, "Other travel", ["Travel"])
        ], points: oneCent, fee: 95, notes: [credits], source: "https://creditcards.wellsfargo.com/autograph-journey-visa-credit-card/")
    ]

    // MARK: Others

    private static let others: [CardTemplate] = [
        CardTemplate("apple.card", "Apple", "Apple Card", base: 2, [
            .init(3, "Apple and partner stores", at: ["Apple", "Ace Hardware", "ChargePoint", "Duane Reade", "Exxon", "ExxonMobil", "Hertz", "Mobil", "Nike", "Uber", "Walgreens"])
        ], fee: 0, notes: ["Counts 2%, the rate with Apple Pay. The titanium card or number pays 1%, so lower the rate if you mostly use those.",
                           "Partner stores pay 3% only with Apple Pay."],
           source: "https://www.apple.com/apple-card/"),
        CardTemplate("fidelity.rewards", "Fidelity", "Rewards Visa Signature", base: 2, fee: 0, notes: ["Pays 2% when rewards go into an eligible Fidelity account."],
                     source: "https://www.fidelity.com/spend-save/visa-signature-card"),
        CardTemplate("paypal.cashback", "PayPal", "Cashback Mastercard", base: 1.5, fee: 0, notes: ["Paying through PayPal earns 3%, which bank records don’t show reliably."],
                     source: "https://www.paypal.com/us/digital-wallet/manage-money/paypal-cashback-mastercard"),
        CardTemplate("robinhood.gold", "Robinhood", "Gold Card", base: 3, fee: 0, notes: ["Needs a Robinhood Gold subscription, whose price isn’t counted. Enter it as the annual fee if you pay only for the card."],
                     source: "https://robinhood.com/creditcard/"),
        CardTemplate("sofi.everyday", "SoFi", "Everyday Cash Rewards", base: 1, [.init(3, "Dining", dining), .init(2, "Groceries", ["Groceries"])], points: oneCent, fee: nil,
                     notes: ["SoFi’s page didn’t show an annual fee. Enter yours, or 0.", "Points are worth 1¢ in a SoFi account or on SoFi Travel."],
                     source: "https://www.sofi.com/credit-card/"),
        CardTemplate("sofi.unlimited", "SoFi", "Unlimited 2%", base: 2, points: oneCent, fee: nil,
                     notes: ["SoFi’s page didn’t show an annual fee. Enter yours, or 0.", "Points are worth 1¢ in a SoFi account or on SoFi Travel."],
                     source: "https://www.sofi.com/credit-card/"),
        CardTemplate("target.circle", "Target", "Circle Card", base: 0, [.init(5, "Target", at: ["Target"])], fee: 0,
                     notes: ["The 5% comes off at the register, so your statement already shows the lower price.",
                             "The Target Mastercard also earns 2% on dining and gas and 1% elsewhere. Add those if yours is one."],
                     source: "https://www.target.com/circlecard"),
        CardTemplate("usbank.altitude-go", "U.S. Bank", "Altitude Go", base: 1, [
            .init(4, "Restaurants", diningAndBars, cap: 0), .init(2, "Groceries", ["Groceries"], not: notSupermarkets), .init(2, "Gas and EV charging", ["Gas"], not: notSupermarkets),
            .init(2, "Streaming", ["Streaming"])
        ], caps: [.init(2000, .quarter)], points: Points(value: nil, basis: "U.S. Bank’s page doesn’t say what a point is worth. Enter what you usually get."), fee: 0,
           source: "https://www.usbank.com/credit-cards/altitude-go-visa-signature-credit-card.html")
    ]
}
