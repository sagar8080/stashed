import FinanceCore
import Foundation

/// The credits each issuer's own page stated on `creditsChecked`, by catalog card. Each has a dollar amount and says how
/// often it starts again. Left out: credits that need more spending first, application fees paid back every four years, free
/// nights and points, which have no stated dollar value, and discounts inside another company's app that aren't called credits.
extension CardCatalog {
    private static let creditsChecked = CardTemplate.Day(2026, 12, 22)

    public static func creditsCheckedOn(_ calendar: Calendar = .current) -> Date { creditsChecked.date(calendar) ?? .distantPast }

    public static func credits(for card: String?, calendar: Calendar = .current) -> [CardCredit] {
        (card.flatMap { terms[$0] } ?? []).map { term in
            CardCredit(id: (card ?? "") + "/" + term.key, name: term.name, covers: term.covers, amount: term.amount, december: term.december,
                       resets: term.resets, through: term.through?.date(calendar), names: term.names)
        }
    }

    private struct Term: Sendable {
        let key: String, name: String, amount: Decimal, resets: CardCredit.Reset, covers: String
        let names: [String]
        let december: Decimal
        let through: CardTemplate.Day?
        init(_ key: String, _ name: String, _ amount: Decimal, _ resets: CardCredit.Reset, _ covers: String, names: [String] = [],
             december: Decimal = 0, through: CardTemplate.Day? = nil) {
            self.key = key; self.name = name; self.amount = amount; self.resets = resets; self.covers = covers
            self.names = names; self.december = december; self.through = through
        }
    }

    private static let resy = "U.S. Resy restaurants. Enroll first."
    private static let rideshare = "U.S. rideshare with select providers. Enroll first."
    private static let instacart = "In the Instacart app, with an active Instacart+ membership."
    private static let instacartEnds = CardTemplate.Day(2027, 12, 31)

    private static let terms: [String: [Term]] = [
        "amex.blue-cash-preferred": [
            .init("disney", "Disney streaming", 10, .month, "Subscriptions at DisneyPlus.com, Hulu.com or Stream.ESPN.com. Enroll first.", names: ["Disney", "DisneyPlus", "Hulu", "ESPN"])
        ],
        "amex.gold": [
            .init("dining", "Dining", 10, .month, "Grubhub, Seamless, Buffalo Wild Wings, Five Guys, The Cheesecake Factory and Wonder. Enroll first.",
                  names: ["Dining", "Grubhub", "Seamless", "Buffalo Wild Wings", "Five Guys", "Cheesecake Factory", "Wonder"]),
            .init("uber", "Uber Cash", 10, .month, "U.S. rides and orders, in your Uber account."),
            .init("dunkin", "Dunkin’", 7, .month, "U.S. Dunkin’ locations. Enroll first.", names: ["Dunkin"]),
            .init("resy", "Resy", 50, .half, resy, names: ["Resy"])
        ],
        "amex.platinum": [
            .init("uber", "Uber Cash", 15, .month, "U.S. rides and orders, in your Uber account. December adds $20.", december: 20),
            .init("entertainment", "Digital entertainment", 25, .month, "Disney+, ESPN, Hulu, The New York Times, Paramount+, Peacock, The Wall Street Journal and YouTube. Enroll first.",
                  names: ["Digital Entertainment", "Disney", "DisneyPlus", "ESPN", "Hulu", "New York Times", "NYTimes", "Paramount", "Peacock", "Wall Street Journal", "YouTube"]),
            .init("walmart", "Walmart+", Decimal(string: "12.95")!, .month, "A monthly Walmart+ membership. Tax on it is also covered.", names: ["Walmart plus"]),
            .init("resy", "Resy", 100, .quarter, resy, names: ["Resy"]),
            .init("lululemon", "lululemon", 75, .quarter, "U.S. lululemon stores, not outlets, and lululemon.com. Enroll first.", names: ["lululemon"]),
            .init("hotel", "Hotels", 300, .half, "Prepaid Fine Hotels + Resorts or The Hotel Collection stays booked with American Express.",
                  names: ["Fine Hotels", "Hotel Collection", "Hotel Credit"]),
            .init("uber-one", "Uber One", 120, .year, "An Uber One membership that renews by itself.", names: ["Uber One"]),
            .init("airline", "Airline fees", 200, .year, "Fees such as checked bags, on the one airline you select.", names: ["Airline Fee"]),
            .init("clear", "CLEAR+", 219, .year, "A CLEAR+ membership.", names: ["CLEAR plus", "CLEARplus"]),
            .init("oura", "Oura Ring", 200, .year, "An Oura Ring from ouraring.com. Enroll first.", names: ["Oura", "ouraring"])
        ],
        "amex.delta-gold": [
            .init("rideshare", "Rideshare", 10, .month, "After your first card renewal. " + rideshare, names: ["Rideshare"]),
            .init("stays", "Delta Stays", 100, .yearly, "Prepaid hotels and vacation rentals booked through Delta Stays.", names: ["Delta Stays"])
        ],
        "amex.delta-platinum": [
            .init("rideshare", "Rideshare", 10, .month, rideshare, names: ["Rideshare"]),
            .init("resy", "Resy", 10, .month, resy, names: ["Resy"]),
            .init("stays", "Delta Stays", 150, .yearly, "Prepaid hotels and vacation rentals booked through Delta Stays.", names: ["Delta Stays"])
        ],
        "amex.hilton-surpass": [
            .init("hilton", "Hilton", 50, .quarter, "Purchases made directly with a Hilton hotel.", names: ["Hilton"])
        ],
        "boa.premium-rewards": [
            .init("airline", "Airline incidentals", 100, .yearly, "Seat upgrades, bags, in-flight services and lounge fees.", names: ["Airline Incidental"])
        ],
        "capitalone.venture-x": [
            .init("travel", "Capital One Travel", 300, .cardYear, "Bookings through Capital One Travel. It comes off at checkout.")
        ],
        "chase.sapphire-preferred": [
            .init("hotel", "Chase Travel hotels", 100, .cardYear, "Hotel stays bought through Chase Travel.", names: ["Hotel Credit"])
        ],
        "chase.sapphire-reserve": [
            .init("lyft", "Lyft", 10, .month, "Rides, in the Lyft app.", through: .init(2027, 9, 30)),
            .init("peloton", "Peloton", 10, .month, "Eligible Peloton memberships. Activate first.", names: ["Peloton"], through: .init(2027, 12, 31)),
            .init("dining", "Exclusive Tables dining", 150, .half, "Restaurants in Sapphire Reserve Exclusive Tables on OpenTable.", names: ["Exclusive Tables", "Dining Credit"]),
            .init("stubhub", "StubHub", 150, .half, "StubHub and viagogo. Activate first.", names: ["StubHub", "viagogo"], through: .init(2027, 12, 31)),
            .init("edit", "The Edit", 500, .year, "Prepaid stays of two nights or more with The Edit, up to $250 a booking.", names: ["The Edit"]),
            .init("travel", "Travel", 300, .cardYear, "Any travel purchase.", names: ["Travel Credit"])
        ],
        "chase.united-explorer": [
            .init("rideshare", "Rideshare", 5, .month, "Rideshare purchases. Enroll first.", names: ["Rideshare"]),
            .init("instacart", "Instacart", 10, .month, instacart, through: instacartEnds),
            .init("hotels", "United Hotels", 100, .cardYear, "$50 on each of two prepaid stays of $50 or more.", names: ["United Hotels"]),
            .init("jsx", "JSX", 100, .cardYear, "Flights bought directly from JSX.", names: ["JSX"]),
            .init("cars", "Avis and Budget", 50, .cardYear, "$25 in TravelBank cash on each of two rentals booked through MileagePlus Travel.")
        ],
        "chase.united-quest": [
            .init("rideshare", "Rideshare", 8, .month, "Rideshare purchases. Enroll first. December adds $4.", names: ["Rideshare"], december: 4),
            .init("instacart", "Instacart", 15, .month, instacart, through: instacartEnds),
            .init("travel", "United travel", 200, .cardYear, "TravelBank cash for United flights."),
            .init("jsx", "JSX", 150, .cardYear, "Flights bought directly from JSX.", names: ["JSX"]),
            .init("hotels", "Renowned Hotels", 150, .yearly, "Prepaid stays through Renowned Hotels and Resorts.", names: ["Renowned Hotels"]),
            .init("cars", "Avis and Budget", 80, .yearly, "Rentals booked through MileagePlus Travel, as United travel credit.")
        ],
        "chase.marriott-boundless": [
            .init("airline", "Airlines", 50, .half, "After $250 with airlines in the half year.", names: ["Airline Credit"], through: .init(2027, 6, 30))
        ],
        "chase.ihg-premier": [
            .init("united", "United TravelBank", 25, .half, "Cash in your MileagePlus account, once you register the card there."),
            .init("airline", "Airlines", 100, .year, "After $250 on flights bought from the airline in the year.", names: ["Airline Credit"], through: .init(2027, 12, 31))
        ],
        "citi.strata-premier": [
            .init("hotel", "Hotel", 100, .year, "One stay of $500 or more booked with Citi Travel. It comes off when you book.")
        ],
        "citi.strata-elite": [
            .init("blacklane", "Blacklane", 100, .half, "Rides booked with Blacklane.", names: ["Blacklane"]),
            .init("hotel", "Hotel", 300, .year, "One stay of two nights or more booked with Citi Travel. It comes off when you book."),
            .init("splurge", "Splurge", 200, .year, "Up to two of 1stDibs, American Airlines, Best Buy, Future Personal Training and Live Nation.", names: ["Splurge"])
        ],
        "wellsfargo.autograph-journey": [
            .init("airline", "Airline", 50, .cardYear, "Your first airline purchase of $50 or more.", names: ["Airline Credit"])
        ]
    ]
}
