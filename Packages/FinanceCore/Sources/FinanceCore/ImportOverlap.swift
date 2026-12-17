import Foundation

/// Sorts a statement's rows into those the ledger already has and those that are new.
///
/// Two files for the same account often cover the same days: a CSV download and the PDF statement for that month,
/// or two downloads whose date ranges overlap. The same purchase then arrives twice, and the second copy can
/// describe it differently or date it a day or two apart (the purchase day against the posting day).
public struct ImportOverlap: Sendable, Equatable {
    public struct Repeat: Sendable, Equatable {
        public let incoming: LedgerTransaction
        public let existing: LedgerTransaction
    }

    /// Rows the ledger does not have.
    public let new: [LedgerTransaction]
    /// Rows already stored under the same identity: the same file, or the same format, read again.
    public let known: [LedgerTransaction]
    /// Rows matching a posted entry by account, amount, date and merchant description.
    public let repeats: [Repeat]

    public init(new: [LedgerTransaction], known: [LedgerTransaction], repeats: [Repeat]) {
        self.new = new
        self.known = known
        self.repeats = repeats
    }

    /// The furthest apart two descriptions of one posting are dated.
    public static let window = 3

    public static func sort(incoming: [LedgerTransaction], existing: [LedgerTransaction], calendar: Calendar = .current) -> ImportOverlap {
        let stored = Set(existing.lazy.filter { !$0.isPending }.map(TransactionKey.init))
        let pending = Set(existing.lazy.filter(\.isPending).map(TransactionKey.init))
        var known: [LedgerTransaction] = [], fresh: [LedgerTransaction] = []
        for row in incoming {
            if stored.contains(TransactionKey(row)) { known.append(row) } else { fresh.append(row) }
        }
        // A stored row this file reports under its own identity is spoken for.
        let claimed = Set(known.map(TransactionKey.init))
        struct Side: Hashable { let account: String; let amount: Decimal }
        var pool: [Side: [LedgerTransaction]] = [:]
        for row in existing where !row.isPending && !claimed.contains(TransactionKey(row)) && row.splitParentID == nil {
            pool[Side(account: row.accountID, amount: row.amount), default: []].append(row)
        }
        func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
        func gap(_ a: Date, _ b: Date) -> Int { abs(calendar.dateComponents([.day], from: day(a), to: day(b)).day ?? .max) }

        struct Candidate { let gap: Int; let exact: Bool; let incoming: Int; let existing: LedgerTransaction }
        var candidates: [Candidate] = []
        for (index, row) in fresh.enumerated() {
            // A posted replacement for a pending authorization must reach the ledger under its own ID.
            guard !row.isPending, !pending.contains(TransactionKey(row)) else { continue }
            for other in pool[Side(account: row.accountID, amount: row.amount)] ?? [] {
                let distance = gap(row.date, other.date)
                guard distance <= window else { continue }
                let a = MerchantText.normalized(row.merchant), b = MerchantText.normalized(other.merchant)
                guard !a.isEmpty, !b.isEmpty, a == b || matchingDescription(a, b) else { continue }
                candidates.append(Candidate(gap: distance, exact: a == b, incoming: index, existing: other))
            }
        }
        candidates.sort {
            if $0.gap != $1.gap { return $0.gap < $1.gap }
            if $0.exact != $1.exact { return $0.exact }
            if $0.incoming != $1.incoming { return $0.incoming < $1.incoming }
            return $0.existing.id < $1.existing.id
        }
        var usedIncoming = Set<Int>(), usedExisting = Set<TransactionKey>()
        var repeats: [(Int, Repeat)] = []
        for candidate in candidates {
            let key = TransactionKey(candidate.existing)
            guard !usedIncoming.contains(candidate.incoming), !usedExisting.contains(key) else { continue }
            usedIncoming.insert(candidate.incoming)
            usedExisting.insert(key)
            repeats.append((candidate.incoming, Repeat(incoming: fresh[candidate.incoming], existing: candidate.existing)))
        }
        return ImportOverlap(new: fresh.indices.filter { !usedIncoming.contains($0) }.map { fresh[$0] }, known: known,
                             repeats: repeats.sorted { $0.0 < $1.0 }.map(\.1))
    }

    /// A bank may append a location or prepend a processor. A single shared word
    /// such as "Books" in two different merchant names cannot identify a purchase.
    static func matchingDescription(_ a: String, _ b: String) -> Bool {
        let labels: Set<Substring> = ["deposit", "ppd", "pos", "purchase", "debit", "credit"]
        func name(_ value: String) -> String {
            value.split(separator: " ").filter { !labels.contains($0) }
                .joined(separator: " ")
        }
        let x = name(a), y = name(b)
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        guard short.count >= 3, short.contains(where: \.isLetter),
              !["payment", "transfer", "card", "fee"].contains(short) else { return false }
        return (" " + long + " ").contains(" " + short + " ")
    }

    /// True when the two descriptions share a word of three or more letters, ignoring case and punctuation.
    static func sharesWord(_ a: String, _ b: String) -> Bool {
        func words(_ text: String) -> Set<Substring> {
            Set(MerchantText.normalized(text).split(separator: " ").filter { $0.count >= 3 && $0.contains(where: \.isLetter) })
        }
        return !words(a).isDisjoint(with: words(b))
    }
}

extension LedgerSnapshot {
    /// This snapshot without the rows that repeat ones already in `ledger` under another description.
    public func removingRepeats(of ledger: LedgerSnapshot, calendar: Calendar = .current) -> (snapshot: LedgerSnapshot, overlap: ImportOverlap) {
        let accounts = Set(self.accounts.map(\.id))
        let overlap = ImportOverlap.sort(incoming: transactions, existing: ledger.transactions.filter { accounts.contains($0.accountID) },
                                         calendar: calendar)
        let dropped = Set(overlap.repeats.map { TransactionKey($0.incoming) })
        var copy = self
        copy.transactions.removeAll { dropped.contains(TransactionKey($0)) }
        return (copy, overlap)
    }
}
