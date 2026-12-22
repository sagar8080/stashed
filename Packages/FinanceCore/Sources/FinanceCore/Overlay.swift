import Foundation

/// Where a set of ledger rows came from.
public struct ImportSource: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        /// A statement file the person imported.
        case statement
        /// A bank sync.
        case sync
        /// A transaction the person entered by hand.
        case manual
        /// Rows that were already in the ledger before it kept import history.
        case earlier
    }

    public var kind: Kind
    public var label: String

    public init(_ kind: Kind, label: String) {
        self.kind = kind
        self.label = label
    }
}

/// One import, sync or hand-entered transaction in the ledger's history.
public struct ImportRecord: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let source: ImportSource
    public let importedAt: Date
    public let accountIDs: [String]
    public let transactionCount: Int
    /// Transactions that no other import reported. Undoing this import removes them.
    public let exclusiveCount: Int
    public let firstDate: Date?
    public let lastDate: Date?

    public init(id: UUID, source: ImportSource, importedAt: Date, accountIDs: [String], transactionCount: Int,
                exclusiveCount: Int, firstDate: Date?, lastDate: Date?) {
        self.id = id
        self.source = source
        self.importedAt = importedAt
        self.accountIDs = accountIDs
        self.transactionCount = transactionCount
        self.exclusiveCount = exclusiveCount
        self.firstDate = firstDate
        self.lastDate = lastDate
    }
}

/// What undoing an import changed.
public struct UndoSummary: Sendable, Equatable {
    /// Transactions only that import reported, now gone with any edits to them.
    public var removedTransactions = 0
    /// Transactions another import also reported, now shown as that import reported them.
    public var revertedTransactions = 0
    /// Accounts with nothing left in the ledger, now gone.
    public var removedAccounts = 0

    public init() {}
}

/// The person's changes to one transaction. Imports never overwrite them.
public struct TransactionEdit: Codable, Equatable, Sendable {
    public var category: String?
    public var merchant: String?
    public var note: String?
    /// Hidden transactions stay in the ledger, so a later import can't bring them back, but count nowhere.
    public var isHidden: Bool

    public init(category: String? = nil, merchant: String? = nil, note: String? = nil, isHidden: Bool = false) {
        self.category = category
        self.merchant = merchant
        self.note = note
        self.isHidden = isHidden
    }

    public var isEmpty: Bool { category == nil && merchant == nil && note == nil && !isHidden }
}

/// Sets the category, and optionally a cleaner merchant name, of every transaction it matches.
public struct CategoryRule: Identifiable, Codable, Equatable, Sendable {
    public enum Match: String, Codable, Sendable, CaseIterable { case contains, startsWith, exactly }
    public enum Direction: String, Codable, Sendable, CaseIterable { case outflow, inflow }

    public var id: UUID
    /// Compared with the imported merchant name, ignoring case, accents and punctuation.
    public var pattern: String
    public var match: Match
    public var accountID: String?
    public var direction: Direction?
    /// Inclusive bounds on the amount's size, whatever its sign.
    public var minimum: Decimal?
    public var maximum: Decimal?
    public var category: String
    public var merchant: String?

    public init(id: UUID = UUID(), pattern: String, match: Match = .contains, accountID: String? = nil,
                direction: Direction? = nil, minimum: Decimal? = nil, maximum: Decimal? = nil,
                category: String, merchant: String? = nil) {
        self.id = id
        self.pattern = pattern
        self.match = match
        self.accountID = accountID
        self.direction = direction
        self.minimum = minimum
        self.maximum = maximum
        self.category = category
        self.merchant = merchant
    }

    public func matches(_ row: LedgerTransaction) -> Bool {
        matches(row, merchant: MerchantText.normalized(row.merchant), pattern: MerchantText.normalized(pattern))
    }

    /// Matches with the merchant and pattern already normalized, so a pass over the ledger normalizes each once.
    func matches(_ row: LedgerTransaction, merchant: String, pattern wanted: String) -> Bool {
        guard !wanted.isEmpty else { return false }
        if let accountID, row.accountID != accountID { return false }
        switch direction {
        case .outflow?: if row.amount >= 0 { return false }
        case .inflow?: if row.amount <= 0 { return false }
        case nil: break
        }
        let size = abs(row.amount)
        if let minimum, size < minimum { return false }
        if let maximum, size > maximum { return false }
        switch match {
        case .contains: return merchant.contains(wanted)
        case .startsWith: return merchant.hasPrefix(wanted)
        case .exactly: return merchant == wanted
        }
    }
}

/// One part of a split transaction, in the transaction's currency and sign.
public struct SplitLine: Codable, Equatable, Sendable {
    public var identity: String?
    public var category: String
    public var amount: Decimal
    public var note: String?

    public init(category: String, amount: Decimal, note: String? = nil) {
        self.category = category
        self.amount = amount
        self.note = note
    }

    /// A split divides one signed transaction. It cannot create a balancing
    /// credit, a larger debit or a rounded-away remainder.
    public static func isValid(_ lines: [SplitLine], total: Decimal) -> Bool {
        guard lines.count >= 2, !total.isNaN, total != 0 else { return false }
        var sum = Decimal.zero
        for line in lines {
            guard !line.amount.isNaN, line.amount != 0, (line.amount < 0) == (total < 0),
                  !line.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            var part = line.amount, result = Decimal.zero
            guard NSDecimalAdd(&result, &sum, &part, .plain) == .noError else { return false }
            sum = result
        }
        return sum == total
    }

    public static func isValid(_ lines: [SplitLine], total: Decimal, currency: String) -> Bool {
        CurrencyPrecision.isExact(total, currency: currency) &&
            lines.allSatisfy { CurrencyPrecision.isExact($0.amount, currency: currency) } &&
            isValid(lines, total: total)
    }
}

/// Money leaving one of the person's accounts and arriving in another.
public struct TransferPair: Hashable, Codable, Sendable {
    public let outflow: TransactionKey
    public let inflow: TransactionKey

    public init(outflow: TransactionKey, inflow: TransactionKey) {
        self.outflow = outflow
        self.inflow = inflow
    }
}

/// Everything the person has layered over the imported ledger.
public struct LedgerOverlay: Equatable, Sendable {
    public var evidence = LedgerEvidence()
    /// Random per workspace, with no merchant text in a masked row's identity.
    public var privateMerchantIDs: [String: UUID] = [:]
    public var privateMerchants: Set<String> {
        get { Set(privateMerchantIDs.keys) }
        set { privateMerchantIDs = Dictionary(uniqueKeysWithValues: newValue.map { ($0, privateMerchantIDs[$0] ?? UUID()) }) }
    }
    public var localCategories: [TransactionKey: LocalSpendingCategory] = [:]
    public var edits: [TransactionKey: TransactionEdit]
    /// Applied in order; the first match wins.
    public var rules: [CategoryRule]
    public var splits: [TransactionKey: [SplitLine]]
    /// Pairs the person confirmed as transfers.
    public var linkedTransfers: Set<TransferPair>
    /// Pairs the person said are not transfers, so they're never suggested again.
    public var rejectedTransfers: Set<TransferPair>
    /// Renamed categories, keyed by `SpendingCategory.key` of the old name.
    public var categoryAliases: [String: String]
    /// Categories the person created, in their order.
    public var customCategories: [String]
    public var accountNames: [String: String]
    /// Account types the person corrected. Later imports and syncs report their own type and never replace these.
    public var accountKinds: [String: AccountKind] = [:]
    /// The group the person put a category in, keyed by `SpendingCategory.key`. Built-in placements apply otherwise.
    public var categoryGroups: [String: String] = [:]
    /// Categories the person put away, as `SpendingCategory.key` to name. They leave the pickers but stay on rows that use them.
    public var hiddenCategories: [String: String] = [:]
    /// Pairs of accounts the person said are not one account, as `AccountMatch.id`.
    public var distinctAccounts: Set<String> = []
    /// The last four digits of each account's number, where the person or a statement gave them.
    public var accountSuffixes: [String: String] = [:]

    public init(edits: [TransactionKey: TransactionEdit] = [:], rules: [CategoryRule] = [], splits: [TransactionKey: [SplitLine]] = [:],
                linkedTransfers: Set<TransferPair> = [], rejectedTransfers: Set<TransferPair> = [],
                categoryAliases: [String: String] = [:], customCategories: [String] = [], accountNames: [String: String] = [:]) {
        self.edits = edits
        self.rules = rules
        self.splits = splits
        self.linkedTransfers = linkedTransfers
        self.rejectedTransfers = rejectedTransfers
        self.categoryAliases = categoryAliases
        self.customCategories = customCategories
        self.accountNames = accountNames
    }

    /// Accounts with the person's corrected types. Transfers, debts and investments follow the type.
    public func corrected(_ accounts: [FinancialAccount]) -> [FinancialAccount] {
        guard !accountKinds.isEmpty else { return accounts }
        return accounts.map { account in
            var result = account
            result.kind = accountKinds[account.id] ?? account.kind
            return result
        }
    }

    public func category(_ name: String) -> String { categoryAliases[SpendingCategory.key(name)] ?? name }

    public func group(of category: String) -> String { CategoryCatalog.group(of: category, placements: categoryGroups) }

    /// Keeps a renamed category in the group it had, unless the new name already has a place.
    public mutating func carryGroup(from old: String, to new: String) {
        let oldKey = SpendingCategory.key(old), newKey = SpendingCategory.key(new)
        guard oldKey != newKey else { return }
        let previous = group(of: old)
        categoryGroups[oldKey] = nil
        if categoryGroups[newKey] == nil, CategoryCatalog.builtInGroup(of: new) == nil, previous != CategoryCatalog.customGroup {
            categoryGroups[newKey] = previous
        }
    }

    /// Counts every rule independently, even when earlier rules win at presentation.
    public func ruleMatchCounts(in ledger: LedgerSnapshot) throws -> [Int] {
        guard !rules.isEmpty else { return [] }
        let patterns = rules.map { MerchantText.normalized($0.pattern) }
        var names = MerchantText.Index()
        var counts = [Int](repeating: 0, count: rules.count)
        for row in ledger.transactions {
            try Task.checkCancellation()
            let merchant = names.value(for: row.merchant)
            for index in rules.indices where rules[index].matches(row, merchant: merchant, pattern: patterns[index]) {
                counts[index] += 1
            }
        }
        return counts
    }

    /// Built-in, created and in-use categories, each once, built-ins first.
    public func categoryNames(in ledger: LedgerSnapshot) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        // The same category may appear on thousands of rows. Only resolve aliases
        // and normalize each distinct spelling once, preserving first-seen order.
        var spellings = Set<String>()
        func append(_ raw: String) {
            guard spellings.insert(raw).inserted else { return }
            let name = category(raw)
            if seen.insert(SpendingCategory.key(name)).inserted && !name.isEmpty { names.append(name) }
        }
        MerchantCategorizer.standardCategories.forEach(append)
        customCategories.forEach(append)
        for row in ledger.transactions { append(row.category) }
        for rule in rules { append(rule.category) }
        for edit in edits.values { if let name = edit.category { append(name) } }
        return names
    }

    /// `categoryNames` without the ones the person hid.
    public func visibleCategoryNames(in ledger: LedgerSnapshot) -> [String] {
        categoryNames(in: ledger).filter { hiddenCategories[SpendingCategory.key($0)] == nil }
    }
}

extension LedgerOverlay {
    public static let privateLabel = "Others – Personal"

    public func isPrivate(_ original: LedgerTransaction) -> Bool {
        privateID(for: original) != nil
    }

    private func privateID(for original: LedgerTransaction) -> UUID? {
        guard !privateMerchantIDs.isEmpty else { return nil }
        return privateMerchantIDs[MerchantName.key(original.merchant)]
    }

    public func localCategory(for original: LedgerTransaction) -> LocalSpendingCategory? {
        let key = original.ledgerKey
        guard let suggestion = localCategories[key], suggestion.matches(original),
              edits[key]?.category == nil, edits[key]?.merchant == nil, splits[key] == nil, evidence.overrides[key] == nil,
              category(original.category) == original.category,
              !rules.contains(where: { $0.matches(original) }) else { return nil }
        return suggestion
    }

    /// Apply only after matching and accounting. A private label cannot change an
    /// event's purpose, and even a stale suggestion cannot move money between flows.
    func applyLabels(to row: inout LedgerTransaction, original: LedgerTransaction) {
        if row.splitParentID == nil, row.transferPeer == nil, row.category == original.category,
           row.economicKind == .expense || (row.economicKind == nil && SpendingCategory.key(row.category) == "unclassified purchases"),
           let local = localCategory(for: original) {
            row.category = category(local.category)
        }
        if let id = privateID(for: original) {
            row.privateMerchantID = id
            row.merchant = Self.privateLabel
            row.note = nil
        }
    }
}

/// The ledger as views and analytics read it.
public struct PresentedLedger: Equatable, Sendable {
    /// Visible rows with every edit, rule, transfer and split applied. Split transactions appear as their lines.
    public var snapshot: LedgerSnapshot
    /// Hidden transactions, as they would appear if shown again.
    public var hidden: [LedgerTransaction]
    /// Likely transfers that need the person's confirmation.
    public var suggestedTransfers: [TransferPair]

    public init(snapshot: LedgerSnapshot = LedgerSnapshot(), hidden: [LedgerTransaction] = [], suggestedTransfers: [TransferPair] = []) {
        self.snapshot = snapshot
        self.hidden = hidden
        self.suggestedTransfers = suggestedTransfers
    }
}

extension LedgerSnapshot {
    /// Applies the overlay in a fixed order of precedence. For a category:
    /// the person's own edit, then a confirmed transfer, then the first matching rule,
    /// then a clear automatic transfer match, then the imported category under any rename.
    public func presented(with overlay: LedgerOverlay, calendar: Calendar = .current) -> PresentedLedger {
        let accounts = overlay.corrected(accounts)
        let patterns = overlay.rules.map { MerchantText.normalized($0.pattern) }
        var names = MerchantText.Index()
        var protectedByRule = Set<TransactionKey>()
        var rows = transactions.map { original -> LedgerTransaction in
            var row = original
            row.transferPeer = nil
            row.category = overlay.category(row.category)
            let merchant = overlay.rules.isEmpty ? "" : names.value(for: original.merchant)
            if let index = overlay.rules.indices.first(where: { overlay.rules[$0].matches(original, merchant: merchant, pattern: patterns[$0]) }) {
                let rule = overlay.rules[index]
                row.category = rule.category
                if !SpendingCategory.isTransfer(rule.category) { protectedByRule.insert(TransactionKey(original)) }
                if let merchant = rule.merchant, !merchant.isEmpty { row.merchant = merchant }
            }
            return row
        }
        // Money arriving in a card or loan account pays the debt down or reverses a charge. It is never income.
        let debts = Set(accounts.filter { $0.kind == .credit || $0.kind == .loan }.map(\.id))
        for position in rows.indices where rows[position].amount > 0 && debts.contains(rows[position].accountID) {
            let category = rows[position].category
            guard SpendingCategory.isIncome(category), !SpendingCategory.isTransfer(category) else { continue }
            rows[position].category = TransferMatcher.readsAsPayment(rows[position].merchant) ? "Credit Card Payment" : "Card credit"
        }
        let index = Dictionary(rows.indices.map { (TransactionKey(rows[$0]), $0) }, uniquingKeysWith: { first, _ in first })
        func isHidden(_ key: TransactionKey) -> Bool { overlay.edits[key]?.isHidden == true }

        // A transfer needs both sides visible, posted and whole.
        var paired = Set<TransactionKey>()
        func link(_ pair: TransferPair) {
            guard let out = index[pair.outflow], let into = index[pair.inflow] else { return }
            rows[out].category = "Transfer"
            rows[out].transferPeer = pair.inflow
            rows[into].category = "Transfer"
            rows[into].transferPeer = pair.outflow
            paired.formUnion([pair.outflow, pair.inflow])
        }
        func eligible(_ key: TransactionKey) -> Bool {
            guard let position = index[key] else { return false }
            return !rows[position].isPending && !isHidden(key) && overlay.splits[key] == nil && !paired.contains(key) &&
                (overlay.evidence.ownership[key.accountID] ?? .owned) == .owned &&
                (overlay.evidence.overrides[key]?.isMovement ?? true)
        }
        let currencies = Dictionary(grouping: accounts, by: \.id).compactMapValues { group in
            group.count == 1 ? group[0].currency.uppercased() : nil
        }
        let kinds = Dictionary(accounts.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        func compatible(_ pair: TransferPair) -> Bool {
            let purpose = EconomicKind.paired(from: kinds[pair.outflow.accountID], to: kinds[pair.inflow.accountID])
            return [pair.outflow, pair.inflow].allSatisfy { key in
                guard (overlay.evidence.overrides[key] ?? purpose) == purpose else { return false }
                guard let label = overlay.edits[key]?.category else { return true }
                guard SpendingCategory.isTransfer(label) else { return false }
                if SpendingCategory.isSavingsTransfer(label) { return purpose == .savings }
                if SpendingCategory.key(label).contains("card") { return purpose == .cardPayment }
                return true
            }
        }
        var claims = [TransactionKey: Int]()
        for pair in overlay.linkedTransfers {
            claims[pair.outflow, default: 0] += 1
            claims[pair.inflow, default: 0] += 1
        }
        for pair in overlay.linkedTransfers.sorted(by: TransferMatcher.order) {
            guard claims[pair.outflow] == 1, claims[pair.inflow] == 1, !overlay.rejectedTransfers.contains(pair),
                  eligible(pair.outflow), eligible(pair.inflow), compatible(pair),
                  pair.outflow.accountID != pair.inflow.accountID,
                  let code = currencies[pair.outflow.accountID], code == currencies[pair.inflow.accountID],
                  let debit = index[pair.outflow], let credit = index[pair.inflow],
                  CurrencyPrecision.isExact(rows[debit].amount, currency: code),
                  rows[debit].amount < 0, rows[credit].amount == -rows[debit].amount else { continue }
            link(pair)
        }
        let candidates = rows.filter { row in
            let key = TransactionKey(row)
            guard claims[key] == nil, !protectedByRule.contains(key) else { return false }
            return eligible(key) &&
                (overlay.edits[key]?.category == nil || SpendingCategory.isTransfer(overlay.edits[key]?.category ?? ""))
        }
        let matches = TransferMatcher.matches(candidates, accounts: accounts, excluding: overlay.rejectedTransfers,
                                              calendar: calendar) { pair in
            guard let credit = index[pair.inflow], LedgerHealth.isUncategorized(transactions[credit].category) else { return false }
            for key in [pair.outflow, pair.inflow] {
                guard let position = index[key], overlay.evidence.overrides[key] == nil,
                      overlay.edits[key]?.category == nil, overlay.edits[key]?.merchant == nil,
                      !overlay.rules.contains(where: { $0.matches(transactions[position]) }) else { return false }
            }
            return true
        }
        var suggested: [TransferPair] = []
        for match in matches {
            let pair = match.pair
            if match.isClear && compatible(pair) { link(pair) } else { suggested.append(pair) }
        }

        var visible: [LedgerTransaction] = []
        var hidden: [LedgerTransaction] = []
        for var row in rows {
            let key = TransactionKey(row)
            if let edit = overlay.edits[key] {
                if let category = edit.category {
                    row.category = category
                    if !SpendingCategory.isTransfer(category) { row.transferPeer = nil }
                }
                if let merchant = edit.merchant { row.merchant = merchant }
                row.note = edit.note
                if edit.isHidden { hidden.append(row); continue }
            }
            if let lines = overlay.splits[key], let code = currencies[row.accountID],
               SplitLine.isValid(lines, total: row.amount, currency: code) {
                for (offset, line) in lines.enumerated() {
                    visible.append(LedgerTransaction(id: row.id + "#split-\(offset + 1)", accountID: row.accountID, date: row.date,
                                                     merchant: row.merchant, amount: line.amount, category: line.category,
                                                     isPending: row.isPending, note: line.note ?? row.note, splitParentID: row.id))
                }
                continue
            }
            visible.append(row)
        }
        if !overlay.privateMerchantIDs.isEmpty || !overlay.localCategories.isEmpty {
            for i in visible.indices {
                if let source = index[visible[i].ledgerKey] { overlay.applyLabels(to: &visible[i], original: transactions[source]) }
            }
            for i in hidden.indices {
                if let source = index[hidden[i].ledgerKey] { overlay.applyLabels(to: &hidden[i], original: transactions[source]) }
            }
        }
        var renamed = accounts
        for index in renamed.indices {
            if let name = overlay.accountNames[renamed[index].id], !name.isEmpty { renamed[index].name = name }
        }
        return PresentedLedger(snapshot: LedgerSnapshot(accounts: renamed, transactions: visible, balances: balances),
                               hidden: hidden, suggestedTransfers: suggested)
    }
}

/// Merchant text compared the way statements vary: case, accents and punctuation ignored.
enum MerchantText {
    /// Local to one ledger pass. No bank descriptors are retained after it ends.
    struct Index {
        private var normalizedNames: [String: String] = [:]

        mutating func value(for raw: String) -> String {
            if let value = normalizedNames[raw] { return value }
            let value = MerchantText.normalized(raw)
            normalizedNames[raw] = value
            return value
        }
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
