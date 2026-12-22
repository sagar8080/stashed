import SwiftUI

enum Destination: String, CaseIterable, Identifiable {
    case pulse = "Pulse", charts = "Financial insights", spend = "Spending", flow = "Cash flow"
    case portfolio = "Investments", goalJourney = "Goals", opportunities = "Opportunities"
    static let dashboards: [Self] = [.pulse, .charts, .spend, .flow, .portfolio, .goalJourney, .opportunities]
    static let primary: [Self] = [.pulse, .overview] + Array(dashboards.dropFirst()) + [.workbook]
    var dashboard: Bool { Self.dashboards.contains(self) }
    var navigationTitle: String {
        switch self {
        case .charts: "Insights"
        case .insights: "Patterns"
        case .workbook: "Ask Stashed"
        default: rawValue
        }
    }
    case today = "Today", overview = "Overview", review = "Review", accounts = "Accounts", transactions = "Transactions", recurring = "Recurring", budgets = "Budgets", netWorth = "Net Worth"
    case history = "History", workbook = "Workbook", savings = "Savings", cards = "Credit Cards", shopping = "Shopping", insights = "Insights", categories = "Categories"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .pulse: "waveform.path.ecg"
        case .charts: "chart.bar"
        case .spend: "chart.pie"
        case .flow: "arrow.left.arrow.right"
        case .portfolio: "chart.line.uptrend.xyaxis"
        case .goalJourney: "target"
        case .opportunities: "lightbulb"
        case .today: "sun.max"
        case .overview: "square.grid.2x2"
        case .review: "tray.full"
        case .accounts: "wallet.bifold"
        case .transactions: "list.bullet.rectangle"
        case .recurring: "arrow.triangle.2.circlepath"
        case .budgets: "slider.horizontal.3"
        case .netWorth: "scalemass"
        case .history: "chart.bar.xaxis"
        case .workbook: "bubble.left.and.text.bubble.right"
        case .savings: "banknote"
        case .cards: "creditcard"
        case .shopping: "bag"
        case .insights: "chart.xyaxis.line"
        case .categories: "tag"
        }
    }
    var subtitle: String {
        switch self {
        case .pulse: "Your financial pulse"
        case .charts: "Trends and comparisons"
        case .spend: "Where your money went"
        case .flow: "Follow the money"
        case .portfolio: "Holdings, debt and long-term plans"
        case .goalJourney: "See how a change today affects your timeline"
        case .opportunities: "A monthly plan you can adjust"
        case .today: "What is safe to spend, what is due and what to check"
        case .overview: "Your financial snapshot"
        case .review: "Confirm payments, transfers and categories"
        case .accounts: "Balances across your connected and imported accounts"
        case .transactions: "Find a payment or change its category"
        case .recurring: "Plan for upcoming bills and subscriptions"
        case .budgets: "Monthly limits and spending by category"
        case .netWorth: "What you own and what you owe"
        case .history: "See how your money changed over time"
        case .workbook: "Ask about your money and explore the numbers"
        case .savings: "Track progress toward your savings goals"
        case .cards: "Manage your cards and their reward rates"
        case .shopping: "Compare card rewards on a planned purchase"
        case .insights: "Spot changes in bills and spending"
        case .categories: "Organize how you track your spending"
        }
    }
}

/// Detailed workspaces reached from All screens and the Navigate menu.
/// Their order defines the existing Command-number shortcuts.
enum Area: String, CaseIterable, Identifiable {
    case today = "Today", activity = "Activity", plan = "Plan", recurring = "Recurring", ask = "Ask"
    var id: Self { self }

    init(_ destination: Destination) {
        self = Self.allCases.first { $0.destinations.contains(destination) } ?? .today
    }

    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .activity: "list.bullet"
        case .plan: "chart.bar"
        case .recurring: "arrow.triangle.2.circlepath"
        case .ask: "text.bubble"
        }
    }

    /// The first is where the area opens.
    var destinations: [Destination] {
        switch self {
        case .today: [.today, .overview, .netWorth, .history, .accounts]
        case .activity: [.transactions, .review, .categories]
        case .plan: [.budgets, .savings, .cards, .shopping, .insights]
        case .recurring: [.recurring]
        case .ask: [.workbook]
        }
    }
}
