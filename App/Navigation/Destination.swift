import SwiftUI

enum Destination: String, CaseIterable, Identifiable {
    case overview = "Overview", review = "Review", accounts = "Accounts", transactions = "Transactions", recurring = "Recurring", budgets = "Budgets", netWorth = "Net Worth"
    case history = "History", workbook = "Workbook", savings = "Savings", cards = "Credit Cards", shopping = "Shopping", insights = "Insights"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .review: "tray.full"
        case .accounts: "wallet.bifold"
        case .transactions: "arrow.left.arrow.right"
        case .recurring: "arrow.triangle.2.circlepath"
        case .budgets: "chart.pie"
        case .netWorth: "chart.line.uptrend.xyaxis"
        case .history: "chart.bar.xaxis"
        case .workbook: "book.pages"
        case .savings: "target"
        case .cards: "creditcard"
        case .shopping: "bag"
        case .insights: "lightbulb"
        }
    }
    var subtitle: String {
        switch self {
        case .overview: "Your financial snapshot"
        case .review: "What Stashed isn’t sure about. Nothing changes until you decide."
        case .accounts: "Balances across your connected and imported accounts"
        case .transactions: "Explore and categorize your ledger"
        case .recurring: "Expected payments from your transaction history"
        case .budgets: "Monthly limits and spending by category"
        case .netWorth: "Your assets and liabilities over time"
        case .history: "Explore the income, spending and balances in your imported records."
        case .workbook: "Questions about your ledger, each kept with its answer and the working behind it."
        case .savings: "Track progress toward your savings goals"
        case .cards: "Manage your cards and their reward rates"
        case .shopping: "Compare card rewards on a planned purchase"
        case .insights: "Patterns in your financial activity"
        }
    }
    static let finances: [Self] = [.overview, .review, .accounts, .transactions, .recurring, .budgets, .netWorth, .history, .workbook]
    static let planning: [Self] = [.savings, .cards, .shopping, .insights]
}
