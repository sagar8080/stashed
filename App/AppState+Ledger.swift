import AppKit
import Foundation
import FinanceCore
import FinanceStorage
import UniformTypeIdentifiers

/// Changing the ledger: edits over imported rows, rules, splits, transfers and categories,
/// hand-entered transactions, import history, search and export.
extension AppState {
    // MARK: Edits over imported rows

    var categoryNames: [String] { overlay.categoryNames(in: rawSnapshot) }

    /// The saved edit for the transaction a row shows. Split lines share their transaction's edit.
    func edit(for row: LedgerTransaction) -> TransactionEdit { overlay.edits[row.ledgerKey] ?? TransactionEdit() }

    func isPrivateMerchant(_ row: LedgerTransaction) -> Bool {
        guard !overlay.privateMerchantIDs.isEmpty else { return false }
        return rawSnapshot.transactions.first { TransactionKey($0) == row.ledgerKey }.map(overlay.isPrivate) ?? false
    }

    @discardableResult
    func setPrivateMerchant(_ enabled: Bool, for row: LedgerTransaction) -> Bool {
        guard let original = rawSnapshot.transactions.first(where: { TransactionKey($0) == row.ledgerKey }) else { return false }
        return setPrivateMerchant(enabled, named: original.merchant)
    }

    @discardableResult
    func setPrivateMerchant(_ enabled: Bool, named merchant: String) -> Bool {
        let key = MerchantName.key(merchant)
        guard !key.isEmpty, isReady, !isLocked, !isBusy else { return false }
        var keys = overlay.privateMerchants
        if enabled { keys.insert(key) } else { keys.remove(key) }
        guard keys != overlay.privateMerchants else { return true }
        var saved: [String: UUID]?
        let changed = changeOverlay { edits in
            if let saved { edits.privateMerchantIDs = saved }
            else { edits.privateMerchants = keys }
        } personal: { saved = try $0.setPrivateMerchants(keys) }
        guard changed else { return false }
        query = LedgerQuery()
        ledgerRequest = nil
        notice = nil
        endAssistantChats()
        if enabled { purchaseMerchant = "" }
        Task { await refreshReminders() }
        return true
    }

    func localCategory(for row: LedgerTransaction) -> LocalSpendingCategory? {
        guard row.economicKind == .expense, row.splitParentID == nil, overlay.localCategories[row.ledgerKey] != nil,
              let original = rawSnapshot.transactions.first(where: { TransactionKey($0) == row.ledgerKey }),
              let suggestion = overlay.localCategory(for: original),
              overlay.category(suggestion.category) == row.category else { return nil }
        return suggestion
    }

    /// Sets a row's category, or with nil restores the one imports gave it. On a split line it changes that line.
    @discardableResult
    func setCategory(_ category: String?, for row: LedgerTransaction) -> Bool {
        let key = row.ledgerKey
        let category = category?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if row.splitParentID != nil {
            guard let category, var lines = overlay.splits[key], let index = row.splitIndex, lines.indices.contains(index) else { return false }
            lines[index].category = category
            return setSplit(lines, for: row)
        }
        var edit = edit(for: row)
        edit.category = category
        // A category the person chooses ends any transfer they confirmed for this row.
        let linked = overlay.linkedTransfers.first { $0.outflow == key || $0.inflow == key }
        return setEdits([key: edit], unlinking: linked)
    }

    @discardableResult
    func renameMerchant(_ name: String?, for row: LedgerTransaction) -> Bool {
        var edit = edit(for: row)
        edit.merchant = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return save(edit, for: row.ledgerKey)
    }

    /// The name the import gave a row, before any rename. Nil for a private merchant.
    func importedMerchant(of row: LedgerTransaction) -> String? {
        guard let original = rawSnapshot.transactions.first(where: { TransactionKey($0) == row.ledgerKey }),
              !overlay.isPrivate(original) else { return nil }
        return original.merchant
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
        guard await changeHistory({ try $0.deleteManualTransaction(key) }) != nil else { return false }
        updateTags { $0.forget([key]) }
        return true
    }

    // MARK: Splits

    /// Splits the transaction a row shows into parts that add up to it, or with nil makes it whole.
    @discardableResult
    func setSplit(_ lines: [SplitLine]?, for row: LedgerTransaction) -> Bool {
        let key = row.ledgerKey
        if let lines {
            guard let total = rawSnapshot.transactions.first(where: { TransactionKey($0) == key })?.amount,
                  let currency = rawSnapshot.accounts.first(where: { $0.id == row.accountID })?.currency,
                  SplitLine.isValid(lines, total: total, currency: currency) else {
                errorMessage = LedgerStoreError.invalidSplit.localizedDescription
                return false
            }
        }
        // The store assigns stable IDs and drops overrides for removed lines.
        return changeOverlay(reload: true) { $0.splits[key] = lines } personal: { try $0.setSplit(lines, for: key) }
    }

    /// Saves several edits, and whole splits, at once as one change. An empty edit removes the saved one, and an
    /// empty split makes its transaction whole.
    @discardableResult
    func setEdits(_ edits: [TransactionKey: TransactionEdit], unlinking pair: TransferPair? = nil,
                  splits: [TransactionKey: [SplitLine]] = [:]) -> Bool {
        guard !edits.isEmpty || !splits.isEmpty else { return true }
        var saved = edits
        return changeOverlay(reload: !splits.isEmpty) { overlay in
            for (key, edit) in saved { overlay.edits[key] = edit.isEmpty ? nil : edit }
            for (key, lines) in splits { overlay.splits[key] = lines.isEmpty ? nil : lines }
            if let pair { overlay.linkedTransfers.remove(pair) }
        } personal: { store in
            saved = try store.setEdits(edits, unlinking: pair, splits: splits)
        }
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
        changeOverlay(reload: true) { $0.rules = rules } personal: { try $0.saveRules(rules) }
    }

    @discardableResult
    func addCategory(_ name: String) -> Bool {
        guard let name = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { return false }
        return changeOverlay(metadataOnly: true) { overlay in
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
        var book = budgetBook
        book.rename(old, to: new)
        if isSample {
            updatePreferences(book: book) { preferences in
                for index in preferences.budgets.indices where SpendingCategory.key(preferences.budgets[index].category) == SpendingCategory.key(old) {
                    preferences.budgets[index].category = new
                }
                for index in preferences.cards.indices {
                    if SpendingCategory.key(preferences.cards[index].category) == SpendingCategory.key(old) { preferences.cards[index].category = new }
                    if var program = preferences.cards[index].program {
                        program.rename(old, to: new)
                        preferences.cards[index].setProgram(program)
                    }
                }
            }
        }
        let changed = changeOverlay(reload: true) { $0.rename(old, to: new) } personal: { try $0.renameCategory(old, to: new) }
        if changed, !isSample, let store, let plans = try? store.workspace() {
            preferences = plans
            if book != budgetBook { updateFeature(BudgetBook.self) { $0 = book } }
        }
        return changed
    }

    /// Puts a category in a group, creating the group by naming it. Nil returns a built-in category to its own group.
    @discardableResult
    func setGroup(_ group: String?, of category: String) -> Bool {
        let group = group?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return changeOverlay { $0.categoryGroups[SpendingCategory.key(category)] = group } personal: { try $0.setGroup(group, of: category) }
    }

    /// How many transactions, rules and budgets use a category.
    func uses(of category: String) -> Int {
        let key = SpendingCategory.key(category)
        return (categoryCounts[key] ?? 0) +
            overlay.rules.filter { SpendingCategory.key($0.category) == key }.count +
            preferences.budgets.filter { SpendingCategory.key($0.category) == key }.count
    }

    /// Removes a category the person made and nothing uses.
    @discardableResult
    func removeCategory(_ name: String) -> Bool {
        guard CategoryCatalog.builtInGroup(of: name) == nil, uses(of: name) == 0 else { return false }
        let key = SpendingCategory.key(name)
        return changeOverlay(metadataOnly: true) { overlay in
            overlay.customCategories.removeAll { SpendingCategory.key($0) == key }
            overlay.categoryGroups[key] = nil
        } personal: { try $0.removeCategory(name) }
    }

    /// Records the last four digits of an account's number, so a statement printed for another account is caught.
    @discardableResult
    func setAccountSuffix(_ suffix: String?, for accountID: String) -> Bool {
        let digits = suffix.map { String($0.filter(\.isNumber).suffix(4)) }?.nilIfEmpty
        // Clearing a manual suffix may reveal one supplied by statements.
        return changeOverlay(reload: digits == nil, metadataOnly: true) { $0.accountSuffixes[accountID] = digits }
            personal: { try $0.setAccountSuffix(digits, for: accountID) }
    }

    struct CategoryIndex: Sendable {
        let groups: [CategoryCatalog.Group]
        let names: [String]
        let counts: [String: Int]
        let spending: [String: [String]]
        let rowPositions: [String: Int]
        let privacy: HistoricalMerchantPrivacy

        nonisolated init(snapshot: LedgerSnapshot, raw: LedgerSnapshot, edits: LedgerOverlay) {
            var usage = [String: Int]()
            let currency = Dictionary(snapshot.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
            var byCurrency = [String: Set<String>]()
            var positions = [String: Int]()
            positions.reserveCapacity(snapshot.transactions.count)
            for (index, row) in snapshot.transactions.enumerated() {
                usage[row.category, default: 0] += 1
                positions[AppState.rowKey(row)] = index
                if let unit = currency[row.accountID], row.contributesToEarningsOrSpending,
                   row.amount < 0 || !SpendingCategory.isIncome(row.category) {
                    byCurrency[unit, default: []].insert(row.category)
                }
            }
            spending = byCurrency.mapValues { $0.sorted() }
            rowPositions = positions
            privacy = HistoricalMerchantPrivacy(snapshot: raw, overlay: edits)
            groups = CategoryCatalog.arranged(edits.visibleCategoryNames(in: snapshot), placements: edits.categoryGroups)
            names = edits.visibleCategoryNames(in: raw)
            counts = Dictionary(usage.map { (SpendingCategory.key($0.key), $0.value) }, uniquingKeysWith: +)
        }
    }

    private var indexedCategories: CategoryIndex {
        // A cache hit must still register the view's dependencies. A new custom
        // category can change picker choices without changing the journal.
        _ = ledgerRevision
        let edits = overlay
        if let categoryIndex { return categoryIndex }
        let index = CategoryIndex(snapshot: snapshot, raw: rawSnapshot, edits: edits)
        categoryIndex = index
        return index
    }

    var merchantRedactions: HistoricalMerchantPrivacy { indexedCategories.privacy }
    var planningCategoryNames: [String] { indexedCategories.spending[currency.uppercased()] ?? [] }

    func presentedRow(id: String) -> LedgerTransaction? {
        guard let index = indexedCategories.rowPositions[id], snapshot.transactions.indices.contains(index) else { return nil }
        return snapshot.transactions[index]
    }

    var categoryCounts: [String: Int] { indexedCategories.counts }
    var categoryGroups: [CategoryCatalog.Group] { indexedCategories.groups }
    var visibleCategoryNames: [String] { indexedCategories.names }

    /// Puts a category away from pickers, or brings it back. Transactions that use it keep it.
    @discardableResult
    func setHidden(_ hidden: Bool, category: String) -> Bool {
        let category = category.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(hidden && SpendingCategory.isReserved(category)) else { return false }
        return changeOverlay { $0.hiddenCategories[SpendingCategory.key(category)] = hidden ? category : nil }
            personal: { try $0.setHidden(hidden, category: category) }
    }

    // MARK: Repair

    /// A legacy dictionary refresh cannot replace a bank category, a
    /// personal decision or the result of current local classification.
    var categoryRefresh: [CategoryRefresh.Change] {
        let linked = Set(plaidAccountIDs.values.joined())
        return staleCategories.filter {
            !linked.contains($0.key.accountID) && !$0.key.transactionID.hasPrefix("plaid-tx:") &&
                overlay.edits[$0.key]?.isHidden != true && overlay.edits[$0.key]?.category == nil &&
                overlay.splits[$0.key] == nil && overlay.evidence.overrides[$0.key] == nil &&
                overlay.localCategories[$0.key] == nil
        }
    }

    /// Applies `categoryRefresh` to the stored rows. Edits and rules still win over what is stored.
    func refreshCategories() async -> Bool {
        let changes = categoryRefresh
        guard !changes.isEmpty, isReady, !isLocked, !isBusy else { return false }
        let count: Int
        if isSample {
            let next = Dictionary(changes.map { ($0.key, $0.to) }, uniquingKeysWith: { first, _ in first })
            var ledger = rawSnapshot
            for index in ledger.transactions.indices {
                if let category = next[TransactionKey(ledger.transactions[index])] { ledger.transactions[index].category = category }
            }
            present(ledger, overlay: sampleOverlay)
            count = changes.count
        } else {
            guard let updated = await changeHistory({ try $0.recategorize(changes) }) else { return false }
            count = updated
        }
        notice = count == 0 ? "Kept the bank’s categories." : "Updated the category of " + Self.count(count, "transaction") + "."
        return true
    }

    /// Hides the second transaction of every pair that looks like one transaction imported twice.
    @discardableResult
    func hideLikelyDuplicates() -> Int {
        var edits: [TransactionKey: TransactionEdit] = [:]
        for pair in health.accounts.flatMap(\.possibleDuplicates) {
            var edit = edit(for: pair.second)
            edit.isHidden = true
            edits[pair.second.ledgerKey] = edit
        }
        guard !edits.isEmpty, setEdits(edits) else { return 0 }
        notice = "Hid " + Self.count(edits.count, "likely duplicate") + ". They stay in the ledger and can be shown again."
        return edits.count
    }

    /// True for an account that came from statements or hand entry, which nothing will report again on its own.
    nonisolated static func isStatementAccount(_ account: FinancialAccount) -> Bool {
        !account.isEnteredByHand && (account.id.hasPrefix("manual-") || account.id.hasPrefix("csv:"))
    }

    /// Pairs of accounts that look like one real account, which the person has not called distinct.
    /// Two connected accounts are never offered: the bank would report the merged one again.
    var accountMatches: [AccountMatch] {
        AccountMatch.suggestions(rawSnapshot.accounts, suffixes: overlay.accountSuffixes, balances: rawSnapshot.balances)
            .filter { !overlay.distinctAccounts.contains($0.id) && !$0.first.isEnteredByHand && !$0.second.isEnteredByHand && (Self.isStatementAccount($0.first) || Self.isStatementAccount($0.second)) }
    }

    @discardableResult
    func keepApart(_ match: AccountMatch) -> Bool {
        changeOverlay(metadataOnly: true) { $0.distinctAccounts.insert(match.id) } personal: { try $0.setDistinct(match.id) }
    }

    /// What merging `source` into `target` would move and what the two already share.
    func mergePreview(_ source: String, into target: String) -> MergeSummary {
        let incoming = rawSnapshot.transactions.filter { $0.accountID == source }.map {
            LedgerTransaction(id: $0.id, accountID: target, date: $0.date, merchant: $0.merchant, amount: $0.amount,
                              category: $0.category, isPending: $0.isPending)
        }
        let overlap = ImportOverlap.sort(incoming: incoming, existing: rawSnapshot.transactions.filter { $0.accountID == target })
        return MergeSummary(moved: overlap.new.count, shared: overlap.known.count + overlap.repeats.count)
    }

    /// Merges one account into another in the personal ledger. A connected account can only be the one kept.
    func mergeAccount(_ source: String, into target: String) async -> MergeSummary? {
        guard let from = rawSnapshot.accounts.first(where: { $0.id == source }), Self.isStatementAccount(from),
              rawSnapshot.accounts.first(where: { $0.id == target })?.isEnteredByHand == false,
              let (summary, moves) = await changeHistory({ store in
                  var moves: [TransactionKey: TransactionKey] = [:]
                  let summary = try store.mergeAccount(source, into: target, following: PlanningRecords.setting) { data, found in
                      moves = found
                      // Records this version can't read stay as they are.
                      guard var records = try? JSONDecoder().decode(PlanningRecords.self, from: data) else { return data }
                      var book = records.tagBook
                      book.rekey(found)
                      try records.setTagBook(book)
                      records.follow(found, from: source, into: target)
                      return try JSONEncoder().encode(records)
                  }
                  return (summary, moves)
              }) else { return nil }
        // The records in memory may have changed since, so they follow on their own. Doing it twice changes nothing.
        updateTags { $0.rekey(moves) }
        updateRecords { $0.follow(moves, from: source, into: target) }
        let decided = reviewDecisions.bills.union(reviewDecisions.notBills)
        if decided.contains(where: { RecurringPayment.id($0, movedFrom: source, to: target) != $0 }) {
            updateDecisions { decisions in
                decisions.bills = Set(decisions.bills.map { RecurringPayment.id($0, movedFrom: source, to: target) })
                decisions.notBills = Set(decisions.notBills.map { RecurringPayment.id($0, movedFrom: source, to: target) })
            }
        }
        if let store, let plans = try? store.workspace() { preferences = plans }
        notice = "Merged " + from.name + ". " + Self.count(summary.moved, "transaction") + " moved, and " +
            String(summary.shared) + " both accounts had " + (summary.shared == 1 ? "is" : "are") + " kept once."
        return summary
    }

    @discardableResult
    func renameAccount(_ id: String, to name: String?) -> Bool {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        return changeOverlay { $0.accountNames[id] = name } personal: { try $0.renameAccount(id, to: name) }
    }

    /// Corrects an account's type here. Later syncs keep the correction. Nil uses the type its bank reports.
    @discardableResult
    func setAccountKind(_ kind: AccountKind?, for id: String) -> Bool {
        let reported = rawSnapshot.accounts.first { $0.id == id }?.kind
        return changeOverlay { $0.accountKinds[id] = kind == reported ? nil : kind } personal: { try $0.setAccountKind(kind, for: id) }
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

    /// Corrects an entry the person typed in. The stored category stays, because category edits are kept apart from it.
    /// A rename saved earlier would hide the corrected name, so it goes.
    func correctEntry(_ row: LedgerTransaction, merchant: String, amount: Decimal, date: Date) async -> Bool {
        guard isHandEntered(row), row.splitParentID == nil,
              var stored = rawSnapshot.transactions.first(where: { TransactionKey($0) == row.ledgerKey }) else { return false }
        if edit(for: row).merchant != nil, !renameMerchant(nil, for: row) { return false }
        stored.merchant = merchant
        stored.amount = amount
        stored.date = date
        return await updateTransaction(stored)
    }

    func isHandEntered(_ row: LedgerTransaction) -> Bool {
        guard !isSample, let store else { return false }
        return (try? store.isManual(row.ledgerKey)) ?? false
    }

    /// Undoes an import: what only it reported goes, and the rest shows as other imports reported it.
    func undoImport(_ id: UUID) async -> UndoSummary? {
        let before = Set(rawSnapshot.transactions.map(TransactionKey.init))
        let summary = await changeHistory { try $0.undoImport(id) }
        if let summary {
            forgetTags(missingSince: before)
            let removed = summary.removedTransactions
            notice = removed == 0 ? "Import undone. Other imports still include its transactions." :
                "Import undone. Removed \(removed) transaction\(removed == 1 ? "" : "s")."
        }
        return summary
    }

    func deleteAccount(_ id: String) async -> Bool {
        let name = snapshot.accounts.first { $0.id == id }?.name ?? "The account"
        let before = Set(rawSnapshot.transactions.map(TransactionKey.init))
        let deleted = await changeHistory { try $0.deleteAccount(id) } != nil
        if deleted {
            forgetTags(missingSince: before)
            if ledgerRequest?.accountID == id { ledgerRequest = nil }
            notice = "\(name) and its transactions were deleted."
        }
        return deleted
    }

    // MARK: Export

    /// Writes rows as a CSV file that spreadsheets open safely.
    func exportCSV(_ rows: [LedgerTransaction], to url: URL) throws {
        let masked = Set(rawSnapshot.transactions.filter(overlay.isPrivate).map(TransactionKey.init))
        let safeRows = rows.map { row in
            guard masked.contains(row.ledgerKey) || overlay.isPrivate(row) else { return row }
            var copy = row
            copy.merchant = LedgerOverlay.privateLabel
            copy.note = nil
            return copy
        }
        let exported = Set(rows.map(\.ledgerKey))
        try LedgerCSV.data(safeRows, accounts: snapshot.accounts, tags: tagNames.filter { exported.contains($0.key) }).write(to: url, options: [.atomic])
    }

    /// Asks where to save the rows. The file is plain text, so the panel says it isn't encrypted.
    func exportTransactions(_ rows: [LedgerTransaction]) {
        guard isReady, !isLocked, !rows.isEmpty else { return }
        let opened = session
        let panel = NSSavePanel()
        panel.title = "Export transactions"
        panel.message = "Saves \(rows.count == 1 ? "1 entry" : "\(rows.count.formatted()) entries") as plain text. The file is not encrypted, so keep it somewhere safe."
        panel.nameFieldStringValue = "Stashed transactions.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url, session == opened, !isLocked else { return }
        do {
            try exportCSV(rows, to: url)
            notice = "Exported \(rows.count == 1 ? "1 entry" : "\(rows.count.formatted()) entries")."
        } catch { errorMessage = "Couldn’t save the export. " + error.localizedDescription }
    }

    func setOwnership(_ ownership: Ownership, for id: String) {
        guard journal != nil, rawSnapshot.accounts.contains(where: { $0.id == id }) else { return }
        _ = changeOverlay { $0.evidence.ownership[id] = ownership } personal: {
            try $0.setOwnership(ownership, accountID: id)
        }
    }

    func setPurpose(_ kind: EconomicKind?, for row: LedgerTransaction) {
        guard row.transferPeer == nil, !row.isPending else { return }
        let key = row.ledgerKey
        let split = row.splitIndex.flatMap { index in
            overlay.splits[key].flatMap { $0.indices.contains(index) ? $0[index].identity : nil }
        }
        guard row.splitParentID == nil || split != nil else { return }
        let id = split.map { TransactionKey(accountID: key.accountID, transactionID: $0) } ?? key
        _ = changeOverlay { $0.evidence.overrides[id] = kind } personal: {
            try $0.setEconomicKind(kind, for: key, splitID: split ?? "")
        }
    }

    // MARK: Plumbing

    private func save(_ edit: TransactionEdit, for key: TransactionKey) -> Bool {
        setEdits([key: edit])
    }

    /// Mirror simple edits only after a successful write. Reload when SQLite
    /// supplies additional changes, such as IDs for new split lines.
    private func changeOverlay(reload: Bool = false, metadataOnly: Bool = false,
                               _ change: (inout LedgerOverlay) -> Void, personal: (LedgerStore) throws -> Void) -> Bool {
        guard isReady, !isLocked, !isBusy else { return false }
        do {
            var next = overlay
            if isSample {
                change(&sampleOverlay)
                next = sampleOverlay
            } else {
                guard let store else { throw AppIssue.workspaceUnavailable }
                try personal(store)
                if reload { next = try store.overlay() }
                else { change(&next) }
            }
            guard next != overlay else { return true }
            if metadataOnly { updateOverlayMetadata(next) }
            else { present(rawSnapshot, overlay: next) }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Changes which rows the personal ledger holds, then reloads it in the background.
    func changeHistory<Value: Sendable>(_ work: @escaping @Sendable (LedgerStore) throws -> Value) async -> Value? {
        guard personalReady, let store else { return nil }
        let result = ResultBox<Value>()
        let done = await performOperation { [self] in
            let refreshLinks = plaid != nil
            let (value, ledger, edits, history, links) = try await Self.background {
                let value = try work(store), ledger = try store.snapshot(), edits = try store.overlay()
                let links = refreshLinks ? try PlaidWorkspace.load(store) : nil
                return (value, ledger, edits, try store.imports(), links)
            }
            let projection = try await preparedLedger(ledger, overlay: edits)
            if let links {
                loadPlaid(links)
                schedulePlaidCatchUp()
            }
            present(ledger, overlay: edits, imports: history, preparation: projection)
            scheduleLocalPurchaseCategories()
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
        carryGroup(from: old, to: new)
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
