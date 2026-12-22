import FinanceCore
import SwiftUI

/// What can be done to every selected transaction at once. Each choice says how many it changes before it is made,
/// and all of it is undone in one step.
struct BulkBar: View {
    let state: AppState
    let rows: [LedgerTransaction]
    /// How many are listed.
    let shown: Int
    let undo: UndoManager?
    let selectAll: () -> Void
    let clear: () -> Void
    let done: () -> Void
    private enum Choice { case category, tag, note }
    @State private var choice: Choice?

    var body: some View {
        let unhide = !rows.isEmpty && rows.allSatisfy { state.edit(for: $0).isHidden }
        let visibility = state.plan(.hidden(!unhide), for: rows)
        HStack(spacing: Space.x2) {
            VStack(alignment: .leading, spacing: Space.half) {
                Text(rows.isEmpty ? "Select entries" : "\(rows.count.formatted()) selected").font(.role(.bodyStrong)).monospacedDigit()
                    .accessibilityIdentifier("ledger-selected-count")
                if !rows.isEmpty { sums }
            }.fixedSize()
            Button(rows.count == shown ? "Select none" : "Select all \(shown.formatted())") { rows.count == shown ? clear() : selectAll() }
                .buttonStyle(TextLink()).font(.role(.caption)).fixedSize().accessibilityIdentifier("ledger-select-all")
            Spacer(minLength: 0)
            Group {
                button("Category", "square.grid.2x2", .category) { BulkCategory(state: state, rows: rows, undo: undo) { choice = nil } }
                button("Tags", "number", .tag) { BulkTags(state: state, rows: rows, undo: undo) }
                button("Note", "note.text", .note) { BulkNote(state: state, rows: rows, undo: undo) { choice = nil } }
                Button(unhide ? "Restore" : "Hide", systemImage: unhide ? "eye" : "eye.slash") {
                    state.decided(state.apply(.hidden(!unhide), to: rows), unhide ? "Restore Transactions" : "Hide Transactions", undo)
                }
                .disabled(visibility.isEmpty).help(Self.effect(visibility, unhide ? "come back" : "leave every list and total", one: unhide ? "comes back" : "leaves every list and total"))
                .accessibilityIdentifier("ledger-bulk-hide")
            }.disabled(rows.isEmpty).fixedSize()
            Button("Done", action: done).keyboardShortcut(.cancelAction).fixedSize().accessibilityIdentifier("ledger-select-done")
        }
        .padding(.horizontal, Space.x4).padding(.vertical, Space.x2)
        .background(Color.accentWash, in: RoundedRectangle(cornerRadius: Radius.container, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel("Change the selected entries")
    }

    private var sums: some View {
        let out = rows.filter { $0.amount < 0 }.reduce(Decimal(0)) { $0 + $1.amount }
        let into = rows.filter { $0.amount > 0 }.reduce(Decimal(0)) { $0 + $1.amount }
        return HStack(spacing: Space.x2) {
            if out < 0 { Text(signedMoney(out, state.currency, cents: true)).foregroundStyle(Color.textSecondary) }
            if into > 0 { Text(signedMoney(into, state.currency, cents: true)).foregroundStyle(Color.gain) }
        }.font(.role(.caption)).monospacedDigit().accessibilityElement(children: .combine)
    }

    private func button(_ title: String, _ symbol: String, _ item: Choice, @ViewBuilder content: @escaping () -> some View) -> some View {
        Button(title, systemImage: symbol) { choice = item }.accessibilityIdentifier("ledger-bulk-" + title.lowercased())
            .popover(isPresented: Binding(get: { choice == item }, set: { if !$0, choice == item { choice = nil } })) {
                content().padding(Space.x4).foregroundStyle(Color.text).buttonStyle(QuietButton())
            }
    }

    /// "9 transactions change. 2 transfers and 1 private merchant stay as they are."
    static func effect(_ plan: BulkPlan, _ verb: String = "change", one: String = "changes", noun: String = "transaction") -> String {
        let many = noun == "entry" ? "entries" : noun + "s"
        let first = plan.changed == 0 ? "Nothing to change." : (plan.changed == 1 ? "1 \(noun) \(one)." : "\(plan.changed.formatted()) \(many) \(verb).")
        let left = plan.transfers + plan.printedParts + plan.privateRows
        return first + (plan.leftAlone.map { " \($0) \(left == 1 ? "stays" : "stay") as \(left == 1 ? "it is" : "they are")." } ?? "")
    }
}

private struct BulkCategory: View {
    let state: AppState
    let rows: [LedgerTransaction]
    let undo: UndoManager?
    let close: () -> Void
    @State private var text = ""
    @State private var chosen: String?
    @FocusState private var focused: Bool

    var body: some View {
        let plan = chosen.map { state.plan(.category($0), for: rows) }
        VStack(alignment: .leading, spacing: Space.x4) {
            CategoryFinder(likely: state.commonCategories(moneyIn: rows.reduce(0) { $0 + $1.amount } > 0), names: state.assignableCategories,
                           text: $text, chosen: $chosen, focus: $focused, identifier: "ledger-bulk-category-field", submit: save)
            HStack(spacing: Space.x3) {
                if let plan { Caption(BulkBar.effect(plan, noun: "entry")).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("ledger-bulk-effect") }
                Spacer(minLength: 0)
                Button(chosen.map { "Put in " + $0 } ?? "Choose a category", action: save).buttonStyle(PulseAction(primary: true))
                    .disabled(plan?.isEmpty ?? true).fixedSize().accessibilityIdentifier("ledger-bulk-apply")
            }
        }.frame(width: 420).onAppear { focused = true }
    }

    private func save() {
        guard let chosen, state.decided(state.apply(.category(chosen), to: rows), "Change Category", undo) else { return }
        close()
    }
}

private struct BulkTags: View {
    let state: AppState
    let rows: [LedgerTransaction]
    let undo: UndoManager?
    @State private var name = ""
    @State private var refused = false

    var body: some View {
        let book = state.tagBook, keys = Set(rows.map(\.ledgerKey))
        VStack(alignment: .leading, spacing: Space.x3) {
            Caption(AppState.count(keys.count, "transaction") + (keys.count < rows.count ? ". Every part of a split has the same tags." : ""))
            if !book.tags.isEmpty {
                ChipFlow {
                    ForEach(book.tags) { tag in
                        let count = keys.count { book.ids(for: $0).contains(tag.id) }, all = count == keys.count
                        TagChip(name: state.label(for: tag), on: all, partly: count > 0 && !all) {
                            state.decided(state.apply(.tag(tag.id, adding: !all), to: rows), all ? "Remove Tag" : "Add Tag", undo)
                        }.help(all ? "Take it off \(count.formatted())" : "Add it to \((keys.count - count).formatted())")
                    }
                }
            }
            TextField("New tag", text: $name).accessibilityLabel("New tag").onSubmit(add).accessibilityIdentifier("ledger-bulk-new-tag")
            if refused { Caption("That names a private merchant.") }
        }.frame(width: 340).onChange(of: name) { refused = false }
    }

    private func add() {
        guard TagBook.cleaned(name) != nil else { return }
        guard let tag = state.addTag(name) else { refused = true; return }
        state.decided(state.apply(.tag(tag.id, adding: true), to: rows), "Add Tag", undo)
        name = ""
    }
}

private struct BulkNote: View {
    let state: AppState
    let rows: [LedgerTransaction]
    let undo: UndoManager?
    let close: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let plan = state.plan(.note(text), for: rows)
        let clearing = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: Space.x3) {
            TextField("One note for all of them", text: $text, axis: .vertical).accessibilityLabel("One note for all of them").lineLimit(2...5).focused($focused).accessibilityIdentifier("ledger-bulk-note-field")
            Caption(clearing && plan.isEmpty ? "None of these has a note." : BulkBar.effect(plan) +
                    (plan.replaced > 0 && !clearing ? " It replaces \(AppState.count(plan.replaced, "note"))." : ""))
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("ledger-bulk-effect")
            Button(clearing ? "Clear notes" : "Save note") {
                if state.decided(state.apply(.note(text), to: rows), clearing ? "Clear Notes" : "Add Note", undo) { close() }
            }.buttonStyle(PulseAction(primary: true)).disabled(plan.isEmpty).accessibilityIdentifier("ledger-bulk-apply")
        }.frame(width: 340).onAppear { focused = true }
    }
}
