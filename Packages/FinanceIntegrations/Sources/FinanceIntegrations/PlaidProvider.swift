import FinanceCore
import Foundation

/// A trusted server holds the Item access token and Plaid secret. It returns the JSON
/// from /accounts/get and /transactions/get for this user's linked Item.
public protocol PlaidReadTransport: Sendable {
    func accounts() async throws -> Data
    func transactions(startDate: String, endDate: String, offset: Int, count: Int) async throws -> Data
}

public struct PlaidProvider: FinancialDataProvider {
    public let id = "plaid"
    private let transport: any PlaidReadTransport

    public init(transport: any PlaidReadTransport) { self.transport = transport }

    public func fetchAccounts() async throws -> [FinancialAccount] {
        let page = try JSONDecoder().decode(Page.self, from: await transport.accounts())
        return try page.accountSnapshot(at: Date()).accounts
    }

    public func fetchBalances() async throws -> [AccountBalance] {
        try await fetchAccounts().map { AccountBalance(accountID: $0.id, date: $0.asOf, amount: $0.balance) }
    }

    public func fetchTransactions(accountID: String, from: Date, to: Date) async throws -> [LedgerTransaction] {
        try await fetchSnapshot(from: from, to: to).transactions.filter { $0.accountID == accountID }
    }

    public func fetchSnapshot(from: Date, to: Date) async throws -> LedgerSnapshot {
        guard from < to else { throw ProviderError.providerMessage("Choose a valid transaction date range.") }
        let start = ImportValue.dayString(from), end = ImportValue.dayString(to)
        var snapshot = LedgerSnapshot()
        var seen = Set<String>()
        var accounts: [String: FinancialAccount] = [:]
        var offset = 0
        var expectedCount: Int?
        var expectedItem: String?
        repeat {
            try Task.checkCancellation()
            let data = try await transport.transactions(startDate: start, endDate: end, offset: offset, count: 500)
            let page = try JSONDecoder().decode(Page.self, from: data)
            guard let count = page.total_transactions, let rows = page.transactions,
                  count >= offset + rows.count, !rows.isEmpty || count == offset,
                  expectedCount == nil || count == expectedCount, expectedItem == nil || page.item.item_id == expectedItem else {
                throw ProviderError.providerMessage("Plaid returned inconsistent transaction pages. Try syncing again.")
            }
            if offset == 0 {
                snapshot = try page.accountSnapshot(at: Date())
                accounts = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0) })
                expectedCount = count
                expectedItem = page.item.item_id
            }
            for row in rows {
                let accountID = page.accountID(row.account_id)
                guard let account = accounts[accountID], seen.insert(row.transaction_id).inserted,
                      let day = ImportValue.day(row.date),
                      (row.iso_currency_code ?? row.unofficial_currency_code) == account.currency else {
                    throw ProviderError.providerMessage("Plaid returned inconsistent account, currency or transaction data.")
                }
                guard !row.pending, day >= from, day < to else { continue }
                let merchant = row.merchant_name ?? row.name
                let amount = -row.amount // Plaid reports expense amounts as positive.
                let primary = row.personal_finance_category?.primary ?? ""
                let category: String = switch primary {
                case "TRANSFER_IN", "TRANSFER_OUT": "Transfer"
                case "INCOME": "Income"
                default: MerchantCategorizer.category(merchant: merchant, amount: amount)
                }
                snapshot.transactions.append(LedgerTransaction(id: ImportValue.id("plaid-tx", accountID, row.transaction_id),
                    accountID: accountID, date: day, merchant: merchant, amount: amount, category: category))
            }
            offset += rows.count
        } while offset != expectedCount
        return snapshot
    }
}

private struct Page: Decodable {
    struct Item: Decodable { let item_id: String; let institution_id: String?; let institution_name: String? }
    struct Account: Decodable {
        struct Balances: Decodable { let current: Decimal?; let iso_currency_code: String?; let unofficial_currency_code: String? }
        let account_id: String
        let name: String
        let type: String
        let subtype: String?
        let balances: Balances
    }
    struct Row: Decodable {
        struct Category: Decodable { let primary: String }
        let transaction_id: String
        let account_id: String
        let amount: Decimal
        let date: String
        let name: String
        let merchant_name: String?
        let pending: Bool
        let iso_currency_code: String?
        let unofficial_currency_code: String?
        let personal_finance_category: Category?
    }

    let item: Item
    let accounts: [Account]
    let transactions: [Row]?
    let total_transactions: Int?

    func accountID(_ remote: String) -> String { ImportValue.id("plaid", item.item_id, remote) }

    func accountSnapshot(at observed: Date) throws -> LedgerSnapshot {
        var snapshot = LedgerSnapshot()
        var seen = Set<String>()
        for row in accounts {
            let id = accountID(row.account_id)
            guard let current = row.balances.current, let currency = row.balances.iso_currency_code ?? row.balances.unofficial_currency_code,
                  seen.insert(id).inserted else { throw ProviderError.providerMessage("Plaid returned incomplete account balance data.") }
            let kind: AccountKind = switch (row.type, row.subtype) {
            case ("credit", _): .credit
            case ("loan", _): .loan
            case ("investment", _): .investment
            case ("depository", "checking"): .checking
            case ("depository", "savings"), ("depository", "money market"), ("depository", "cd"): .savings
            default: .other
            }
            let balance = kind == .credit || kind == .loan ? -current : current
            snapshot.accounts.append(FinancialAccount(id: id, name: row.name, institution: item.institution_name ?? item.institution_id ?? "Plaid",
                kind: kind, currency: currency, balance: balance, asOf: observed))
            snapshot.balances.append(AccountBalance(accountID: id, date: observed, amount: balance))
        }
        return snapshot
    }
}
