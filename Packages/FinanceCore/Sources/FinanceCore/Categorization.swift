import Foundation

/// The built-in categories, arranged in groups. A category is still stored as its own name;
/// the group is where a picker lists it and what a budget or a total can roll up to.
public enum CategoryCatalog {
    public struct Group: Sendable, Equatable, Identifiable {
        public let name: String
        public let categories: [String]
        public var id: String { name }
    }

    public static let groups: [Group] = [
        Group(name: "Income", categories: ["Income", "Paycheck", "Interest", "Dividends", "Business Income", "Rental Income", "Other Income"]),
        Group(name: "Housing", categories: ["Housing", "Rent", "Mortgage", "Home Maintenance", "Home Insurance", "Property Tax", "Furniture",
            "Hardware", "Home Security"]),
        Group(name: "Food", categories: ["Groceries", "Dining", "Coffee", "Delivery", "Bars", "Food & Drink",
            "Vending Machines"]),
        Group(name: "Transport", categories: ["Transport", "Gas", "Rideshare", "Public Transit", "Parking & Tolls", "Car Payment",
                                               "Car Insurance", "Car Maintenance",
            "Bikes & Scooters"]),
        Group(name: "Bills", categories: ["Utilities", "Electricity", "Water", "Internet", "Phone", "Subscriptions", "Streaming", "Software",
            "Gas & Electricity", "Sewer & Waste"]),
        Group(name: "Shopping", categories: ["Shopping", "Clothing", "Electronics", "Home Goods", "Books", "Hobbies", "Gifts",
            "Convenience Stores", "Department Stores", "Discount Stores", "Office Supplies",
            "Online Marketplaces", "Sporting Goods", "Superstores", "Tobacco & Vape"]),
        Group(name: "Health", categories: ["Health", "Doctor", "Pharmacy", "Dental", "Vision", "Fitness", "Health Insurance",
            "Nursing Care"]),
        Group(name: "Travel", categories: ["Travel", "Flights", "Hotels", "Car Rental"]),
        Group(name: "Entertainment", categories: ["Entertainment", "Events", "Games", "Movies & Music",
            "Gambling"]),
        Group(name: "Personal", categories: ["Personal Care", "Education", "Childcare", "Pets", "Charity",
            "Hair & Beauty", "Laundry & Dry Cleaning"]),
        Group(name: "Financial", categories: ["Fees", "Interest Charges", "Taxes", "Insurance", "Loan Payment", "Investments", "Cash & ATM"]),
        Group(name: "Services", categories: ["General Services", "Accounting & Financial Planning", "Legal & Consulting",
                                              "Postage & Shipping", "Storage"]),
        Group(name: "Government", categories: ["Government Services", "Government & Nonprofits"]),
        Group(name: "Unclassified", categories: ["Unclassified purchases"]),
        Group(name: "Adjustments", categories: ["Refunds", "Card credit", "Reimbursements"]),
        Group(name: "Transfers", categories: ["Transfer", "Credit Card Payment"]),
        Group(name: "Other", categories: ["Other", "Uncategorized"])
    ]

    /// Where a category the person made goes until they place it.
    public static let customGroup = "Other"

    private static let builtIn: [String: String] = {
        var map: [String: String] = [:]
        for group in groups { for category in group.categories { map[SpendingCategory.key(category)] = group.name } }
        return map
    }()

    /// The built-in group of a category, or nil for one the person made.
    public static func builtInGroup(of category: String) -> String? {
        if SpendingCategory.isSavingsTransfer(category) { return "Transfers" }
        if SpendingCategory.isPaycheck(category) { return "Income" }
        return builtIn[SpendingCategory.key(category)]
    }

    /// The group of a category: the person's placement first, then the built-in one.
    public static func group(of category: String, placements: [String: String] = [:]) -> String {
        let key = SpendingCategory.key(category)
        return placements[key] ?? builtInGroup(of: category) ?? customGroup
    }

    /// True when `name` is a group and `category` belongs to it, or the two are the same category.
    /// A budget named for a group therefore covers every category in it.
    public static func covers(_ name: String, category: String, placements: [String: String] = [:]) -> Bool {
        let wanted = SpendingCategory.key(name)
        if wanted == SpendingCategory.key(category) { return true }
        // "Other" is where unplaced categories wait, so it never stands for all of them.
        guard wanted != SpendingCategory.key(customGroup) else { return false }
        return SpendingCategory.key(group(of: category, placements: placements)) == wanted
    }

    /// `names` arranged under their groups in catalogue order, with groups the person named at the end.
    public static func arranged(_ names: [String], placements: [String: String] = [:]) -> [Group] {
        var members: [String: [String]] = [:], order: [String] = groups.map(\.name)
        let rank = Dictionary(groups.flatMap(\.categories).enumerated().map { (SpendingCategory.key($1), $0) }, uniquingKeysWith: { first, _ in first })
        for name in names {
            let group = group(of: name, placements: placements)
            if !order.contains(group) { order.append(group) }
            members[group, default: []].append(name)
        }
        return order.compactMap { group in
            guard let list = members[group], !list.isEmpty else { return nil }
            let sorted = list.sorted {
                let a = rank[SpendingCategory.key($0)], b = rank[SpendingCategory.key($1)]
                if let a, let b { return a < b }
                if (a == nil) != (b == nil) { return a != nil }
                return $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
            return Group(name: group, categories: sorted)
        }
    }
}

/// An inference is presentation metadata. The source posting and its purpose stay intact.
/// A bank correction or a new category invalidates the inference automatically.
public struct LocalSpendingCategory: Codable, Equatable, Sendable {
    public let category: String
    public let engine: String
    private let merchantKey: String
    private let amount: Decimal
    private let date: Date
    private let importedCategory: String

    public init(row: LedgerTransaction, category: String, engine: String) {
        self.category = category
        self.engine = engine
        merchantKey = MerchantName.key(row.merchant)
        amount = row.amount
        date = row.date
        importedCategory = SpendingCategory.key(row.category)
    }

    // Limit the model to ordinary spending. It cannot propose a transfer, debt
    // payment, cash withdrawal, credit, income or a custom category.
    public static let allowed = CategoryCatalog.groups.filter {
        !["Income", "Adjustments", "Transfers", "Unclassified", "Other"].contains($0.name)
    }.flatMap(\.categories).filter {
        !["Mortgage", "Car Payment", "Loan Payment", "Investments", "Cash & ATM"].contains($0)
    }

    public static func needsDetail(_ category: String) -> Bool {
        SpendingCategory.key(category) == "unclassified purchases" || LedgerHealth.isUncategorized(category)
    }

    /// Imported catch-all labels may be refined. “Other” remains a valid
    /// deliberate choice when assigned by a person or a rule.
    public static func isFallback(_ category: String) -> Bool {
        let key = SpendingCategory.key(category)
        return key == "other" || key == "others" || needsDetail(category)
    }

    public func matches(_ row: LedgerTransaction) -> Bool {
        row.amount < 0 && !row.isPending && row.amount == amount && row.date == date &&
            Self.isFallback(row.category) && importedCategory == SpendingCategory.key(row.category) &&
            merchantKey == MerchantName.key(row.merchant) && Self.allowed.contains(category)
    }
}

public enum MerchantCategorizer {
    // Apply rules in order: the first match wins, so a specific name comes before the general word it contains.
    // Token boundaries keep short names from matching unrelated merchants, while allowing common statement suffixes.
    private static let rules: [(category: String, terms: [String])] = [
        ("Credit Card Payment", ["credit card payment", "autopay payment", "cardmember payment", "creditcard pmt", "payment thank you",
                                 "credit crd autopay", "credit crd epay", "crcardpmt", "card online payment", "amex epayment",
                                 "american express ach pmt", "discover e payment", "citi autopay", "applecard gsbank", "barclaycard us",
                                 "card services payment", "cardmember serv", "chase card ending"]),
        ("Transfer", ["internal transfer", "transfer to savings", "transfer from savings", "transfer to checking", "transfer from checking",
                      "online transfer to", "online transfer from", "transfer to sav", "transfer from sav", "transfer to chk",
                      "transfer from chk", "funds transfer", "acct xfer", "online banking transfer", "recurring transfer"]),
        ("Paycheck", ["payroll", "direct deposit", "direct dep", "dir dep", "salary", "gusto pay", "adp wage", "paychex"]),
        ("Interest", ["interest earned", "interest payment", "interest paid", "monthly interest"]),
        ("Dividends", ["dividend"]),
        ("Interest Charges", ["interest charge", "purchase interest", "finance charge"]),
        ("Fees", ["annual fee", "annual membership fee", "late fee", "overdraft fee", "monthly maintenance fee", "service fee",
                  "foreign transaction fee", "atm fee", "wire fee", "nsf fee"]),
        ("Cash & ATM", ["atm withdrawal", "atm cash", "cash withdrawal", "cash advance"]),
        ("Taxes", ["irs treas", "irs usataxpymt", "franchise tax", "tax payment", "turbotax", "h r block"]),
        ("Rent", ["rent payment", "apartments", "property management"]),
        ("Mortgage", ["mortgage"]),
        ("Home Maintenance", ["home depot", "lowes", "lowe s", "ace hardware", "plumbing", "pest control", "lawn"]),
        ("Furniture", ["ikea", "wayfair", "west elm", "crate barrel", "pottery barn"]),
        ("Groceries", ["whole foods", "wholefds", "trader joe", "groceries", "grocery", "aldi", "lidl", "kroger", "safeway", "publix",
                       "wegmans", "costco whse", "costco wholesale", "sams club", "sprouts", "h e b", "heb", "food lion", "giant food",
                       "stop shop", "albertsons", "meijer", "instacart", "fresh market", "harris teeter", "ralphs", "vons", "hy vee"]),
        ("Public Transit", ["metro transit", "subway fare", "mta", "bart", "caltrain", "clipper", "amtrak", "transit", "wmata", "septa"]),
        ("Delivery", ["doordash", "uber eats", "ubereats", "grubhub", "postmates", "seamless", "caviar"]),
        ("Coffee", ["starbucks", "coffee", "dunkin", "peets", "peet s", "blue bottle", "philz", "espresso"]),
        ("Bars", ["brewery", "brewing", "taproom", "wine bar", "liquor", "pub"]),
        ("Dining", ["cafe", "restaurant", "pizza", "grill", "chipotle", "bakery", "mcdonald", "burger", "taco", "sushi", "ramen",
                    "diner", "bistro", "kitchen", "panera", "chick fil a", "subway", "wendy", "shake shack", "sweetgreen",
                    "five guys", "in n out", "panda express", "domino", "kfc", "popeyes", "steakhouse", "noodle", "deli", "bbq"]),
        ("Streaming", ["spotify", "netflix", "hulu", "apple tv", "disney plus", "disneyplus", "youtube premium", "hbo", "max com",
                       "paramount", "peacock", "apple music", "audible", "siriusxm", "youtubetv", "youtube tv"]),
        ("Software", ["adobe", "microsoft 365", "msft", "github", "openai", "anthropic", "dropbox", "google one", "google storage",
                      "icloud", "notion", "1password", "zoom us", "slack", "figma"]),
        ("Subscriptions", ["apple com bill", "amazon prime", "prime membership", "patreon", "substack", "new york times", "nytimes",
                           "wall street journal", "wsj", "washington post", "membership"]),
        ("Rideshare", ["uber", "lyft"]),
        ("Gas", ["shell", "chevron", "exxon", "exxonmobil", "mobil", "bp", "arco", "valero", "sunoco", "speedway", "marathon petro",
                 "circle k", "wawa", "76", "costco gas", "fuel"]),
        ("Parking & Tolls", ["parking", "parkmobile", "spothero", "e zpass", "ezpass", "fastrak", "toll"]),
        ("Car Insurance", ["geico", "progressive ins", "state farm", "allstate"]),
        ("Car Maintenance", ["jiffy lube", "autozone", "o reilly auto", "car wash", "tire", "auto repair", "dmv"]),
        ("Electricity", ["electric", "pg e", "pge", "con edison", "coned", "duke energy", "national grid", "energy"]),
        ("Water", ["water bill", "water utility", "water dept", "sewer"]),
        ("Internet", ["internet", "comcast", "xfinity", "spectrum", "cox comm", "fios", "starlink"]),
        ("Phone", ["verizon", "t mobile", "tmobile", "at t", "att", "mint mobile", "google fi", "visible"]),
        ("Pharmacy", ["pharmacy", "walgreens", "cvs", "rite aid"]),
        ("Dental", ["dental", "dentist", "orthodont"]),
        ("Vision", ["optometr", "eye care", "warby parker", "lenscrafters"]),
        ("Fitness", ["fitness", "gym", "planet fit", "equinox", "peloton", "yoga", "pilates", "crossfit", "classpass"]),
        ("Doctor", ["medical", "clinic", "hospital", "physician", "urgent care", "labcorp", "quest diagnostics", "kaiser", "health"]),
        ("Flights", ["airlines", "airline", "delta air", "united air", "southwest air", "jetblue", "alaska air", "american air"]),
        ("Hotels", ["hotel", "marriott", "hilton", "hyatt", "airbnb", "vrbo", "motel", "resort", "inn"]),
        ("Car Rental", ["hertz", "avis", "enterprise rent", "budget rent", "turo", "zipcar"]),
        ("Travel", ["expedia", "booking com", "kayak", "priceline", "tsa precheck", "travel"]),
        ("Movies & Music", ["amc theat", "cinema", "regal", "movie", "fandango"]),
        ("Events", ["ticketmaster", "stubhub", "eventbrite", "seatgeek", "concert", "museum"]),
        ("Games", ["steam", "playstation", "xbox", "nintendo", "epic games"]),
        ("Pets", ["petco", "petsmart", "chewy", "veterinar", "vet"]),
        ("Education", ["tuition", "university", "college", "coursera", "udemy", "student loan"]),
        ("Childcare", ["daycare", "childcare", "preschool"]),
        ("Charity", ["donation", "charity", "red cross", "gofundme", "unicef"]),
        ("Personal Care", ["salon", "barber", "spa", "sephora", "ulta", "nails"]),
        ("Clothing", ["uniqlo", "everlane", "nike", "adidas", "zara", "h m", "gap", "old navy", "nordstrom", "macy", "lululemon",
                      "j crew", "tj maxx", "marshalls", "ross stores"]),
        ("Electronics", ["best buy", "apple store", "micro center", "b h photo", "newegg"]),
        ("Books", ["bookshop", "bookstore", "barnes noble", "kindle"]),
        ("Home Goods", ["bed bath", "container store", "homegoods", "williams sonoma"]),
        ("Shopping", ["amazon", "amzn", "target", "walmart", "wal mart", "ebay", "etsy", "costco"])
    ]

    /// The categories Stashed knows without being told, in the order a picker lists them.
    public static let standardCategories = CategoryCatalog.groups.flatMap(\.categories)

    /// The category a description points to. Money in that nothing explains is left uncategorized, not called income.
    public static func category(merchant: String, amount: Decimal) -> String {
        let normalized = merchant.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let padded = " " + normalized + " "
        for rule in rules where rule.terms.contains(where: { padded.contains(" " + $0 + " ") }) {
            return rule.category
        }
        return "Uncategorized"
    }
}
