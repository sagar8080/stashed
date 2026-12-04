import Foundation
import FinanceCore
import FinanceStorage

/// Changing the ledger: edits over imported rows, rules, splits, transfers and categories,
/// hand-entered transactions, import history, search and export.
extension AppState {
    // MARK: Edits over imported rows

    var categoryNames: [String] { overlay.categoryNames(in: rawSnapshot) }
    var searchResults: [LedgerTransaction] { query.results(in: snapshot) }

    /// The saved edit for the transaction a row shows. Split lines share their transaction's edit.
    func edit(for row: LedgerTransaction) -> TransactionEdit { overlay.edits[row.ledgerKey] ?? TransactionEdit() }

    /// Sets a row's category, or with nil restores the one imports gave it. On a split line it changes that line.
    @discardableResult
    func setCategory(_ category: String?, for row: LedgerTransaction) -> Bool {
        let key = row.ledgerKey
        let category = category?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if row.splitParentID != nil {
            guard let category, var lines = overlay.splits[key], let index = splitIndex(of: row), lines.indices.contains(index) else { return false }
            lines[index].category = category
            return setSplit(lines, for: row)
        }
        var edit = edit(for: row)
        edit.category = category
        // A category the person chooses ends any transfer they confirmed for this row.
        let linked = overlay.linkedTransfers.first { $0.outflow == key || $0.inflow == key }
        return changeOverlay { overlay in
            overlay.edits[key] = edit.isEmpty ? nil : edit
            if let linked { overlay.linkedTransfers.remove(linked) }
        } personal: { store in
            try store.setEdit(edit, for: key)
            if let linked { try store.setTransfer(linked, linked: nil) }
        }
    }

    @discardableResult
    func renameMerchant(_ name: String?, for row: LedgerTransaction) -> Bool {
        var edit = edit(for: row)
        edit.merchant = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return save(edit, for: row.ledgerKey)
    }

    @discardableResult
    func setNote(_ note: String?, for row: LedgerTransaction) -> Bool {
        var edit = edit(for: row)
        edit.note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return save(edit, for: row.ledgerKey)
    }

    /// Hides a row everywhere. Hidden rows stay in the ledger, so the next import can't bring them back.
    @discardableResult
    func setHidden(_ hidden: Bool, for row: LedgerTransaction) -> Bool {
        var edit = edit(for: row)
        edit.isHidden = hidden
        return save(edit, for: row.ledgerKey)
    }

    /// Removes a hand-entered transaction for good, and hides an imported one.
    func deleteTransaction(_ row: LedgerTransaction) async -> Bool {
        let key = row.ledgerKey
        guard !isSample, let store, (try? store.isManual(key)) == true else { return setHidden(true, for: row) }
        return await changeHistory { try $0.deleteManualTransaction(key) } != nil
    }

    // MARK: Splits

    /// Splits the transaction a row shows into parts that add up to it, or with nil makes it whole.
    @discardableResult
    func setSplit(_ lines: [SplitLine]?, for row: LedgerTransaction) -> Bool {
        let key = row.ledgerKey
        if let lines {
            guard let total = rawSnapshot.transactions.first(where: { TransactionKey($0) == key })?.amount,
                  SplitLine.isValid(lines, total: total) else {
                errorMessage = LedgerStoreError.invalidSplit.localizedDescription
                return false
            }
        }
        return changeOverlay { $0.splits[key] = lines } personal: { try $0.setSplit(lines, for: key) }
    }

    /// Saves several edits at once, as one change. An empty edit removes the saved one.
    @discardableResult
    func setEdits(_ edits: [TransactionKey: TransactionEdit]) -> Bool {
        guard !edits.isEmpty else { return true }
        return changeOverlay { overlay in
            for (key, edit) in edits { overlay.edits[key] = edit.isEmpty ? nil : edit }
        } personal: { store in
            for (key, edit) in edits { try store.setEdit(edit, for: key) }
        }
    }

    private func splitIndex(of row: LedgerTransaction) -> Int? {
        guard let parent = row.splitParentID, row.id.hasPrefix(parent + "#split-") else { return nil }
        return Int(row.id.dropFirst(parent.count + 7)).map { $0 - 1 }
    }

    // MARK: Transfers

    @discardableResult
    func confirmTransfer(_ pair: TransferPair) -> Bool {
        changeOverlay { overlay in
            overlay.rejectedTransfers.remove(pair)
            overlay.linkedTransfers = overlay.linkedTransfers.filter {
                $0.outflow != pair.outflow && $0.inflow != pair.inflow && $0.outflow != pair.inflow && $0.inflow != pair.outflow
            }
            overlay.linkedTransfers.insert(pair)
        } personal: { try $0.setTransfer(pair, linked: true) }
    }

    /// Records that a pair isn't a transfer, so it's never matched or suggested again.
    @discardableResult
    func rejectTransfer(_ pair: TransferPair) -> Bool {
        changeOverlay { overlay in
            overlay.linkedTransfers.remove(pair)
            overlay.rejectedTransfers.insert(pair)
        } personal: { try $0.setTransfer(pair, linked: false) }
    }

    /// Forgets a decision about a pair, so Stashed matches or suggests it again as it would have.
    @discardableResult
    func forgetTransfer(_ pair: TransferPair) -> Bool {
        changeOverlay { overlay in
            overlay.linkedTransfers.remove(pair)
            overlay.rejectedTransfers.remove(pair)
        } personal: { try $0.setTransfer(pair, linked: nil) }
    }

    /// Says the transfer a row belongs to isn't one.
    @discardableResult
    func endTransfer(for row: LedgerTransaction) -> Bool {
        guard let peer = row.transferPeer else { return false }
        let key = row.ledgerKey
        return rejectTransfer(row.amount < 0 ? TransferPair(outflow: key, inflow: peer) : TransferPair(outflow: peer, inflow: key))
    }

    // MARK: Rules and categories

    @discardableResult
    func saveRules(_ rules: [CategoryRule]) -> Bool {
        changeOverlay { $0.rules = rules } personal: { try $0.saveRules(rules) }
    }

    /// How many imported transactions a rule would recategorize.
    func matchCount(of rule: CategoryRule) -> Int { rawSnapshot.transactions.filter(rule.matches).count }

    @discardableResult
    func addCategory(_ name: String) -> Bool {
        guard let name = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { return false }
        return changeOverlay { overlay in
            if !overlay.customCategories.contains(where: { SpendingCategory.key($0) == SpendingCategory.key(name) }) {
                overlay.customCategories.append(name)
            }
        } personal: { try $0.addCategory(name) }
    }

    /// Renames a category everywhere. Renaming onto an existing category merges the two.
    @discardableResult
    func renameCategory(_ old: String, to new: String) -> Bool {
        guard let new = new.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { return false }
        guard !SpendingCategory.isReserved(old) else {
            errorMessage = LedgerStoreError.invalidCategory.localizedDescription
            return false
        }
        if isSample {
            updatePreferences { preferences in
                for index in preferences.budgets.indices where SpendingCategory.key(preferences.budgets[index].category) == SpendingCategory.key(old) {
                    preferences.budgets[index].category = new
                }
                for index in preferences.cards.indices where SpendingCategory.key(preferences.cards[index].category) == SpendingCategory.key(old) {
                    preferences.cards[index].category = new
                }
            }
        }
        let changed = changeOverlay { $0.rename(old, to: new) } personal: { try $0.renameCategory(old, to: new) }
        if changed, !isSample, let store, let plans = try? store.workspace() { preferences = plans }
        return changed
    }

    @discardableResult
    func renameAccount(_ id: String, to name: String?) -> Bool {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return changeOverlay { $0.accountNames[id] = name } personal: { try $0.renameAccount(id, to: name) }
    }

    // MARK: History

    /// Adds a transaction the person entered by hand.
    func addTransaction(accountID: String, date: Date, merchant: String, amount: Decimal, category: String, note: String? = nil) async -> Bool {
        guard let merchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty, amount != 0 else { return false }
        let row = LedgerTransaction(id: "manual-" + UUID().uuidString, accountID: accountID, date: date, merchant: merchant,
                                    amount: amount, category: category.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Uncategorized")
        let saved = await changeHistory { (store: LedgerStore) throws -> Void in
            try store.addTransaction(row)
            if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                try store.setEdit(TransactionEdit(note: note), for: TransactionKey(row))
            }
        } != nil
        if saved { notice = "Transaction added." }
        return saved
    }

    /// Changes the date, merchant, amount or category of a hand-entered transaction.
    func updateTransaction(_ row: LedgerTransaction) async -> Bool {
        await changeHistory { try $0.updateManualTransaction(row) } != nil
    }

    func isHandEntered(_ row: LedgerTransaction) -> Bool {
        guard !isSample, let store else { return false }
        return (try? store.isManual(row.ledgerKey)) ?? false
    }

    /// Undoes an import: what only it reported goes, and the rest shows as other imports reported it.
    func undoImport(_ id: UUID) async -> UndoSummary? {
        let summary = await changeHistory { try $0.undoImport(id) }
        if let summary {
            let removed = summary.removedTransactions
            notice = removed == 0 ? "Import undone. Other imports still include its transactions." :
                "Import undone. Removed \(removed) transaction\(removed == 1 ? "" : "s")."
        }
        return summary
    }

    func deleteAccount(_ id: String) async -> Bool {
        let name = snapshot.accounts.first { $0.id == id }?.name ?? "The account"
        let deleted = await changeHistory { try $0.deleteAccount(id) } != nil
        if deleted {
            if ledgerRequest?.accountID == id { ledgerRequest = nil }
            notice = "\(name) and its transactions were deleted."
        }
        return deleted
    }

    // MARK: Export

    /// Writes rows as a CSV file that spreadsheets open safely.
    func exportCSV(_ rows: [LedgerTransaction], to url: URL) throws {
        try LedgerCSV.data(rows, accounts: snapshot.accounts).write(to: url, options: [.atomic])
    }

    // MARK: Plumbing

    private func save(_ edit: TransactionEdit, for key: TransactionKey) -> Bool {
        changeOverlay { $0.edits[key] = edit.isEmpty ? nil : edit } personal: { try $0.setEdit(edit, for: key) }
    }

    /// Applies an overlay change to the sample in memory, or saves it to the personal ledger.
    private func changeOverlay(_ sample: (inout LedgerOverlay) -> Void, personal: (LedgerStore) throws -> Void) -> Bool {
        guard isReady, !isLocked, !isBusy else { return false }
        if isSample {
            sample(&sampleOverlay)
            present(rawSnapshot, overlay: sampleOverlay)
            return true
        }
        guard let store else { errorMessage = AppIssue.workspaceUnavailable.localizedDescription; return false }
        do {
            try personal(store)
            present(rawSnapshot, overlay: try store.overlay())
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Changes which rows the personal ledger holds, then reloads it in the background.
    private func changeHistory<Value: Sendable>(_ work: @escaping @Sendable (LedgerStore) throws -> Value) async -> Value? {
        guard personalReady, let store else { return nil }
        let result = ResultBox<Value>()
        let done = await performOperation { [self] in
            let (value, ledger, edits, history) = try await Self.background {
                (try work(store), try store.snapshot(), try store.overlay(), try store.imports())
            }
            present(ledger, overlay: edits, imports: history)
            await refreshReminders()
            result.value = value
        }
        return done ? result.value : nil
    }
}

@MainActor private final class ResultBox<Value> { var value: Value? }

private extension LedgerOverlay {
    /// The sample's in-memory version of `LedgerStore.renameCategory`.
    mutating func rename(_ old: String, to new: String) {
        let oldKey = SpendingCategory.key(old)
        func matches(_ name: String?) -> Bool { name.map { SpendingCategory.key($0) == oldKey } ?? false }
        for (from, name) in categoryAliases where matches(name) { categoryAliases[from] = new }
        if oldKey != SpendingCategory.key(new) { categoryAliases[SpendingCategory.key(new)] = nil }
        categoryAliases[oldKey] = new
        for (key, edit) in edits where matches(edit.category) { edits[key]?.category = new }
        for (key, lines) in splits { splits[key] = lines.map { matches($0.category) ? SplitLine(category: new, amount: $0.amount, note: $0.note) : $0 } }
        for index in rules.indices where matches(rules[index].category) { rules[index].category = new }
        if let index = customCategories.firstIndex(where: matches) {
            customCategories.remove(at: index)
            if !customCategories.contains(where: { SpendingCategory.key($0) == SpendingCategory.key(new) }) {
                customCategories.insert(new, at: index)
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
