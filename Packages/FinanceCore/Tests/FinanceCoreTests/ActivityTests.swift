import Foundation
import Testing
@testable import FinanceCore

private let day = Date(timeIntervalSinceReferenceDate: 815_000_000)

private func account(_ id: String, _ currency: String = "USD") -> FinancialAccount {
    FinancialAccount(id: id, name: id, institution: "Fixture", kind: .checking, currency: currency, balance: 0, asOf: day)
}
private func row(_ id: String, _ amount: Decimal, _ account: String = "a", _ category: String = "Travel", pending: Bool = false,
                 on offset: Double = 0) -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: account, date: day.addingTimeInterval(offset * 86_400), merchant: "Fixture", amount: amount,
                      category: category, isPending: pending)
}
private func key(_ id: String, _ account: String = "a") -> TransactionKey { TransactionKey(accountID: account, transactionID: id) }

private extension TagBook {
    /// The test macros can't call something that changes its value.
    mutating func made(_ name: String) throws -> LedgerTag {
        let tag = add(name)
        return try #require(tag)
    }
}

// MARK: Tags

@Test func tagTotalsKeepMoneyInAndOutApartAndCountASplitOnce() throws {
    let ledger = LedgerSnapshot(accounts: [account("a"), account("e", "eur")], transactions: [
        row("hotel", -300), row("refund", Decimal(string: "40.25")!), row("mixed", -100), row("euro", -80, "e"),
        row("moved", -500, "a", "Transfer"), row("waiting", -9, pending: true), row("later", -7, on: 3), row("other", -1_000)
    ])
    let overlay = LedgerOverlay(splits: [key("mixed"): [SplitLine(category: "Travel", amount: -60), SplitLine(category: "Dining", amount: -40)]])
    var book = TagBook()
    let trips = try book.made("  Trips  ")
    let all = ["hotel", "refund", "mixed", "moved", "waiting", "later"].map { key($0) } + [key("euro", "e")]
    let marked = book.apply(trips.id, adding: true, to: all).count
    #expect(marked == 7)
    let shown = ledger.presented(with: overlay).snapshot
    #expect(shown.transactions.filter { $0.splitParentID == "mixed" }.count == 2)
    let totals = book.totals(for: trips.id, in: shown, through: day)
    #expect(totals.map(\.currency) == ["EUR", "USD"])
    #expect(totals[0].moneyOut == 80 && totals[0].moneyIn == 0 && totals[0].transactions == 1)
    #expect(totals[1].moneyOut == 400 && totals[1].moneyIn == Decimal(string: "40.25")! && totals[1].transactions == 3 && totals[1].leftOut == 2)
    // A row reported twice in one snapshot still counts once.
    var doubled = shown
    doubled.transactions += shown.transactions
    #expect(book.totals(for: trips.id, in: doubled, through: day) == totals)
    #expect(book.totals(for: "missing", in: shown).isEmpty)
}

@Test func tagsAreNamedOnceAndSaveAsTheSameBytes() throws {
    var book = TagBook()
    let trips = try book.made("Trips")
    let again = book.add("trips"), blank = book.add("   ")
    #expect(again == trips && blank == nil && book.tags.count == 1)
    let work = try book.made("Reimbursable")
    let names = [book.rename(work.id, to: "TRIPS"), book.rename(work.id, to: " "), book.rename(work.id, to: "Work"), book.rename(trips.id, to: "trips")]
    #expect(names == [false, false, true, true])
    book.move(work.id, by: -1)
    book.move(work.id, by: -1)
    #expect(book.tags.map(\.name) == ["Work", "trips"])
    let before = book
    let first = book.apply(work.id, adding: true, to: [key("1"), key("2")])
    let undo = book.apply(trips.id, adding: true, to: [key("1"), key("3"), key("3")])
    let repeated = book.apply(trips.id, adding: true, to: [key("1")])
    #expect(first.count == 2 && undo.count == 2 && repeated.isEmpty)
    #expect(book.tags(for: key("1")).map(\.name) == ["Work", "trips"])

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(book)
    let read = try JSONDecoder().decode(TagBook.self, from: data)
    #expect(try read == book && encoder.encode(read) == data)
    #expect(try JSONDecoder().decode(TagBook.self, from: Data("{}".utf8)) == TagBook())

    let taken = book.remove(work.id), removed = try #require(taken)
    #expect(book.tag(work.id) == nil && book.ids(for: key("2")).isEmpty && removed.rows.count == 2)
    var after = book
    after.restore(removed)
    after.restore(undo)
    after.apply(work.id, adding: false, to: [key("1"), key("2")])
    #expect(after == before)
    // Undoing an older change never brings back a tag deleted since.
    book.restore([key("9").rowKey: [work.id, trips.id]])
    #expect(book.ids(for: key("9")) == [trips.id])
}

@Test func savedTaxGroupsBecomeTagsWithoutLosingAny() throws {
    var book = TagBook()
    let mine = try book.made("Tax: Health")
    book.apply(mine.id, adding: true, to: [key("1")])
    let saved = [key("1").rowKey: "Education", key("2").rowKey: "Health", key("3").rowKey: "Education"]
    book.absorb(taxGroups: saved)
    #expect(book.tags.map(\.name) == ["Tax: Health", "Tax: Education", "Tax: Health 2"])
    // A tag of the person's own with the same name doesn't join the group, or what it marks would.
    #expect(book.tag(mine.id)?.taxGroup == nil && book.ids(for: key("1")).contains(mine.id))
    for (rowKey, group) in saved { #expect(book.taxGroup(for: try #require(TransactionKey(rowKey: rowKey))) == group) }
    let once = book
    book.absorb(taxGroups: saved)
    #expect(book == once)
    // A purchase is in one group at a time, so a year's totals never count it twice. Other tags stay.
    let trips = try book.made("Trips")
    book.apply(trips.id, adding: true, to: [key("2")])
    book.setTaxGroup("Business", for: key("2"))
    #expect(book.tags(for: key("2")).map(\.name) == ["Trips", "Tax: Business"])
    book.setTaxGroup(nil, for: key("2"))
    #expect(book.tags(for: key("2")) == [trips] && book.taxGroup(for: key("3")) == "Education")
}

@Test func tagsFollowATransactionToAnotherAccount() throws {
    var book = TagBook()
    let a = try book.made("A"), b = try book.made("B")
    book.apply(a.id, adding: true, to: [key("1", "old"), key("2", "old")])
    book.apply(b.id, adding: true, to: [key("9", "new")])
    book.setTaxGroup("Health", for: key("2", "old"))
    book.setTaxGroup("Charity", for: key("9", "new"))
    book.rekey([key("1", "old"): key("1", "new"), key("2", "old"): key("9", "new"), key("3", "old"): key("3", "new")])
    #expect(book.ids(for: key("1", "new")) == [a.id] && book.ids(for: key("1", "old")).isEmpty)
    #expect(book.ids(for: key("9", "new")).isSuperset(of: [a.id, b.id]) && book.taxGroup(for: key("9", "new")) == "Charity")
    book.forget([key("9", "new")])
    #expect(book.rows.count == 1)
}

@Test func exportNamesTagsOnEveryPartOfASplit() throws {
    var part = row("5#split-1", -4)
    part.splitParentID = "5"
    let text = LedgerCSV.text([row("1", -1), part], accounts: [account("a")], tags: [key("5"): ["=Trips", "Work"]])
    let lines = text.components(separatedBy: "\r\n")
    #expect(lines[0].hasSuffix("Transaction ID,Tags") && lines[1].hasSuffix(",1,") && lines[2].hasSuffix(",5,,'=Trips; Work"))
}

// MARK: Saved views

@Test func savedViewsKeepTheirOrderAndNames() throws {
    var saved = SavedViews()
    var rent = SavedView(name: " Rent ")
    rent.text = "rent"; rent.allTime = true
    let other = SavedView(name: "Trips"), hidden = SavedView(name: "Hidden")
    let added = [rent, hidden, other, SavedView(name: "RENT"), SavedView(name: " ")].map { saved.add($0) }
    #expect(added == [true, true, true, false, false])
    let renamed = [saved.rename(other.id, to: "rent"), saved.rename(other.id, to: "Travel")]
    #expect(renamed == [false, true])
    // Moving past a neighbour skips one that is out of sight.
    saved.move(other.id, by: -1, among: [rent.id, other.id])
    #expect(saved.views.map(\.name) == ["Travel", "Rent", "Hidden"])
    saved.move(other.id, by: -1)
    #expect(saved.views.first?.id == other.id)
    let read = try JSONDecoder().decode(SavedViews.self, from: JSONEncoder().encode(saved))
    #expect(read == saved && read.views[1].text == "rent" && read.views[1].allTime && read.views[1].words == ["Rent", "rent"])
    let taken = saved.remove(rent.id), removed = try #require(taken)
    #expect(removed.position == 1 && saved.views.count == 2)
    saved.restore(removed.view, at: removed.position)
    saved.restore(removed.view, at: 0)
    #expect(saved == read)
    let old = try JSONDecoder().decode(SavedView.self, from: Data(#"{"id":"6E3F6B5C-0D0E-4C0E-9C53-0A4C7E5B1A11","name":"Old"}"#.utf8))
    #expect(old.text.isEmpty && !old.allTime && old.scope == nil)
}

// MARK: Bulk changes

@Test func bulkChangesFollowTheRulesOfSingleEdits() throws {
    let accounts = [account("a"), account("b")]
    let ledger = LedgerSnapshot(accounts: accounts, transactions: [
        row("plain", -10, "a", "Dining"), row("same", -11, "a", "Travel"), row("split", -30, "a", "Shopping"),
        row("out", -500, "a", "Shopping"), row("in", 500, "b", "Income"), row("noted", -12, "a", "Dining")
    ])
    let pair = TransferPair(outflow: key("out"), inflow: key("in", "b"))
    let overlay = LedgerOverlay(edits: [key("noted"): TransactionEdit(merchant: "Named", note: "old")],
                                splits: [key("split"): [SplitLine(category: "Groceries", amount: -20), SplitLine(category: "Dining", amount: -10)]],
                                linkedTransfers: [pair])
    let shown = ledger.presented(with: overlay).snapshot.transactions
    #expect(shown.count == 7 && shown.filter { $0.transferPeer != nil }.count == 2)

    // A category changes one part of a split and leaves the other. Both sides of a matched transfer keep theirs.
    let chosen = shown.filter { $0.id != "split#split-2" }
    let category = BulkPlan(.category("Travel"), rows: chosen, overlay: overlay)
    #expect(category.changed == 3 && category.unchanged == 1 && category.transfers == 2 && category.printedParts == 0)
    #expect(category.splits[key("split")]?.map(\.category) == ["Travel", "Dining"] && category.splits[key("split")]?.map(\.amount) == [-20, -10])
    #expect(Set(category.edits.keys) == [key("plain"), key("noted")])
    #expect(category.edits[key("noted")] == TransactionEdit(category: "Travel", merchant: "Named", note: "old"))
    #expect(BulkPlan(.category("Travel"), rows: shown.filter { $0.splitParentID != nil }, overlay: overlay).splits.values.first?.map(\.category) == ["Travel", "Travel"])
    // Parts a statement printed have no split of the person's to change.
    #expect(BulkPlan(.category("Travel"), rows: shown.filter { $0.splitParentID != nil }, overlay: LedgerOverlay()).printedParts == 2)

    // Anything else marks the whole transaction, once, however many of its parts are chosen.
    var tags = TagBook()
    let trips = try tags.made("Trips")
    tags.apply(trips.id, adding: true, to: [key("plain")])
    let tagged = BulkPlan(.tag(trips.id, adding: true), rows: shown, overlay: overlay, tags: tags)
    #expect(tagged.changed == 5 && tagged.unchanged == 1 && tagged.tagged.contains(key("split")) && !tagged.tagged.contains(key("plain")))
    #expect(BulkPlan(.tag(trips.id, adding: false), rows: shown, overlay: overlay, tags: tags).tagged == [key("plain")])

    let note = BulkPlan(.note(" new "), rows: shown, overlay: overlay) { $0.id == "same" }
    #expect(note.changed == 5 && note.replaced == 1 && note.privateRows == 1 && note.edits[key("split")]?.note == "new" && note.edits[key("same")] == nil)
    #expect(note.edits[key("noted")]?.merchant == "Named")
    #expect(BulkPlan(.note(nil), rows: shown, overlay: overlay).edits == [key("noted"): TransactionEdit(merchant: "Named")])

    // One side of a matched transfer never goes without the other.
    let side = BulkPlan(.hidden(true), rows: shown.filter { ["out", "plain"].contains($0.id) }, overlay: overlay)
    #expect(side.changed == 1 && side.transfers == 1 && side.edits[key("out")] == nil)
    #expect(BulkPlan(.hidden(true), rows: shown.filter { $0.transferPeer != nil }, overlay: overlay).changed == 2)
    let hidden = LedgerOverlay(edits: [key("plain"): TransactionEdit(category: "Coffee", isHidden: true)])
    #expect(BulkPlan(.hidden(false), rows: [row("plain", -10)], overlay: hidden).edits == [key("plain"): TransactionEdit(category: "Coffee")])
    #expect(BulkPlan(.category(" "), rows: shown, overlay: overlay).isEmpty)
}

@Test func selectingRowsFollowsTheMac() {
    let order = ["a", "b", "c", "d", "e"]
    var selection = RowSelection()
    selection.click("b", in: order, toggling: false, extending: false)
    selection.click("d", in: order, toggling: false, extending: true)
    #expect(selection.ids == ["b", "c", "d"])
    selection.click("c", in: order, toggling: true, extending: false)
    selection.click("e", in: order, toggling: true, extending: false)
    #expect(selection.ids == ["b", "d", "e"])
    selection.keep(["a", "b", "d"])
    #expect(selection.ids == ["b", "d"])
    // The anchor left the list, so Shift-click has nothing to extend from and selects one row.
    selection.click("a", in: order, toggling: false, extending: true)
    #expect(selection.ids == ["a"])
    selection.select(order)
    selection.clear()
    #expect(selection.ids.isEmpty)
}
