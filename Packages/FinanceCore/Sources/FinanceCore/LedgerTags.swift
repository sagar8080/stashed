import Foundation

/// A label of the person's own, separate from categories. One transaction can have several.
public struct LedgerTag: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    /// The group this tag stands for in Receipts and taxes. A transaction has at most one of these.
    public var taxGroup: String?

    public init(id: String = UUID().uuidString, name: String, taxGroup: String? = nil) {
        self.id = id
        self.name = name
        self.taxGroup = taxGroup
    }
}

/// What the transactions with one tag come to in one currency.
public struct TagTotal: Equatable, Sendable, Identifiable {
    public let currency: String
    public internal(set) var moneyIn: Decimal = 0
    /// Positive.
    public internal(set) var moneyOut: Decimal = 0
    /// Tagged transactions that count, each once however many parts it is split into.
    public internal(set) var transactions = 0
    /// Tagged transactions with nothing that counts: transfers, pending ones and changes in value.
    public internal(set) var leftOut = 0
    public var id: String { currency }
}

/// The person's tags and which transactions have them. Kept by transaction, never by split line, so
/// every part of a split has the same tags and an import that reports the transaction again keeps them.
public struct TagBook: Codable, Equatable, Sendable {
    /// In the person's order.
    public private(set) var tags: [LedgerTag] = []
    /// Tag IDs by `TransactionKey.rowKey`.
    public private(set) var rows: [String: Set<String>] = [:]

    public static let nameLimit = 40

    public init() {}

    private enum CodingKeys: String, CodingKey { case tags, rows }

    // A book saved before a field existed still loads. IDs are saved in order, so the same book saves as the same bytes.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tags = try values.decodeIfPresent([LedgerTag].self, forKey: .tags) ?? []
        rows = (try values.decodeIfPresent([String: [String]].self, forKey: .rows) ?? [:]).mapValues(Set.init)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(tags, forKey: .tags)
        try values.encode(rows.mapValues { $0.sorted() }, forKey: .rows)
    }

    // MARK: Reading

    public func tag(_ id: String) -> LedgerTag? { tags.first { $0.id == id } }

    public func tag(named name: String) -> LedgerTag? {
        let key = Self.key(name)
        return tags.first { Self.key($0.name) == key }
    }

    public func ids(for key: TransactionKey) -> Set<String> { rows[key.rowKey] ?? [] }

    /// A transaction's tags, in the person's order.
    public func tags(for key: TransactionKey) -> [LedgerTag] {
        guard let ids = rows[key.rowKey] else { return [] }
        return tags.filter { ids.contains($0.id) }
    }

    /// The Receipts and taxes group a transaction is in.
    public func taxGroup(for key: TransactionKey) -> String? { tags(for: key).lazy.compactMap(\.taxGroup).first }

    /// Every transaction's Receipts and taxes group, by row key.
    public var taxGroups: [String: String] {
        let groups = Dictionary(tags.compactMap { tag in tag.taxGroup.map { (tag.id, $0) } }, uniquingKeysWith: { first, _ in first })
        return groups.isEmpty ? [:] : rows.compactMapValues { ids in ids.lazy.compactMap { groups[$0] }.first }
    }

    // MARK: Tags

    public static func cleaned(_ name: String) -> String? {
        let words = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : String(words.prefix(nameLimit))
    }

    private static func key(_ name: String) -> String {
        (cleaned(name) ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Adds a tag, or returns the one that already has this name. Nil for a blank name.
    @discardableResult
    public mutating func add(_ name: String) -> LedgerTag? {
        guard let name = Self.cleaned(name) else { return nil }
        if let existing = tag(named: name) { return existing }
        let tag = LedgerTag(name: name)
        tags.append(tag)
        return tag
    }

    /// False for a blank name or one another tag has.
    @discardableResult
    public mutating func rename(_ id: String, to name: String) -> Bool {
        guard let name = Self.cleaned(name), let index = tags.firstIndex(where: { $0.id == id }) else { return false }
        if let other = tag(named: name), other.id != id { return false }
        tags[index].name = name
        return true
    }

    public mutating func move(_ id: String, by offset: Int) {
        guard let index = tags.firstIndex(where: { $0.id == id }), tags.indices.contains(index + offset) else { return }
        tags.insert(tags.remove(at: index), at: index + offset)
    }

    /// What `remove` took away, so it can be put back.
    public struct Removed: Equatable, Sendable {
        public let tag: LedgerTag
        let position: Int
        public let rows: Set<String>
    }

    public mutating func remove(_ id: String) -> Removed? {
        guard let index = tags.firstIndex(where: { $0.id == id }) else { return nil }
        let used = Set(rows.filter { $0.value.contains(id) }.keys)
        for key in used { set(ids: rows[key, default: []].subtracting([id]), for: key) }
        return Removed(tag: tags.remove(at: index), position: index, rows: used)
    }

    public mutating func restore(_ removed: Removed) {
        guard tag(removed.tag.id) == nil else { return }
        tags.insert(removed.tag, at: min(removed.position, tags.count))
        for key in removed.rows { rows[key, default: []].insert(removed.tag.id) }
    }

    // MARK: Transactions

    /// Adds a tag to transactions or takes it off them. Returns the tags each changed transaction had before.
    @discardableResult
    public mutating func apply(_ id: String, adding: Bool, to keys: some Sequence<TransactionKey>) -> [String: Set<String>] {
        guard let tag = tag(id) else { return [:] }
        let taxTags = Set(tags.filter { $0.taxGroup != nil }.map(\.id))
        var before: [String: Set<String>] = [:]
        for key in Set(keys.map(\.rowKey)) {
            let current = rows[key] ?? []
            var next = current
            if adding {
                if tag.taxGroup != nil { next.subtract(taxTags) }
                next.insert(id)
            } else { next.remove(id) }
            guard next != current else { continue }
            before[key] = current
            set(ids: next, for: key)
        }
        return before
    }

    /// Puts back the tags `apply` returned. A tag deleted since stays deleted.
    public mutating func restore(_ before: [String: Set<String>]) {
        let known = Set(tags.map(\.id))
        for (key, ids) in before { set(ids: ids.intersection(known), for: key) }
    }

    private mutating func set(ids: Set<String>, for key: String) { rows[key] = ids.isEmpty ? nil : ids }

    /// Follows transactions that moved to another account or were found to be the same one. The one kept has the
    /// tags of both, and its own group in Receipts and taxes if it has one.
    public mutating func rekey(_ moves: [TransactionKey: TransactionKey]) {
        let taxTags = Set(tags.filter { $0.taxGroup != nil }.map(\.id))
        let found = moves.compactMap { old, new in rows[old.rowKey].map { (old.rowKey, new.rowKey, $0) } }
        for (old, _, _) in found { rows[old] = nil }
        for (_, new, ids) in found {
            let current = rows[new] ?? []
            set(ids: current.union(current.isDisjoint(with: taxTags) ? ids : ids.subtracting(taxTags)), for: new)
        }
    }

    /// Forgets the tags of transactions that are gone for good.
    public mutating func forget(_ keys: some Sequence<TransactionKey>) {
        for key in keys { rows[key.rowKey] = nil }
    }

    // MARK: Receipts and taxes

    public static func taxTag(_ group: String) -> LedgerTag {
        LedgerTag(id: "tax." + group.lowercased(), name: "Tax: " + group, taxGroup: group)
    }

    /// Puts a transaction in a Receipts and taxes group, or with nil takes it out of the one it is in.
    public mutating func setTaxGroup(_ group: String?, for key: TransactionKey) {
        guard let group else {
            for tag in tags where tag.taxGroup != nil { apply(tag.id, adding: false, to: [key]) }
            return
        }
        apply(tag(forGroup: group), adding: true, to: [key])
    }

    /// The tag of a group, made when it is first needed. A tag of the person's own that has its name stays as it is:
    /// taking it over would put everything it marks in Receipts and taxes.
    private mutating func tag(forGroup group: String) -> String {
        if let existing = tags.first(where: { $0.taxGroup == group }) { return existing.id }
        var new = Self.taxTag(group), copy = 2
        while tag(named: new.name) != nil { new.name = Self.taxTag(group).name + " \(copy)"; copy += 1 }
        tags.append(new)
        return new.id
    }

    /// Carries in groups saved by a version that kept one per transaction, by row key.
    public mutating func absorb(taxGroups: [String: String]) {
        for (rowKey, group) in taxGroups.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
            let id = tag(forGroup: group), taxTags = Set(tags.filter { $0.taxGroup != nil }.map(\.id))
            set(ids: (rows[rowKey] ?? []).subtracting(taxTags).union([id]), for: rowKey)
        }
    }

    // MARK: Totals

    /// Money in and out of a tag's transactions, apart, in each currency, over everything `ledger` shows up to
    /// `through`. The ledger shows a split transaction as its parts and never as the whole beside them, so
    /// nothing counts twice.
    public func totals(for id: String, in ledger: LedgerSnapshot, through: Date = .distantFuture) -> [TagTotal] {
        let keys = Set(rows.filter { $0.value.contains(id) }.keys)
        guard !keys.isEmpty else { return [] }
        let currencies = Dictionary(ledger.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        var totals: [String: TagTotal] = [:]
        var seen = Set<TransactionKey>(), counted: [String: Set<TransactionKey>] = [:], others: [String: Set<TransactionKey>] = [:]
        for row in ledger.transactions where row.date <= through {
            guard let currency = currencies[row.accountID], keys.contains(row.ledgerKey.rowKey), seen.insert(TransactionKey(row)).inserted else { continue }
            guard !row.isPending, !row.isMovement, row.contributesToEarningsOrSpending else {
                others[currency, default: []].insert(row.ledgerKey)
                continue
            }
            counted[currency, default: []].insert(row.ledgerKey)
            if row.amount > 0 { totals[currency, default: TagTotal(currency: currency)].moneyIn += row.amount }
            else { totals[currency, default: TagTotal(currency: currency)].moneyOut -= row.amount }
        }
        for currency in Set(counted.keys).union(others.keys) {
            let whole = counted[currency] ?? []
            totals[currency, default: TagTotal(currency: currency)].transactions = whole.count
            totals[currency]?.leftOut = (others[currency] ?? []).subtracting(whole).count
        }
        return totals.values.sorted { $0.currency < $1.currency }
    }
}
