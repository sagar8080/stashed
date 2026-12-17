import FinanceCore
import Foundation

extension PlaidClient {
    /// Return an entire change set. The caller persists its cursor together with
    /// the ledger changes, never between pages or after an interrupted read.
    public func sync(linkID: String, cursor: String?) async throws -> PlaidDelta {
        let initial = cursor == "" ? nil : cursor
        if let initial, !Self.validCursor(initial) { throw Self.unrecognized }
        for _ in 0..<3 {
            do { return try await readUpdate(linkID: linkID, cursor: initial) }
            catch SyncError.mutated {
                // Plaid invalidates the whole update if a transaction changes
                // during pagination. Re-fetch balances and replay the original cursor.
                try Task.checkCancellation()
            }
        }
        throw ProviderError.providerMessage("Bank transactions kept changing during the update. Sync again in a few minutes.")
    }

    private static func validCursor(_ cursor: String) -> Bool {
        // The literal "now" would skip any history not yet collected.
        (1...256).contains(cursor.utf8.count) && cursor != "now" &&
            cursor.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=_-".contains($0)) }
    }

    private func readUpdate(linkID: String, cursor: String?) async throws -> PlaidDelta {
        let accounts: PlaidAccounts = try await post(.accounts, linkID: linkID)
        var changes = try PlaidChanges(accounts, observed: Date())
        var position = cursor
        var historyComplete = false
        var seen = Set<String>()
        if let cursor { seen.insert(cursor) }
        // Bound work even if a misconfigured service continually invents cursors.
        for _ in 0..<512 {
            try Task.checkCancellation()
            let page: PlaidPage = try await post(.sync, linkID: linkID, cursor: position)
            let unchanged = !page.has_more && page.added.isEmpty && page.modified.isEmpty && page.removed.isEmpty
            if page.transactions_update_status == "NOT_READY" ||
                (page.next_cursor.isEmpty && unchanged && position == nil) { throw Self.pending }
            // A later page may omit this Item-wide status. Only publish it
            // after the last page, and reset the observation on a restart.
            if let status = page.transactions_update_status {
                historyComplete = status == "HISTORICAL_UPDATE_COMPLETE"
            }
            guard Self.validCursor(page.next_cursor),
                  (unchanged && page.next_cursor == position) || seen.insert(page.next_cursor).inserted else {
                throw Self.unrecognized
            }
            try changes.apply(page)
            if !page.has_more {
                try Task.checkCancellation()
                return changes.delta(cursor: page.next_cursor, sandbox: environment == .sandbox,
                                     complete: historyComplete)
            }
            position = page.next_cursor
        }
        throw Self.unrecognized
    }
}

private struct PlaidAccounts: Decodable {
    struct Item: Decodable {
        let item_id: String
        let institution_id: String?
        let institution_name: String?
    }

    struct Account: Decodable {
        struct Balances: Decodable {
            let current: Decimal?
            let iso_currency_code: String?
            let unofficial_currency_code: String?
        }
        let account_id: String
        let name: String
        let mask: String?
        let type: String
        let subtype: String?
        let balances: Balances

        var kind: AccountKind {
            switch (type, subtype) {
            case ("credit", _): .credit
            case ("loan", _): .loan
            case ("investment", _): .investment
            case ("depository", "checking"): .checking
            case ("depository", "savings"), ("depository", "money market"), ("depository", "cd"): .savings
            default: .other
            }
        }
    }

    let item: Item
    let accounts: [Account]
}

private struct PlaidPage: Decodable {
    struct Row: Decodable {
        struct Category: Decodable {
            let primary: String?
            let detailed: String?
            let confidence_level: String?
        }
        let transaction_id: String
        let account_id: String
        let amount: Decimal
        let date: String
        let name: String
        let merchant_name: String?
        let pending: Bool
        let pending_transaction_id: String?
        let iso_currency_code: String?
        let unofficial_currency_code: String?
        let personal_finance_category: Category?
        let transaction_code: String?
    }

    struct Removal: Decodable {
        let transaction_id: String
        let account_id: String?
    }

    let added: [Row]
    let modified: [Row]
    let removed: [Removal]
    let has_more: Bool
    let next_cursor: String
    let transactions_update_status: String?
}

/// Hash account and posting identifiers inside the private server's link
/// namespace. Relinks can change these IDs and require account reconciliation.
private struct PlaidChanges {
    private let itemID: String
    private var snapshot = LedgerSnapshot()
    private var suffixes: [String: String] = [:]
    private var accounts: [String: FinancialAccount] = [:]
    private var orderedKeys: [TransactionKey] = []
    private var rows: [TransactionKey: LedgerTransaction] = [:]
    private var detailedExpenses = Set<TransactionKey>()
    private var removed = Set<TransactionKey>()
    private var pendingCredits = [TransactionKey: PlaidDelta.PendingCredit]()
    private var budget = 250_000

    init(_ data: PlaidAccounts, observed: Date) throws {
        itemID = data.item.item_id
        guard !itemID.isEmpty, !data.accounts.isEmpty else { throw PlaidClient.unrecognized }
        let institution = data.item.institution_name ?? data.item.institution_id ?? "Plaid"
        for row in data.accounts {
            guard !row.account_id.isEmpty, accounts[row.account_id] == nil, !row.name.isEmpty,
                  let current = row.balances.current, !current.isNaN,
                  let currency = row.balances.iso_currency_code ?? row.balances.unofficial_currency_code,
                  !currency.isEmpty else { throw PlaidClient.unrecognized }
            try ImportValue.checkBankAmount(current, currency: currency, kind: row.kind)
            let id = ImportValue.id("plaid", itemID, row.account_id)
            let balance = row.kind == .credit || row.kind == .loan ? -current : current
            let account = FinancialAccount(id: id, name: row.name, institution: institution, kind: row.kind,
                                           currency: currency, balance: balance, asOf: observed)
            accounts[row.account_id] = account
            snapshot.accounts.append(account)
            snapshot.balances.append(AccountBalance(accountID: id, date: observed, amount: balance))
            if let mask = row.mask, mask.count == 4, mask.allSatisfy(\.isASCIIDigit) { suffixes[id] = mask }
        }
    }

    mutating func apply(_ page: PlaidPage) throws {
        for row in page.added { try upsert(row, modification: false) }
        for row in page.modified { try upsert(row, modification: true) }
        for row in page.removed {
            guard !row.transaction_id.isEmpty else { throw PlaidClient.unrecognized }
            if let remote = row.account_id {
                guard !remote.isEmpty else { throw PlaidClient.unrecognized }
                // Closed accounts can be absent from the latest balances.
                try remove(row.transaction_id, account: ImportValue.id("plaid", itemID, remote))
            } else {
                // Some removals omit the account. Storage only applies a removal
                // to a transaction previously mapped under this link.
                for account in snapshot.accounts { try remove(row.transaction_id, account: account.id) }
            }
        }
    }

    private mutating func consume() throws {
        guard budget > 0 else { throw PlaidClient.unrecognized }
        budget -= 1
        if budget.isMultiple(of: 128) { try Task.checkCancellation() }
    }

    private mutating func remove(_ id: String, account: String) throws {
        try consume()
        let key = TransactionKey(accountID: account, transactionID: ImportValue.id("plaid-tx", account, id))
        pendingCredits[key] = nil
        rows.removeValue(forKey: key)
        removed.insert(key)
    }

    private mutating func upsert(_ row: PlaidPage.Row, modification: Bool) throws {
        try consume()
        guard let account = accounts[row.account_id], !row.transaction_id.isEmpty,
              let date = ImportValue.day(row.date), ImportValue.dayString(date) == row.date,
              !row.amount.isNaN, (row.iso_currency_code ?? row.unofficial_currency_code) == account.currency else {
            throw PlaidClient.unrecognized
        }
        let identity = TransactionKey(accountID: account.id, transactionID: ImportValue.id("plaid-tx", account.id, row.transaction_id))
        pendingCredits[identity] = nil
        if row.pending {
            if row.amount < 0, !removed.contains(identity), CurrencyPrecision.isExact(row.amount, currency: account.currency) {
                pendingCredits[identity] = .init(key: identity, amount: -row.amount, date: date)
            }
            return
        }
        try ImportValue.checkBankAmount(row.amount, currency: account.currency, kind: account.kind)
        if let pending = row.pending_transaction_id {
            guard !pending.isEmpty, pending != row.transaction_id else { throw PlaidClient.unrecognized }
            try remove(pending, account: account.id)
        }
        let merchant = row.merchant_name.flatMap { $0.isEmpty ? nil : $0 } ?? row.name
        let id = ImportValue.id("plaid-tx", account.id, row.transaction_id)
        let key = TransactionKey(accountID: account.id, transactionID: id)
        guard !merchant.isEmpty, !removed.contains(key), modification || rows[key] == nil else {
            throw PlaidClient.unrecognized
        }
        let amount = -row.amount // Plaid reports purchases as positive amounts.
        let pfc = row.personal_finance_category
        let category = PlaidCategorization.category(merchant: merchant, name: row.name, amount: amount,
            account: account.kind, primary: pfc?.primary, detailed: pfc?.detailed,
            confidence: pfc?.confidence_level, code: row.transaction_code)
        if amount < 0, PlaidCategorization.confirmsExpense(category, primary: pfc?.primary,
                                                          detailed: pfc?.detailed, confidence: pfc?.confidence_level) {
            detailedExpenses.insert(key)
        } else {
            detailedExpenses.remove(key)
        }
        if rows[key] == nil { orderedKeys.append(key) }
        rows[key] = LedgerTransaction(id: id, accountID: account.id, date: date, merchant: merchant, amount: amount, category: category)
    }

    func delta(cursor: String, sandbox: Bool, complete: Bool) -> PlaidDelta {
        var result = snapshot
        result.transactions = orderedKeys.compactMap { rows[$0] }
        return PlaidDelta(snapshot: result, suffixes: suffixes,
                          removed: removed.sorted { $0.rowKey < $1.rowKey }, nextCursor: cursor, historyComplete: complete,
                          isSandbox: sandbox, detailedExpenses: orderedKeys.filter { rows[$0] != nil && detailedExpenses.contains($0) },
                          pendingCredits: pendingCredits.values.sorted { $0.key.rowKey < $1.key.rowKey })
    }
}
