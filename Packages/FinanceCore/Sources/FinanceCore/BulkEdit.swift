import Foundation

/// One change to make to several transactions at once.
public enum BulkChange: Equatable, Sendable {
    case category(String)
    case tag(String, adding: Bool)
    /// Nil or blank clears the note.
    case note(String?)
    case hidden(Bool)
}

/// What a change does to a selection, worked out before anything is saved, so the count shown is the count made.
///
/// Each row follows the rules of an edit made to it alone: a category changes one part of a split and a tag, note
/// or hidden mark the whole transaction; a private merchant's note stays closed. A matched transfer keeps its
/// category, and is hidden only along with its other side, because changing one side alone would turn the other
/// into spending or income nobody chose.
public struct BulkPlan: Equatable, Sendable {
    /// Every edit to save, whole.
    public private(set) var edits: [TransactionKey: TransactionEdit] = [:]
    public private(set) var splits: [TransactionKey: [SplitLine]] = [:]
    public private(set) var tagged: Set<TransactionKey> = []
    /// Entries for a category, transactions for anything else.
    public private(set) var changed = 0
    /// Already as asked.
    public private(set) var unchanged = 0
    /// Matched transfers left alone.
    public private(set) var transfers = 0
    /// Parts of a payment as its statement printed them, which have no split of the person's own to change.
    public private(set) var printedParts = 0
    /// Private merchants left alone.
    public private(set) var privateRows = 0
    /// Of those changed, how many had a different note.
    public private(set) var replaced = 0

    public var isEmpty: Bool { changed == 0 }

    public init(_ change: BulkChange, rows: [LedgerTransaction], overlay: LedgerOverlay, tags: TagBook = TagBook(),
                isPrivate: (LedgerTransaction) -> Bool = { _ in false }) {
        if case .category(let name) = change { recategorize(rows, as: name, overlay: overlay); return }
        let selected = Set(rows.map(\.ledgerKey))
        var seen = Set<TransactionKey>()
        for row in rows where seen.insert(row.ledgerKey).inserted {
            let key = row.ledgerKey
            var edit = overlay.edits[key] ?? TransactionEdit()
            switch change {
            case .category: break
            case .tag(let id, let adding):
                if tags.ids(for: key).contains(id) == adding { unchanged += 1 } else { tagged.insert(key); changed += 1 }
            case .note(let text):
                let note = text?.trimmingCharacters(in: .whitespacesAndNewlines)
                if isPrivate(row) { privateRows += 1; continue }
                if (edit.note ?? "") == (note ?? "") { unchanged += 1; continue }
                if edit.note != nil { replaced += 1 }
                edit.note = note?.isEmpty == true ? nil : note
                edits[key] = edit
                changed += 1
            case .hidden(let hidden):
                if hidden, let peer = row.transferPeer, !selected.contains(peer) { transfers += 1; continue }
                if edit.isHidden == hidden { unchanged += 1; continue }
                edit.isHidden = hidden
                edits[key] = edit
                changed += 1
            }
        }
    }

    private mutating func recategorize(_ rows: [LedgerTransaction], as name: String, overlay: LedgerOverlay) {
        let category = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !category.isEmpty else { unchanged = rows.count; return }
        for row in rows {
            if row.transferPeer != nil { transfers += 1; continue }
            if row.category == category { unchanged += 1; continue }
            let key = row.ledgerKey
            if row.splitParentID != nil {
                guard let index = row.splitIndex, var lines = splits[key] ?? overlay.splits[key], lines.indices.contains(index) else { printedParts += 1; continue }
                lines[index].category = category
                splits[key] = lines
            } else {
                var edit = overlay.edits[key] ?? TransactionEdit()
                edit.category = category
                edits[key] = edit
            }
            changed += 1
        }
    }
}

extension LedgerTransaction {
    /// Which line of its transaction's split this row shows.
    public var splitIndex: Int? {
        guard let parent = splitParentID, id.hasPrefix(parent + "#split-") else { return nil }
        return Int(id.dropFirst(parent.count + 7)).map { $0 - 1 }
    }
}

/// Which rows of a list are selected, following the Mac's own rules for clicks.
public struct RowSelection: Equatable, Sendable {
    public private(set) var ids: Set<String> = []
    /// Where a Shift-click extends from.
    private var anchor: String?

    public init() {}
    public init(_ ids: Set<String>) { self.ids = ids; anchor = ids.count == 1 ? ids.first : nil }

    /// `toggling` for a Command-click, and for any click on a checkmark.
    public mutating func click(_ id: String, in order: [String], toggling: Bool, extending: Bool) {
        if extending, let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: id) {
            ids.formUnion(order[min(from, to)...max(from, to)])
            return
        }
        if toggling { if ids.remove(id) == nil { ids.insert(id) } } else { ids = [id] }
        anchor = id
    }

    public mutating func select(_ all: some Sequence<String>) { ids = Set(all) }
    /// Rows that left the list leave the selection, so nothing out of sight is ever changed.
    public mutating func keep(_ visible: Set<String>) { ids.formIntersection(visible); if let anchor, !ids.contains(anchor) { self.anchor = nil } }
    public mutating func clear() { ids = []; anchor = nil }
}
