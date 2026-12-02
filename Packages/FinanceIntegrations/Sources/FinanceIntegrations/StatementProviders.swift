import FinanceCore
import Foundation

public protocol StatementProvider: FinancialDataProvider {
    var snapshot: LedgerSnapshot { get }
}

extension StatementProvider {
    public func fetchAccounts() async throws -> [FinancialAccount] { snapshot.accounts }
    public func fetchBalances() async throws -> [AccountBalance] { snapshot.balances }

    public func fetchTransactions(accountID: String, from: Date, to: Date) async throws -> [LedgerTransaction] {
        snapshot.transactions.filter { $0.accountID == accountID && $0.date >= from && $0.date < to }
    }

    public func fetchSnapshot(from: Date, to: Date) async throws -> LedgerSnapshot {
        LedgerSnapshot(accounts: snapshot.accounts,
                       transactions: snapshot.transactions.filter { $0.date >= from && $0.date < to },
                       balances: snapshot.balances)
    }
}

public struct ManualAccountProvider: StatementProvider {
    public let id = "manual"
    public let snapshot: LedgerSnapshot

    public init(account: FinancialAccount, transactions: [LedgerTransaction] = []) throws {
        guard transactions.allSatisfy({ $0.accountID == account.id }) else {
            throw ProviderError.invalidStatement("A manual transaction belongs to a different account.")
        }
        snapshot = LedgerSnapshot(accounts: [account], transactions: transactions,
                                  balances: [AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance)])
    }
}

public struct CSVImportProvider: StatementProvider {
    public let id = "csv"
    public let snapshot: LedgerSnapshot

    public init(data: Data, accountName: String, closingBalance: Decimal, currency: String = "USD",
                institution: String = "Statement import", kind: AccountKind = .checking,
                balanceDate: Date? = nil) throws {
        let account = CardStatementImporter.account(name: accountName, institution: institution, kind: kind,
                                                    currency: currency, closingBalance: closingBalance, asOf: balanceDate ?? .now)
        try self.init(data: data, account: account, balanceDate: balanceDate)
    }

    /// The selected account retains its identity and metadata across statement files.
    public init(data: Data, updating account: FinancialAccount, closingBalance: Decimal, balanceDate: Date) throws {
        var updated = account
        updated.balance = closingBalance
        try self.init(data: data, account: updated, balanceDate: balanceDate)
    }

    private init(data: Data, account: FinancialAccount, balanceDate: Date?) throws {
        guard !account.name.isEmpty, !account.currency.isEmpty, !account.balance.isNaN else {
            throw ProviderError.invalidStatement("Enter an account name, currency and closing balance.")
        }
        let rows = try Self.rows(ImportValue.statementText(data))
        guard let first = rows.first else { throw ProviderError.invalidStatement("The CSV file is empty.") }
        let headers = first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard Set(headers).count == headers.count else { throw ProviderError.invalidStatement("Each CSV column needs a unique header.") }
        guard let dateIndex = headers.firstIndex(of: "date"), let amountIndex = headers.firstIndex(of: "amount"),
              let merchantIndex = headers.firstIndex(of: "merchant") ?? headers.firstIndex(of: "description") else {
            throw ProviderError.invalidStatement("The CSV needs date, merchant (or description) and amount columns.")
        }
        let categoryIndex = headers.firstIndex(of: "category")
        let idIndex = headers.firstIndex(of: "id")
        let accountID = account.id
        var occurrences: [String: Int] = [:]
        var seen = Set<String>()
        var ledger: [LedgerTransaction] = []
        for (offset, row) in rows.dropFirst().enumerated() {
            let fields = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard fields.count == headers.count, !fields[merchantIndex].isEmpty,
                  let amount = ImportValue.statementAmount(fields[amountIndex]),
                  let date = ImportValue.day(fields[dateIndex]) else {
                throw ProviderError.invalidStatement("Check CSV record \(offset + 2). Use YYYY-MM-DD or M/D/YYYY dates and signed amounts.")
            }
            let merchant = fields[merchantIndex]
            let identifier = ImportValue.statementID(accountID: accountID, date: date, merchant: merchant, amount: amount,
                                                     sourceID: idIndex.map { fields[$0] }, occurrences: &occurrences)
            guard seen.insert(identifier).inserted else {
                throw ProviderError.invalidStatement("CSV record \(offset + 2) repeats a transaction id.")
            }
            let category = categoryIndex.map { fields[$0] } ?? ""
            ledger.append(LedgerTransaction(id: identifier, accountID: accountID, date: date,
                                            merchant: merchant, amount: amount,
                                            category: category.isEmpty ? MerchantCategorizer.category(merchant: merchant, amount: amount) : category))
        }
        let asOf = balanceDate ?? ledger.map(\.date).max() ?? Date()
        var updated = account
        updated.asOf = asOf
        snapshot = LedgerSnapshot(accounts: [updated], transactions: ledger,
                                  balances: [AccountBalance(accountID: accountID, date: asOf, amount: updated.balance)])
    }

    static func rows(_ text: String) throws -> [[String]] {
        enum State { case plain, quoted, afterQuote }
        var state = State.plain
        var rows: [[String]] = [], row: [String] = []
        var field = ""
        var cells = 0
        func endField() throws {
            guard row.count < StatementLimits.columns, cells < StatementLimits.cells,
                  field.utf8.count <= StatementLimits.fieldBytes else { throw StatementLimits.tableError }
            row.append(field)
            field = ""
            cells += 1
        }
        func endRow() throws {
            try endField()
            if row.count > 1 || !row[0].trimmingCharacters(in: .whitespaces).isEmpty {
                guard rows.count < StatementLimits.rows else { throw StatementLimits.tableError }
                rows.append(row)
            }
            row = []
        }
        for (index, character) in text.enumerated() {
            if index.isMultiple(of: 1024) {
                try Task.checkCancellation()
                guard field.utf8.count <= StatementLimits.fieldBytes else { throw StatementLimits.tableError }
            }
            switch (state, character) {
            case (.plain, "\"") where field.isEmpty: state = .quoted
            case (.plain, "\""): throw ProviderError.invalidStatement("Unexpected quotation mark in CSV field.")
            case (.quoted, "\""): state = .afterQuote
            case (.afterQuote, "\""):
                field.append(character)
                state = .quoted
            case (.quoted, _): field.append(character)
            case (_, ","):
                try endField()
                state = .plain
            case (_, _) where character.isNewline:
                try endRow()
                state = .plain
            case (.afterQuote, " "), (.afterQuote, "\t"): break
            case (.afterQuote, _): throw ProviderError.invalidStatement("Expected a comma after a quoted CSV field.")
            default: field.append(character)
            }
        }
        guard state != .quoted else { throw ProviderError.invalidStatement("A quoted CSV field is missing its closing quotation mark.") }
        try endRow()
        return rows
    }
}
