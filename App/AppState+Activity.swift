import Foundation
import FinanceCore
import FinanceIntelligence

// Tags, saved views, changes to several transactions at once, and the review queue.

extension TagBook: WorkspaceFeature { static let key = "tags.v1" }
extension SavedViews: WorkspaceFeature { static let key = "ledger.views.v1" }

extension PlanningRecords {
    /// The person's tags, with the groups an earlier version kept in `taxTags` carried in.
    var tagBook: TagBook {
        var book = feature(TagBook.self)
        book.absorb(taxGroups: taxTags)
        return book
    }

    /// Saves the tags and empties the earlier version's groups in the same write, so neither is ever without them.
    mutating func setTagBook(_ book: TagBook) throws {
        try setFeature(book)
        taxTags = [:]
    }
}

/// Kept until the tags change: a screen asks for them once for every row it shows.
struct TagCache {
    let saved: Data?
    let groups: [String: String]
    let book: TagBook
}

/// What private merchants are called in imports, and which words were already checked against them.
struct PrivateNames {
    let revision: UInt64
    let names: [String]
    let known: [String]
    var verdicts: [String: Bool] = [:]
}

extension AppState {
    // MARK: Decisions

    /// Shows what was done with Undo, and lets ⌘Z reverse it as well. False when nothing was done.
    @discardableResult
    func decided(_ action: ReviewUndo?, _ name: String, _ manager: UndoManager?) -> Bool {
        guard let action else { return false }
        announce(action)
        manager?.removeAllActions(withTarget: self)
        manager?.registerUndo(withTarget: self) { state in
            MainActor.assumeIsolated { if state.lastDecision?.id == action.id { state.undo(action) } }
        }
        manager?.setActionName(name)
        return true
    }

    // MARK: Private names

    /// True for words that would give away a merchant the person made private: its name, or a search only it answers.
    func namesPrivateMerchant(_ text: String) -> Bool {
        let revision = ledgerRevision, text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !overlay.privateMerchantIDs.isEmpty, !text.isEmpty else { return false }
        if privateNames?.revision != revision {
            let hidden = rawSnapshot.transactions.filter(overlay.isPrivate)
            let names = hidden.map(\.merchant) + hidden.compactMap { overlay.edits[TransactionKey($0)]?.merchant }
            let known = Set(snapshot.transactions.map(\.merchant)).union(visibleCategoryNames).union(categoryGroups.map(\.name))
                .union(snapshot.accounts.map(\.name))
            privateNames = PrivateNames(revision: revision, names: Array(Set(names)), known: Array(known))
        }
        if let verdict = privateNames?.verdicts[text] { return verdict }
        guard let found = privateNames else { return false }
        let verdict = merchantRedactions.display(text) != text ||
            found.names.contains { $0.localizedCaseInsensitiveContains(text) } && !found.known.contains { $0.localizedCaseInsensitiveContains(text) }
        privateNames?.verdicts[text] = verdict
        return verdict
    }

    // MARK: Tags

    var tagBook: TagBook {
        let saved = records.features[TagBook.key], groups = records.taxTags
        if let tagCache, tagCache.saved == saved, tagCache.groups == groups { return tagCache.book }
        let book = records.tagBook
        tagCache = TagCache(saved: saved, groups: groups, book: book)
        return book
    }

    /// A tag's name, unless it names a merchant made private since.
    func label(for tag: LedgerTag) -> String { namesPrivateMerchant(tag.name) ? LedgerOverlay.privateLabel : tag.name }

    @discardableResult
    func updateTags(_ change: (inout TagBook) -> Void) -> Bool {
        guard isReady, !isLocked else { return false }
        var book = tagBook
        change(&book)
        guard book != tagBook else { return true }
        var failure: (any Error)?
        let saved = updateRecords { records in
            do { try records.setTagBook(book) } catch { failure = error }
        }
        if let failure { errorMessage = failure.localizedDescription; return false }
        return saved
    }

    /// Adds a tag, or finds the one with this name. Nil for a blank name, or one that names a private merchant.
    func addTag(_ name: String) -> LedgerTag? {
        guard !namesPrivateMerchant(name) else { return nil }
        var tag: LedgerTag?
        return updateTags { tag = $0.add(name) } ? tag : nil
    }

    @discardableResult
    func renameTag(_ id: String, to name: String) -> Bool {
        guard !namesPrivateMerchant(name) else { return false }
        var renamed = false
        return updateTags { renamed = $0.rename(id, to: name) } && renamed
    }

    func removeTag(_ id: String) -> ReviewUndo? {
        var removed: TagBook.Removed?
        guard updateTags({ removed = $0.remove(id) }), let removed else { return nil }
        let used = removed.rows.isEmpty ? "" : " from " + Self.count(removed.rows.count, "transaction")
        return ReviewUndo(summary: "Deleted the tag \(label(for: removed.tag))\(used).", steps: [.tagRemoved(removed)])
    }

    /// Adds a tag to one transaction or takes it off. Every part of a split follows.
    @discardableResult
    func setTag(_ id: String, _ on: Bool, for row: LedgerTransaction) -> Bool {
        updateTags { $0.apply(id, adding: on, to: [row.ledgerKey]) }
    }

    /// Tag names by transaction, for the export.
    var tagNames: [TransactionKey: [String]] {
        let book = tagBook
        let names = Dictionary(book.tags.map { ($0.id, label(for: $0)) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(book.rows.keys.compactMap { TransactionKey(rowKey: $0) }.map { key in
            (key, book.tags(for: key).compactMap { names[$0.id] })
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Forgets the tags of transactions that were in the ledger before and are gone now.
    func forgetTags(missingSince before: Set<TransactionKey>) {
        let gone = before.subtracting(rawSnapshot.transactions.map(TransactionKey.init))
        if !gone.isEmpty { updateTags { $0.forget(gone) } }
    }

    // MARK: Saved views

    /// The views that don't give away a private merchant. The others stay saved and come back if it is shown again.
    var savedViews: [SavedView] {
        feature(SavedViews.self).views.filter { !$0.words.contains(where: namesPrivateMerchant) }
    }

    enum ViewProblem: Error { case blank, taken, isPrivate, unsaved }

    func save(_ view: SavedView) -> ViewProblem? {
        guard TagBook.cleaned(view.name) != nil else { return .blank }
        guard !view.words.contains(where: namesPrivateMerchant) else { return .isPrivate }
        var added = false
        guard updateFeature(SavedViews.self, { added = $0.add(view) }) else { return .unsaved }
        return added ? nil : .taken
    }

    func rename(_ view: SavedView, to name: String) -> ViewProblem? {
        guard TagBook.cleaned(name) != nil else { return .blank }
        guard !namesPrivateMerchant(name) else { return .isPrivate }
        var renamed = false
        guard updateFeature(SavedViews.self, { renamed = $0.rename(view.id, to: name) }) else { return .unsaved }
        return renamed ? nil : .taken
    }

    func move(_ view: SavedView, by offset: Int) {
        let shown = savedViews.map(\.id)
        updateFeature(SavedViews.self) { $0.move(view.id, by: offset, among: shown) }
    }

    func remove(_ view: SavedView) -> ReviewUndo? {
        var removed: (view: SavedView, position: Int)?
        guard updateFeature(SavedViews.self, { removed = $0.remove(view.id) }), let removed else { return nil }
        return ReviewUndo(summary: "Deleted the view \(view.name).", steps: [.viewRemoved(removed.view, at: removed.position)])
    }

    // MARK: Several transactions at once

    /// What a change would do to these rows, before anything is saved.
    func plan(_ change: BulkChange, for rows: [LedgerTransaction]) -> BulkPlan {
        let hidden = overlay.privateMerchantIDs.isEmpty ? [] : Set(rawSnapshot.transactions.filter(overlay.isPrivate).map(TransactionKey.init))
        return BulkPlan(change, rows: rows, overlay: overlay, tags: tagBook) { hidden.contains($0.ledgerKey) }
    }

    /// Makes a change to every row it applies to, in one write, and says what it did and left alone.
    func apply(_ change: BulkChange, to rows: [LedgerTransaction]) -> ReviewUndo? {
        let plan = plan(change, for: rows)
        guard !plan.isEmpty else { return nil }
        if case .tag(let id, let adding) = change {
            var before: [String: Set<String>] = [:]
            guard let tag = tagBook.tag(id), updateTags({ before = $0.apply(id, adding: adding, to: plan.tagged) }) else { return nil }
            let verb = adding ? "Tagged \(Self.count(plan.changed, "transaction")) \(label(for: tag))." :
                "Took \(label(for: tag)) off \(Self.count(plan.changed, "transaction"))."
            return ReviewUndo(summary: verb, steps: [.tags(before)])
        }
        let edits = Dictionary(uniqueKeysWithValues: plan.edits.keys.map { ($0, overlay.edits[$0] ?? TransactionEdit()) })
        let splits = Dictionary(uniqueKeysWithValues: plan.splits.keys.map { ($0, overlay.splits[$0] ?? []) })
        guard setEdits(plan.edits, splits: plan.splits) else { return nil }
        return ReviewUndo(summary: Self.summary(of: change, plan: plan), steps: [.entries(edits, splits: splits)])
    }

    private static func summary(of change: BulkChange, plan: BulkPlan) -> String {
        let done = switch change {
        case .category(let name): "Put \(plan.changed == 1 ? "1 entry" : "\(plan.changed.formatted()) entries") in \(name)."
        case .note(let text) where text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true: "Cleared the note on \(count(plan.changed, "transaction"))."
        case .note: "Added the note to \(count(plan.changed, "transaction"))."
        case .hidden(true): "Hid \(count(plan.changed, "transaction"))."
        case .hidden(false): "Restored \(count(plan.changed, "transaction"))."
        case .tag: ""
        }
        return ([done] + [plan.leftAlone].compactMap { $0.map { "Left " + $0 + " alone." } }).joined(separator: " ")
    }

    // MARK: Splits

    /// Splits a transaction by hand, or with nil makes it whole, with the way back.
    func split(_ row: LedgerTransaction, into lines: [SplitLine]?) -> ReviewUndo? {
        let before = overlay.splits[row.ledgerKey] ?? []
        guard before != (lines ?? []), setSplit(lines, for: row) else { return nil }
        let name = MerchantName.display(row.merchant)
        return ReviewUndo(summary: lines.map { "Split \(name) into \($0.count) parts." } ?? "Made \(name) whole again.",
                          steps: [.entries([:], splits: [row.ledgerKey: before])])
    }

    // MARK: The review queue

    /// Everything waiting for a decision, what matters most first.
    var reviewQueue: [ReviewItem] {
        guard isReady, !isLocked else { return [] }
        let currencies = Dictionary(snapshot.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        let typical = typicalAmounts, unit = currency.uppercased()
        func rank(_ item: ReviewItem, _ amount: Decimal, _ currency: String?, _ date: Date, urgent: Bool = false) -> (ReviewItem, ReviewRank) {
            (item, ReviewRank(id: item.id, urgent: urgent, amount: amount, typical: typical[(currency ?? unit).uppercased()], date: date))
        }
        var ranked = possibleProblems.map { problem in
            let largest = problem.evidence.max { abs($0.amount) < abs($1.amount) }
            return rank(.problem(problem), largest?.amount ?? 0, largest.flatMap { currencies[$0.accountID] }, problem.date, urgent: problem.label.urgent)
        }
        ranked += reviewGroups.map { rank(.group($0), $0.total, $0.currency, $0.rows[0].date) }
        ranked += transfersToReview.compactMap { pair in
            rows(of: pair).map { rank(.transfer(pair, out: $0.outflow, in: $0.inflow), $0.outflow.amount, currencies[$0.outflow.accountID], $0.inflow.date) }
        }
        ranked += recurringToReview.map { rank(.recurring($0), $0.amount, $0.currency, $0.lastDate) }
        return ranked.sorted { ReviewRank.precedes($0.1, $1.1) }.map(\.0)
    }

    /// Suggested transfers the person hasn't put off.
    var transfersToReview: [TransferPair] {
        guard !reviewDecisions.snoozed.isEmpty else { return suggestedTransfers }
        let day = Calendar.current.startOfDay(for: throughToday)
        return suggestedTransfers.filter { !reviewDecisions.isPutOff(ReviewItem.id(of: $0), on: day) }
    }

    /// Takes an item out of Review until the start of a later day.
    func putOff(_ item: ReviewItem, days: Int) -> ReviewUndo? {
        if case .problem(let problem) = item { return snooze(problem, days: days) }
        return snooze(item.id, subject: item.subject, days: days)
    }
}

extension BulkPlan {
    /// "2 transfers and 1 private merchant", or nil when nothing is left alone.
    @MainActor var leftAlone: String? {
        let parts = [(transfers, "transfer"), (printedParts, "statement part"), (privateRows, "private merchant")]
            .filter { $0.0 > 0 }.map { AppState.count($0.0, $0.1) }
        return parts.isEmpty ? nil : ListFormatter.localizedString(byJoining: parts)
    }
}

/// One thing waiting for a decision.
enum ReviewItem: Identifiable {
    case problem(PossibleProblem)
    case group(ReviewGroup)
    case transfer(TransferPair, out: LedgerTransaction, in: LedgerTransaction)
    case recurring(RecurringPayment)

    /// The same words name the item in `ReviewDecisions.snoozed`. A problem keeps the bare ID it has always had there.
    var id: String {
        switch self {
        case .problem(let problem): problem.id
        case .group(let group): Self.id(of: group)
        case .transfer(let pair, _, _): Self.id(of: pair)
        case .recurring(let payment): Self.id(of: payment)
        }
    }

    static func id(of group: ReviewGroup) -> String { "group|" + group.id }
    static func id(of payment: RecurringPayment) -> String { "recurring|" + payment.id }
    static func id(of pair: TransferPair) -> String { ["transfer", pair.outflow.rowKey, pair.inflow.rowKey].joined(separator: "|") }

    var subject: String {
        switch self {
        case .problem(let problem): problem.subject
        case .group(let group): group.merchant
        case .transfer: "This transfer"
        case .recurring(let payment): payment.merchantName
        }
    }
}

extension ReviewDecisions {
    func isPutOff(_ id: String, on day: Date) -> Bool { snoozed[id].map { $0 > day } ?? false }
}
