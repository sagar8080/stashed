import SwiftUI

/// Every screen. Each belongs to one `Area`.
enum Destination: String, CaseIterable, Identifiable {
    case today = "Home", overview = "Overview"
    case transactions = "Transactions", review = "Review", categories = "Categories"
    case spend = "Spending", flow = "Cash flow", charts = "Insights", insights = "Patterns", history = "History"
    case budgets = "Budgets", savings = "Goals", recurring = "Recurring", opportunities = "Opportunities"
    case cards = "Cards", accounts = "Accounts", portfolio = "Investments", workbook = "Ask Stashed"

    static let dashboards: [Self] = [.charts, .spend, .flow, .portfolio, .opportunities]
    var id: Self { self }
    var dashboard: Bool { Self.dashboards.contains(self) }
    var navigationTitle: String { rawValue }

    var symbol: String {
        switch self {
        case .today: "house"
        case .overview: "square.grid.2x2"
        case .transactions: "list.bullet.rectangle"
        case .review: "tray.full"
        case .categories: "tag"
        case .spend: "chart.pie"
        case .flow: "arrow.left.arrow.right"
        case .charts: "chart.bar"
        case .insights: "chart.xyaxis.line"
        case .history: "chart.bar.xaxis"
        case .budgets: "slider.horizontal.3"
        case .savings: "target"
        case .recurring: "arrow.triangle.2.circlepath"
        case .opportunities: "lightbulb"
        case .cards: "creditcard"
        case .accounts: "wallet.bifold"
        case .portfolio: "chart.line.uptrend.xyaxis"
        case .workbook: "bubble.left.and.text.bubble.right"
        }
    }

    var subtitle: String {
        switch self {
        case .today: "What is safe to spend, what needs attention and what is due"
        case .overview: "Your financial snapshot"
        case .transactions: "Find a payment or change its category"
        case .review: "Confirm payments, transfers and categories"
        case .categories: "Organize how you track your spending"
        case .spend: "Where your money went"
        case .flow: "Follow the money"
        case .charts: "Trends and comparisons"
        case .insights: "Spot changes in bills and spending"
        case .history: "See how your money changed over time"
        case .budgets: "Monthly limits and spending by category"
        case .savings: "Track progress toward your savings goals"
        case .recurring: "Plan for upcoming bills and subscriptions"
        case .opportunities: "A monthly plan you can adjust"
        case .cards: "The best card for each purchase, and what each one earns"
        case .accounts: "What you own, what you owe and how it changed"
        case .portfolio: "Holdings, debt and long-term plans"
        case .workbook: "Ask about your money and explore the numbers"
        }
    }
}

/// The eight areas in the sidebar. An area with several screens shows them as tabs.
enum Area: String, CaseIterable, Identifiable {
    case home = "Home", activity = "Activity", spending = "Spending", plan = "Plan"
    case cards = "Cards", accounts = "Accounts", investments = "Investments", ask = "Ask Stashed"
    var id: Self { self }

    init(_ destination: Destination) {
        self = Self.allCases.first { $0.destinations.contains(destination) } ?? .home
    }

    /// The first is where the area opens.
    var destinations: [Destination] {
        switch self {
        case .home: [.today, .overview]
        case .activity: [.transactions, .review, .categories]
        case .spending: [.spend, .flow, .charts, .insights, .history]
        case .plan: [.budgets, .savings, .recurring, .opportunities]
        case .cards: [.cards]
        case .accounts: [.accounts]
        case .investments: [.portfolio]
        case .ask: [.workbook]
        }
    }

    var symbol: String {
        switch self {
        case .plan: "calendar.badge.checkmark"
        default: destinations[0].symbol
        }
    }

    /// Command-number shortcuts. 1, 2, 3 and 5 are older than the areas, as is 4 for Recurring, so they keep their places.
    var shortcut: Character {
        switch self {
        case .home: "1"
        case .activity: "2"
        case .plan: "3"
        case .ask: "5"
        case .spending: "6"
        case .cards: "7"
        case .accounts: "8"
        case .investments: "9"
        }
    }
}
