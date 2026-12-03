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
    public var category: String
    public var amount: Decimal
    public var note: String?

    public init(category: String, amount: Decimal, note: String? = nil) {
        self.category = category
        self.amount = amount
        self.note = note
    }

    /// A split needs two or more non-zero parts that add up exactly to the transaction.
    public static func isValid(_ lines: [SplitLine], total: Decimal) -> Bool {
        lines.count >= 2 && lines.allSatisfy { $0.amount != 0 && !$0.amount.isNaN &&
            !$0.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } &&
            lines.reduce(0) { $0 + $1.amount } == total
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

    public func category(_ name: String) -> String { categoryAliases[SpendingCategory.key(name)] ?? name }

    /// Built-in, created and in-use categories, each once, built-ins first.
    public func categoryNames(in ledger: LedgerSnapshot) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        let candidates = MerchantCategorizer.standardCategories + customCategories + ledger.transactions.map(\.category) +
            rules.map(\.category) + edits.values.compactMap(\.category)
        for name in candidates.map(category) where seen.insert(SpendingCategory.key(name)).inserted && !name.isEmpty {
            names.append(name)
        }
        return names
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
    public func presented(with overlay: LedgerOverlay) -> PresentedLedger {
        let patterns = overlay.rules.map { MerchantText.normalized($0.pattern) }
        var rows = transactions.map { original -> LedgerTransaction in
            var row = original
            row.category = overlay.category(row.category)
            let merchant = overlay.rules.isEmpty ? "" : MerchantText.normalized(original.merchant)
            if let index = overlay.rules.indices.first(where: { overlay.rules[$0].matches(original, merchant: merchant, pattern: patterns[$0]) }) {
                let rule = overlay.rules[index]
                row.category = rule.category
                if let merchant = rule.merchant, !merchant.isEmpty { row.merchant = merchant }
            }
            return row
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
            return !rows[position].isPending && !isHidden(key) && overlay.splits[key] == nil && !paired.contains(key)
        }
        for pair in overlay.linkedTransfers.sorted(by: TransferMatcher.order)
        where eligible(pair.outflow) && eligible(pair.inflow) && rows[index[pair.outflow]!].amount < 0 {
            link(pair)
        }
        let candidates = rows.filter { row in
            let key = TransactionKey(row)
            return eligible(key) && overlay.edits[key]?.category == nil
        }
        let matches = TransferMatcher.matches(candidates, accounts: accounts, excluding: overlay.rejectedTransfers)
        var suggested: [TransferPair] = []
        for match in matches {
            if match.isClear { link(match.pair) } else { suggested.append(match.pair) }
        }

        var visible: [LedgerTransaction] = []
        var hidden: [LedgerTransaction] = []
        for var row in rows {
            let key = TransactionKey(row)
            if let edit = overlay.edits[key] {
                if let category = edit.category { row.category = category; row.transferPeer = nil }
                if let merchant = edit.merchant { row.merchant = merchant }
                row.note = edit.note
                if edit.isHidden { hidden.append(row); continue }
            }
            if let lines = overlay.splits[key], SplitLine.isValid(lines, total: row.amount) {
                for (offset, line) in lines.enumerated() {
                    visible.append(LedgerTransaction(id: row.id + "#split-\(offset + 1)", accountID: row.accountID, date: row.date,
                                                     merchant: row.merchant, amount: line.amount, category: line.category,
                                                     isPending: row.isPending, note: line.note ?? row.note, splitParentID: row.id))
                }
                continue
            }
            visible.append(row)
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
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
