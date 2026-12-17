import Foundation

public enum AccountKind: String, Codable, Sendable, CaseIterable {
    case checking, savings, credit, investment, loan, other
}

public struct FinancialAccount: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var institution: String
    public var kind: AccountKind
    public var currency: String
    /// The signed contribution to net worth. Debt owed has a negative balance.
    public var balance: Decimal
    public var asOf: Date

    public init(id: String, name: String, institution: String, kind: AccountKind, currency: String, balance: Decimal, asOf: Date) {
        self.id = id
        self.name = name
        self.institution = institution
        self.kind = kind
        self.currency = currency
        self.balance = balance
        self.asOf = asOf
    }
}

public struct LedgerTransaction: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let accountID: String
    public var date: Date
    public var merchant: String
    /// Inflows are positive and outflows are negative, in the account's currency.
    public var amount: Decimal
    public var category: String
    public var isPending: Bool
    /// The person's note. Imports never carry one.
    public var note: String?
    /// For one line of a split transaction, the ID of the transaction it divides.
    public var splitParentID: String?
    /// The other side of a transfer between the person's own accounts.
    public var transferPeer: TransactionKey?
    /// Projection only. Stored bank rows never acquire a derived classification.
    public internal(set) var economicKind: EconomicKind?
    /// Only the in-memory projection can link masked rows to each other. An export
    /// of those rows carries neither a merchant name nor a reusable identifier.
    var privateMerchantID: UUID?
    private enum CodingKeys: String, CodingKey {
        case id, accountID, date, merchant, amount, category, isPending, note, splitParentID, transferPeer, economicKind
    }

    /// For merchant-level inference only. Use merchant for presentation.
    public var merchantMatchKey: String {
        if let privateMerchantID { return "private:" + privateMerchantID.uuidString }
        // An exported private label without its local identity proves no relationship.
        if merchant == LedgerOverlay.privateLabel { return "private-row:" + TransactionKey(self).rowKey }
        return MerchantName.key(merchant)
    }

    public var isMovement: Bool { economicKind?.isMovement ?? SpendingCategory.isTransfer(category) }
    public var isSavingsMovement: Bool { economicKind.map { $0 == .savings } ?? SpendingCategory.isSavingsTransfer(category) }
    public var contributesToEarningsOrSpending: Bool {
        if let economicKind { return economicKind == .income || economicKind == .expense }
        return !isMovement
    }

    public init(id: String, accountID: String, date: Date, merchant: String, amount: Decimal, category: String,
                isPending: Bool = false, note: String? = nil, splitParentID: String? = nil, transferPeer: TransactionKey? = nil) {
        self.id = id
        self.accountID = accountID
        self.date = date
        self.merchant = merchant
        self.amount = amount
        self.category = category
        self.isPending = isPending
        self.note = note
        self.splitParentID = splitParentID
        self.transferPeer = transferPeer
    }

    /// The stored transaction this row shows: itself, or the transaction a split line divides.
    public var ledgerKey: TransactionKey { TransactionKey(accountID: accountID, transactionID: splitParentID ?? id) }
}

public struct AccountBalance: Codable, Sendable, Equatable {
    public let accountID: String
    public let date: Date
    public let amount: Decimal

    public init(accountID: String, date: Date, amount: Decimal) {
        self.accountID = accountID
        self.date = date
        self.amount = amount
    }
}

public struct LedgerSnapshot: Codable, Sendable, Equatable {
    public var accounts: [FinancialAccount]
    public var transactions: [LedgerTransaction]
    public var balances: [AccountBalance]
    /// Only a verified statement can establish that a day with no rows had no activity.
    public var statementIntervals: [StatementInterval]?

    public init(accounts: [FinancialAccount] = [], transactions: [LedgerTransaction] = [], balances: [AccountBalance] = []) {
        self.accounts = accounts
        self.transactions = transactions
        self.balances = balances
    }
}

public protocol FinancialDataProvider: Sendable {
    var id: String { get }
    func fetchAccounts() async throws -> [FinancialAccount]
    func fetchTransactions(accountID: String, from: Date, to: Date) async throws -> [LedgerTransaction]
    func fetchBalances() async throws -> [AccountBalance]
    func fetchSnapshot(from: Date, to: Date) async throws -> LedgerSnapshot
}

public extension FinancialDataProvider {
    func fetchSnapshot(from: Date, to: Date) async throws -> LedgerSnapshot {
        let accounts = try await fetchAccounts()
        var transactions: [LedgerTransaction] = []
        for account in accounts {
            transactions += try await fetchTransactions(accountID: account.id, from: from, to: to)
        }
        let balances = try await fetchBalances()
        return LedgerSnapshot(accounts: accounts, transactions: transactions, balances: balances)
    }
}
