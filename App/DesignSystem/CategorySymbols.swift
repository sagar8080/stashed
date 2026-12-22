import FinanceCore
import SwiftUI

/// Each spending category's identity: one SF Symbol and one hue, used wherever the category
/// appears, so Dining is the same orange fork in a ledger row, a cash-flow band and a budget bar.
/// Known names map to fixed hues; any other name gets a stable hue from its letters, so an
/// imported category keeps its colour between launches.
enum CategoryStyle {
    static func symbol(for category: String) -> String {
        if SpendingCategory.isSavingsTransfer(category) { return "banknote" }
        if SpendingCategory.isTransfer(category) { return "arrow.left.arrow.right" }
        return named(category) ?? CategoryCatalog.builtInGroup(of: category).flatMap(named) ?? "square.grid.2x2"
    }

    /// Rent, mortgage and housing itself. Upkeep and insurance count as ordinary spending.
    static func isHousing(_ category: String) -> Bool {
        ["housing", "rent", "mortgage", "home"].contains(key(category))
    }

    /// The symbol for a category or group with one of its own.
    private static func named(_ category: String) -> String? {
        switch key(category) {
        case "housing", "rent", "mortgage", "home": "house"
        case "home maintenance", "hardware": "wrench.and.screwdriver"
        case "home security": "lock.shield"
        case "groceries", "grocery": "basket"
        case "dining", "restaurants", "food", "food & drink": "fork.knife"
        case "coffee", "cafes": "cup.and.saucer"
        case "bars": "wineglass"
        case "delivery": "takeoutbag.and.cup.and.straw"
        case "shopping", "clothing": "bag"
        case "superstores", "department stores", "discount stores", "convenience stores": "cart"
        case "online marketplaces": "shippingbox"
        case "electronics": "desktopcomputer"
        case "hobbies": "paintpalette"
        case "income", "salary", "payroll", "paycheck", "paychecks", "wage", "wages", "interest", "investment income": "banknote"
        case "transport", "transportation", "transit", "auto", "car", "gas", "fuel", "parking": "car"
        case "public transit": "tram"
        case "household", "home improvement", "furniture": "sofa"
        case "refunds": "arrow.uturn.backward"
        case "entertainment", "subscriptions", "streaming": "play.rectangle"
        case "utilities", "bills", "phone", "internet": "bolt"
        case "health", "medical", "pharmacy", "fitness": "cross.case"
        case "travel", "vacation", "flights", "hotels": "airplane"
        case "insurance": "shield"
        case "education", "books": "book"
        case "gifts", "donations", "charity": "gift"
        case "personal care", "beauty": "sparkles"
        case "pets": "pawprint"
        case "fees", "bank fees", "interest charged": "creditcard"
        case "general services", "legal & consulting": "briefcase"
        case "accounting & financial planning": "chart.bar.doc.horizontal"
        case "postage & shipping": "shippingbox"
        case "storage": "archivebox"
        case "government services", "government & nonprofits": "building.columns"
        case "unclassified purchases", "uncategorized", "unassigned": "questionmark.circle"
        default: nil
        }
    }

    static func hue(for category: String) -> Palette.CategoryHue {
        if SpendingCategory.isSavingsTransfer(category) { return .teal }
        if SpendingCategory.isTransfer(category) { return .slate }
        let fixed: Palette.CategoryHue? = switch key(category) {
        case "housing", "rent", "mortgage", "home": .blue
        case "groceries", "grocery": .teal
        case "dining", "restaurants", "food", "food & drink": .orange
        case "shopping", "clothing": .magenta
        case "transport", "transportation", "transit", "auto", "car", "gas", "fuel", "parking": .amber
        case "entertainment", "subscriptions", "streaming": .violet
        case "utilities", "bills", "phone", "internet": .sky
        case "health", "medical", "pharmacy", "fitness": .olive
        case "travel", "vacation", "flights", "hotels": .brown
        case "unclassified purchases", "uncategorized", "unassigned": .amber
        case "other", "", "transfer", "transfers", "internal transfer",
             "credit card payment", "credit card payments", "income", "salary", "payroll":
            .slate
        default: nil
        }
        if let fixed { return fixed }
        // FNV-1a over the name, so the same name always lands on the same hue.
        var hash: UInt32 = 2_166_136_261
        for byte in key(category).utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        let named = Palette.CategoryHue.allCases.filter { $0 != .slate }
        return named[Int(hash % UInt32(named.count))]
    }

    static func isTransfer(_ category: String) -> Bool {
        SpendingCategory.isTransfer(category)
    }

    /// Money coming in. Its colour is `gain`, not a category hue, because income is the good direction.
    static func isInflow(_ category: String) -> Bool {
        SpendingCategory.isDeclaredIncome(category) || key(category) == "refunds"
    }

    private static func key(_ category: String) -> String {
        category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// The SF Symbol for a spending category, used beside its name in lists.
func categorySymbol(_ category: String) -> String { CategoryStyle.symbol(for: category) }

// Apart from Tokens.swift, which the widget also builds: these need the category list.
extension Color {
    /// The colour of a recorded amount: money in is `gain` and carries its "+", money out
    /// stays `text` with its "−", and a transfer between your own accounts is neither.
    static func amount(_ value: Decimal, category: String? = nil) -> Color {
        if let category, CategoryStyle.isTransfer(category) { return .textSecondary }
        return value > 0 ? .gain : .text
    }

    /// A category's own colour, the same in its icon, its chart marks and its bars.
    /// Income and refunds take `gain`: money in is the good direction wherever it shows.
    static func category(_ name: String) -> Color {
        CategoryStyle.isInflow(name) ? .gain : .series(CategoryStyle.hue(for: name).rawValue)
    }
}
