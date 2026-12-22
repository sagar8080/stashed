import Foundation

/// A monthly spending limit for one category in one currency.
public struct BudgetLimit: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var category: String
    public var limit: Decimal
    public var currency: String

    public init(id: UUID = UUID(), category: String, limit: Decimal, currency: String) {
        self.id = id
        self.category = category
        self.limit = limit
        self.currency = currency
    }

    public func isInCurrency(_ code: String) -> Bool {
        currency.caseInsensitiveCompare(code) == .orderedSame
    }
}

/// A savings goal with a fixed monthly contribution.
public struct SavingsPlan: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var target: Decimal
    public var saved: Decimal
    public var monthly: Decimal
    public var currency: String

    public init(id: UUID = UUID(), name: String, target: Decimal, saved: Decimal, monthly: Decimal, currency: String) {
        self.id = id
        self.name = name
        self.target = target
        self.saved = saved
        self.monthly = monthly
        self.currency = currency
    }
}

/// The cashback terms of a card the person owns. Rates are percentages, so 2 means 2%.
public struct BonusTerms: Codable, Equatable, Sendable {
    public var monthlySpendCap: Decimal?
    public var from: Date?
    public var through: Date?
    public init(monthlySpendCap: Decimal? = nil, from: Date? = nil, through: Date? = nil) {
        self.monthlySpendCap = monthlySpendCap
        self.from = from
        self.through = through
    }
}

public struct CardPreference: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var baseRate: Decimal
    public var category: String
    public var bonusRate: Decimal
    /// The ledger account that records this card's purchases, if linked.
    public var accountID: String?
    public var terms: BonusTerms?
    /// Several earning rules and shared limits. Nil on a card saved with one category. Read `earning`.
    public internal(set) var program: CardProgram?
    public var annualFee: Decimal
    public var currency: String?

    public init(id: UUID = UUID(), name: String, baseRate: Decimal, category: String, bonusRate: Decimal,
                accountID: String? = nil, annualFee: Decimal = 0, currency: String? = nil) {
        self.id = id
        self.name = name
        self.baseRate = baseRate
        self.category = category
        self.bonusRate = bonusRate
        self.accountID = accountID
        self.annualFee = annualFee
        self.currency = currency
    }
}

/// Identifies a transaction across the ledger. Transaction IDs are unique only within their account.
public struct TransactionKey: Hashable, Codable, Sendable {
    public let accountID: String
    public let transactionID: String

    public init(accountID: String, transactionID: String) {
        self.accountID = accountID
        self.transactionID = transactionID
    }

    public init(_ transaction: LedgerTransaction) {
        self.init(accountID: transaction.accountID, transactionID: transaction.id)
    }

    /// A single string that stays unambiguous whatever either ID contains:
    /// the account ID's UTF-8 length, a colon, the account ID, then the transaction ID.
    public var rowKey: String { "\(accountID.utf8.count):\(accountID)\(transactionID)" }

    public init?(rowKey: String) {
        let bytes = Array(rowKey.utf8)
        guard let colon = bytes.firstIndex(of: UInt8(ascii: ":")), colon > 0, colon <= 6,
              bytes[..<colon].allSatisfy({ (48...57).contains($0) }),
              let length = Int(String(decoding: bytes[..<colon], as: UTF8.self)),
              colon + 1 + length <= bytes.count,
              let account = String(validating: bytes[(colon + 1) ..< (colon + 1 + length)], as: UTF8.self),
              let transaction = String(validating: bytes[(colon + 1 + length)...], as: UTF8.self) else { return nil }
        self.init(accountID: account, transactionID: transaction)
    }
}

/// The person's plans and app settings stored in the ledger.
public struct WorkspacePreferences: Codable, Equatable, Sendable {
    public var budgets: [BudgetLimit]
    public var goals: [SavingsPlan]
    public var cards: [CardPreference]
    public var lastSync: Date?
    /// A missing value keeps the menu bar balance private.
    public var showMenuBalance: Bool?

    public init(budgets: [BudgetLimit] = [], goals: [SavingsPlan] = [], cards: [CardPreference] = [],
                lastSync: Date? = nil, showMenuBalance: Bool? = nil) {
        self.budgets = budgets
        self.goals = goals
        self.cards = cards
        self.lastSync = lastSync
        self.showMenuBalance = showMenuBalance
    }
}

extension LedgerSnapshot {
    /// The first day of every month with an account update, transaction or balance, by uppercased currency code.
    /// Rows whose account isn't in the snapshot are left out, since their currency is unknown.
    public func activeMonths(calendar: Calendar = .current) -> [String: Set<Date>] {
        let currencies = Dictionary(accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        var months: [String: Set<Date>] = [:]
        func record(_ date: Date, for account: String) {
            guard let code = currencies[account], let month = calendar.dateInterval(of: .month, for: date)?.start else { return }
            months[code, default: []].insert(month)
        }
        for account in accounts { record(account.asOf, for: account.id) }
        for row in transactions { record(row.date, for: row.accountID) }
        for balance in balances { record(balance.date, for: balance.accountID) }
        return months
    }
}
