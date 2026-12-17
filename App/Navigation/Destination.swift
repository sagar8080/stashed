import SwiftUI

enum Destination: String, CaseIterable, Identifiable {
    case pulse = "Pulse", charts = "Financial insights", spend = "Spending", flow = "Cash flow"
    case portfolio = "Investments", goalJourney = "Goals", opportunities = "Opportunities"
    static let primary: [Self] = [.pulse, .charts, .spend, .flow, .portfolio, .goalJourney, .opportunities, .workbook]
    var dashboard: Bool { self != .workbook && Self.primary.contains(self) }
    var navigationTitle: String {
        switch self {
        case .charts: "Insights"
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
        case .flow: "water.waves"
        case .portfolio: "chart.line.uptrend.xyaxis"
        case .goalJourney: "target"
        case .opportunities: "lightbulb"
        case .today: "sun.max"
        case .overview: "square.grid.2x2"
        case .review: "tray.full"
        case .accounts: "wallet.bifold"
        case .transactions: "arrow.left.arrow.right"
        case .recurring: "arrow.triangle.2.circlepath"
        case .budgets: "chart.pie"
        case .netWorth: "chart.line.uptrend.xyaxis"
        case .history: "chart.bar.xaxis"
        case .workbook: "sparkles"
        case .savings: "target"
        case .cards: "creditcard"
        case .shopping: "bag"
        case .insights: "lightbulb"
        case .categories: "tag"
        }
    }
    var subtitle: String {
        switch self {
        case .pulse: "Your financial pulse"
        case .charts: "Trends and comparisons"
        case .spend: "Where your money went"
        case .flow: "Follow the money"
        case .portfolio: "Portfolio and growth scenarios"
        case .goalJourney: "See how a change today affects your timeline"
        case .opportunities: "A monthly plan you can adjust"
        case .today: "What is safe to spend, what is due and what to check"
        case .overview: "Your financial snapshot"
        case .review: "What Stashed isn’t sure about, for you to decide"
        case .accounts: "Balances across your connected and imported accounts"
        case .transactions: "Explore and categorize your ledger"
        case .recurring: "Expected payments from your transaction history"
        case .budgets: "Monthly limits and spending by category"
        case .netWorth: "Your assets and liabilities over time"
        case .history: "Income, spending and balances across your imported records"
        case .workbook: "Questions about your ledger, kept with their answers and the working behind them"
        case .savings: "Track progress toward your savings goals"
        case .cards: "Manage your cards and their reward rates"
        case .shopping: "Compare card rewards on a planned purchase"
        case .insights: "Patterns in your financial activity"
        case .categories: "The groups and categories your transactions are sorted into"
        }
    }
}

/// Detailed workspaces reached from More tools and the Navigate menu.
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
