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
        var result = snapshot
        result.transactions.removeAll { $0.date < from || $0.date >= to }
        // A partial fetch cannot establish a full day at either end of a statement.
        let calendar = Calendar.current
        result.statementIntervals = snapshot.statementIntervals?.filter {
            calendar.startOfDay(for: $0.firstDay) >= from &&
                (calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0.lastDay)) ?? .distantFuture) <= to
        }
        return result
    }
}

public struct ManualAccountProvider: StatementProvider {
    public let id = "manual"
    public let snapshot: LedgerSnapshot

    public init(account: FinancialAccount, transactions: [LedgerTransaction] = []) throws {
        guard transactions.allSatisfy({ $0.accountID == account.id }) else {
            throw ProviderError.invalidStatement("A manual transaction belongs to a different account.")
        }
        guard CurrencyPrecision.isExact(account.balance, currency: account.currency),
              transactions.allSatisfy({ CurrencyPrecision.isExact($0.amount, currency: account.currency) }) else {
            throw ProviderError.invalidStatement(CardStatementPreview.precisionIssue)
        }
        snapshot = LedgerSnapshot(accounts: [account], transactions: transactions,
                                  balances: [AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance)])
    }
}

public struct CSVImportProvider: StatementProvider {
    public let id = "csv"
    public let snapshot: LedgerSnapshot
    /// Format assumptions to confirm, such as a date order taken from this Mac's region.
    public let notices: [String]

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
        guard !account.name.isEmpty, CurrencyPrecision.isExact(account.balance, currency: account.currency) else {
            throw ProviderError.invalidStatement("Enter an account name, currency and closing balance.")
        }
        let rows = try Self.rows(ImportValue.statementText(data))
        guard let first = rows.first else { throw ProviderError.invalidStatement("The CSV file is empty.") }
        let headers = first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard Set(headers).count == headers.count else { throw ProviderError.invalidStatement("Each CSV column needs a unique header.") }
        let keys = first.map(CardTable.column)
        func index(_ names: [String]) -> Int? { names.compactMap { keys.firstIndex(of: $0) }.first }
        guard let dateIndex = index(CardTable.dates), let amountIndex = index(CardTable.amounts),
              let merchantIndex = index(CardTable.merchants) else {
            throw ProviderError.invalidStatement("The CSV needs date, merchant (or description) and amount columns.")
        }
        let categoryIndex = index(["category"])
        let idIndex = index(["id"])
        let records = rows.dropFirst()
        var issues: [String] = []
        let days = records.compactMap { $0.indices.contains(dateIndex) ? $0[dateIndex].trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        let order = DateOrder.decide(days, source: "The CSV file") { candidate in
            guard let balanceDate else { return true }
            let last = ImportValue.dayString(balanceDate)
            return days.allSatisfy { CardValues.date($0, end: balanceDate, order: candidate).map { ImportValue.dayString($0) <= last } ?? true }
        }
        var notices = [order.notice].compactMap { $0 }
        if let issue = order.issue { issues.append(issue) }
        let mark = CardTable.decimalMarks(records, columns: [amountIndex: headers[amountIndex]], source: "The CSV file",
                                          fallback: nil, issues: &issues, notices: &notices)[amountIndex]
        notices = issues + notices
        let accountID = account.id
        var occurrences: [String: Int] = [:]
        var seen = Set<String>()
        var ledger: [LedgerTransaction] = []
        for (offset, row) in records.enumerated() {
            let fields = row.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard fields.count == headers.count, !fields[merchantIndex].isEmpty,
                  let amount = CardValues.amount(fields[amountIndex], convention: .signedLedger, decimal: mark),
                  CurrencyPrecision.isExact(amount, currency: account.currency),
                  !CardValues.yearless(fields[dateIndex]),
                  let date = CardValues.date(fields[dateIndex], end: balanceDate ?? .now, order: order.order) else {
                throw ProviderError.invalidStatement("Check CSV record \(offset + 2). Use dates with a year, such as YYYY-MM-DD, and signed amounts.")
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
        self.notices = notices
        snapshot = LedgerSnapshot(accounts: [updated], transactions: ledger,
                                  balances: [AccountBalance(accountID: accountID, date: asOf, amount: updated.balance)])
    }

    /// Semicolons and tabs are common outside the US. Choose the candidate that splits the most of
    /// the first lines into the same number of fields; a comma wins ties.
    static func delimiter(_ text: Substring) -> Character {
        let candidates: [Character] = [",", ";", "\t", "|"]
        var lines: [[Int]] = [], counts = [0, 0, 0, 0], quoted = false
        for character in text.prefix(65_536) {
            if character == "\"" { quoted.toggle() }
            else if quoted { continue }
            else if character.isNewline {
                lines.append(counts)
                counts = [0, 0, 0, 0]
                if lines.count == 100 { break }
            } else if let i = candidates.firstIndex(of: character) { counts[i] += 1 }
        }
        lines.append(counts)
        var best: (lines: Int, fields: Int, delimiter: Character) = (0, 0, ",")
        for (i, candidate) in candidates.enumerated() {
            let frequency = Dictionary(grouping: lines.map { $0[i] }.filter { $0 > 0 }, by: { $0 }).mapValues(\.count)
            guard let (fields, count) = frequency.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }),
                  (count, fields) > (best.lines, best.fields) else { continue }
            best = (count, fields, candidate)
        }
        return best.delimiter
    }

    static func rows(_ source: String) throws -> [[String]] {
        var text = Substring(source)
        var delimiter = Self.delimiter(text)
        // Excel writes a “sep=;” line when the separator differs from the region's list separator.
        let directive = text.prefix { !$0.isNewline }
        if directive.count == 5, directive.lowercased().hasPrefix("sep="), let mark = directive.last {
            delimiter = mark
            text = text.dropFirst(5).drop(while: \.isNewline)
        }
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
            case (_, delimiter):
                try endField()
                state = .plain
            case (_, _) where character.isNewline:
                try endRow()
                state = .plain
            case (.afterQuote, " "), (.afterQuote, "\t"): break
            case (.afterQuote, _): throw ProviderError.invalidStatement("Expected a field separator after a quoted CSV field.")
            default: field.append(character)
            }
        }
        guard state != .quoted else { throw ProviderError.invalidStatement("A quoted CSV field is missing its closing quotation mark.") }
        try endRow()
        return rows
    }
}
