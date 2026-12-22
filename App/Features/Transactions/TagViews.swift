import FinanceCore
import SwiftUI

/// A transaction's tags. Pressing one adds it or takes it off; typing makes a new one.
struct TagEditor: View {
    let state: AppState
    let row: LedgerTransaction
    @State private var name = ""
    @State private var refused = false
    @State private var showAll = false

    var body: some View {
        let book = state.tagBook, on = book.ids(for: row.ledgerKey)
        let ordered = book.tags.filter { on.contains($0.id) } + book.tags.filter { !on.contains($0.id) }
        let shown = showAll ? ordered : Array(ordered.prefix(max(8, on.count)))
        VStack(alignment: .leading, spacing: Space.x2) {
            ChipFlow {
                ForEach(shown) { tag in
                    TagChip(name: state.label(for: tag), on: on.contains(tag.id)) { state.setTag(tag.id, !on.contains(tag.id), for: row) }
                }
                if ordered.count > shown.count {
                    Button("\(ordered.count - shown.count) more") { showAll = true }.buttonStyle(TextLink()).font(.role(.caption)).frame(height: 28)
                }
            }
            TextField("Add a tag", text: $name).accessibilityLabel("Add a tag").onSubmit(add).accessibilityIdentifier("transaction-add-tag")
            if refused { Caption("That names a private merchant.") }
        }
        .onChange(of: name) { refused = false }
        .accessibilityElement(children: .contain).accessibilityLabel("Tags").accessibilityIdentifier("transaction-tags")
    }

    private func add() {
        guard TagBook.cleaned(name) != nil else { return }
        guard let tag = state.addTag(name) else { refused = state.namesPrivateMerchant(name); return }
        if state.setTag(tag.id, true, for: row) { name = "" }
    }
}

struct TagChip: View {
    let name: String
    let on: Bool
    /// Only some of the selected transactions have it.
    var partly = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.x1) {
                Image(systemName: on ? "checkmark" : partly ? "minus" : "plus").imageScale(.small).accessibilityHidden(true)
                Text(name).font(.role(on ? .bodyStrong : .body)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.accent : .textSecondary)
            .padding(.horizontal, Space.x3).frame(height: 28)
            .background(on || partly ? Color.accentWash : .well, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.pressable).accessibilityLabel(name).accessibilityValue(partly ? "On some" : "")
        .accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("tag-" + name)
    }
}

/// What a tag comes to, money in and out apart, one line for each currency.
struct TagTotals: View {
    let totals: [TagTotal]

    var body: some View {
        HStack(spacing: Space.x4) {
            ForEach(totals) { total in
                HStack(spacing: Space.x2) {
                    if totals.count > 1 { Text(total.currency).foregroundStyle(Color.textSecondary) }
                    if total.moneyOut > 0 || total.moneyIn == 0 { Text(signedMoney(-total.moneyOut, total.currency, cents: true)).foregroundStyle(Color.text) }
                    if total.moneyIn > 0 { Text(signedMoney(total.moneyIn, total.currency, cents: true)).foregroundStyle(Color.gain) }
                }.font(.role(.amount)).accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText).accessibilityLabel(spoken(total))
            }
        }
    }

    private func spoken(_ total: TagTotal) -> String {
        money(total.moneyOut, total.currency, cents: true) + " out, " + money(total.moneyIn, total.currency, cents: true) + " in"
    }
}

/// Every tag with its total. Choosing one filters the list; the rest is for keeping them in order.
struct TagList: View {
    let state: AppState
    @Binding var tag: String?
    let undo: UndoManager?
    let close: () -> Void
    @State private var totals: [String: [TagTotal]] = [:]
    @State private var renaming: String?
    @State private var name = ""
    @State private var issue: String?

    private struct Request: Equatable { let revision: UInt64; let book: TagBook }

    var body: some View {
        let book = state.tagBook
        VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("Tags", info: "Totals cover all time and every account in each currency. Transfers, pending and hidden transactions don’t count, and a split transaction counts once.")
            if book.tags.isEmpty {
                Text("Tags mark transactions across categories, like a trip or what work owes you.").font(.role(.body))
                    .foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(book.tags.enumerated()), id: \.element.id) { index, item in
                            line(item, index: index, count: book.tags.count)
                            Rule()
                        }
                    }
                }.frame(height: min(320, CGFloat(book.tags.count) * 57)).scrollBounceBehavior(.basedOnSize)
            }
            TextField("New tag", text: $name).accessibilityLabel("New tag").onSubmit(add).accessibilityIdentifier("tag-new")
            if let issue { Caption(issue) }
        }
        .padding(Space.x5).frame(width: 380).foregroundStyle(Color.text)
        .onChange(of: name) { issue = nil }
        .task(id: Request(revision: state.ledgerRevision, book: book)) {
            let ledger = state.snapshot, through = state.throughToday
            let next = try? await AppState.background {
                try Dictionary(uniqueKeysWithValues: book.tags.map { tag in
                    try Task.checkCancellation()
                    return (tag.id, book.totals(for: tag.id, in: ledger, through: through))
                })
            }
            if !Task.isCancelled, let next { totals = next }
        }
        .accessibilityIdentifier("tag-list")
    }

    @ViewBuilder private func line(_ item: LedgerTag, index: Int, count: Int) -> some View {
        let label = state.label(for: item), found = totals[item.id]
        HStack(spacing: Space.x2) {
            if renaming == item.id {
                RenameField(name: label) { rename(item.id, $0) } cancel: { renaming = nil }
            } else {
                Button { tag = tag == item.id ? nil : item.id; close() } label: {
                    HStack(spacing: Space.x3) {
                        Image(systemName: tag == item.id ? "checkmark" : "number").foregroundStyle(tag == item.id ? Color.accent : .textTertiary)
                            .frame(width: 16).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(label).font(.role(.bodyStrong)).lineLimit(1)
                            Caption(found.map { AppState.count($0.reduce(0) { $0 + $1.transactions }, "transaction") } ?? "Adding up")
                        }
                        Spacer(minLength: Space.x2)
                        if let found, !found.isEmpty { TagTotals(totals: found) }
                    }.padding(.vertical, Space.x2).contentShape(Rectangle())
                }
                .buttonStyle(.row).accessibilityAddTraits(tag == item.id ? .isSelected : []).accessibilityIdentifier("tag-filter-" + label)
                Menu {
                    Button("Rename") { renaming = item.id }
                    Button("Move up") { state.updateTags { $0.move(item.id, by: -1) } }.disabled(index == 0)
                    Button("Move down") { state.updateTags { $0.move(item.id, by: 1) } }.disabled(index == count - 1)
                    Divider()
                    Button("Delete tag", role: .destructive) {
                        if state.decided(state.removeTag(item.id), "Delete Tag", undo), tag == item.id { tag = nil }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 16, height: 14) }
                    .menuIndicator(.hidden).fixedSize().controlSize(.small).accessibilityLabel("Change \(label)")
            }
        }
    }

    private func add() {
        guard TagBook.cleaned(name) != nil else { return }
        if state.addTag(name) != nil { name = "" } else { issue = "That names a private merchant." }
    }

    private func rename(_ id: String, _ text: String) {
        if state.renameTag(id, to: text) { renaming = nil; issue = nil }
        else { issue = state.namesPrivateMerchant(text) ? "That names a private merchant." : "Another tag has that name." }
    }
}

/// A name changed in place. Return keeps it and Escape leaves it.
struct RenameField: View {
    let name: String
    let save: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text).accessibilityLabel("Name").focused($focused).onSubmit { save(text) }.onExitCommand(perform: cancel)
            .onAppear { text = name; focused = true }.padding(.vertical, Space.x2).accessibilityIdentifier("rename-field")
    }
}
