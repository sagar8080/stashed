import FinanceCore
import SwiftUI

struct LedgerRow: Identifiable {
    let id: String
    let transaction: LedgerTransaction
    let accountName: String
}

private enum TransactionOrder: String, CaseIterable {
    case newest = "Newest first", oldest = "Oldest first", largest = "Largest amount"
}

private enum TransactionScope: String, CaseIterable {
    case all = "All entries", inflows = "Credits", outflows = "Debits", transfer = "Transfers", pending = "Pending"

    func accepts(_ entry: LedgerTransaction) -> Bool {
        switch self {
        case .all: true
        case .inflows: entry.amount > 0 && !SpendingCategory.isTransfer(entry.category)
        case .outflows: entry.amount < 0 && !SpendingCategory.isTransfer(entry.category)
        case .transfer: SpendingCategory.isTransfer(entry.category)
        case .pending: entry.isPending
        }
    }

    var identifier: String {
        switch self {
        case .all: "all"
        case .inflows: "credits"
        case .outflows: "debits"
        case .transfer: "transfers"
        case .pending: "pending"
        }
    }
}

struct TransactionsView: View {
    let state: AppState
    @State private var query = ""
    @State private var accountID: String?
    @State private var category: String?
    @State private var merchant: String?
    @State private var scope = TransactionScope.all
    @State private var order = TransactionOrder.newest
    @State private var selectedID: String?
    @State private var width: CGFloat = 850
    @FocusState private var searchFocused: Bool

    private var accounts: [FinancialAccount] {
        state.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }.sorted { $0.name < $1.name }
    }
    private var hasFilter: Bool { accountID != nil || category != nil || merchant != nil || !query.isEmpty || scope != .all }

    private func rows(in entries: [LedgerTransaction]) -> [LedgerRow] {
        let names = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var filtered = entries.compactMap { entry -> LedgerRow? in
            guard scope.accepts(entry), accountID == nil || accountID == entry.accountID,
                  category == nil || category == entry.category,
                  merchant == nil || merchant?.localizedCaseInsensitiveCompare(entry.merchant) == .orderedSame else { return nil }
            let name = names[entry.accountID] ?? entry.accountID
            guard term.isEmpty || [entry.merchant, entry.category, name].contains(where: { $0.localizedCaseInsensitiveContains(term) }) else { return nil }
            return LedgerRow(id: AppState.rowKey(entry), transaction: entry, accountName: name)
        }
        filtered.sort { lhs, rhs in
            if order == .largest, abs(lhs.transaction.amount) != abs(rhs.transaction.amount) { return abs(lhs.transaction.amount) > abs(rhs.transaction.amount) }
            if lhs.transaction.date == rhs.transaction.date { return lhs.id < rhs.id }
            return order == .oldest ? lhs.transaction.date < rhs.transaction.date : lhs.transaction.date > rhs.transaction.date
        }
        return filtered
    }

    var body: some View {
        let entries = state.periodTransactions
        let visible = rows(in: entries)
        let snapshot = LedgerSnapshot(accounts: accounts, transactions: visible.map(\.transaction))
        let summary = LedgerAnalytics(snapshot: snapshot, currency: state.currency).month(containing: state.selectionDate)
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .bottom, spacing: Space.x10) {
                Figure(label: "Posted income", value: money(summary.income, state.currency))
                Figure(label: "Net spending", value: money(summary.expenses, state.currency))
                Figure(label: "Net cash flow", value: signedMoney(summary.saved, state.currency),
                       tint: .change(summary.saved))
                Spacer(minLength: 0)
            }.padding(.vertical, Space.x1)
            Rule()
            HStack(spacing: 18) {
                ForEach(TransactionScope.allCases, id: \.self) { item in
                    Button { scope = item } label: {
                        Text(item.rawValue).font(.role(scope == item ? .bodyStrong : .body))
                            .foregroundStyle(scope == item ? Color.text : Color.textSecondary).padding(.bottom, 7)
                            .overlay(alignment: .bottom) { if scope == item { Rectangle().fill(Color.text).frame(height: 2) } }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(scope == item ? .isSelected : [])
                        .accessibilityIdentifier("ledger-scope-" + item.identifier)
                }
            }
            HStack(spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.textSecondary)
                    TextField("Search merchant, category, or account", text: $query).textFieldStyle(.plain)
                        .focused($searchFocused).accessibilityIdentifier("ledger-search")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Color.textSecondary).accessibilityLabel("Clear search")
                    }
                }.padding(.horizontal, 10).frame(height: 30)
                 .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.rule, lineWidth: 1).allowsHitTesting(false) }
                Menu {
                    Picker("Account", selection: $accountID) {
                        Text("All accounts").tag(String?.none)
                        ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Picker("Category", selection: $category) {
                        Text("All categories").tag(String?.none)
                        ForEach(Array(Set(entries.map(\.category) + [category].compactMap { $0 })).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                    }
                } label: { Label("Filter", systemImage: "line.3.horizontal.decrease") }
                    .fixedSize().accessibilityIdentifier("ledger-filter")
                Picker("Sort order", selection: $order) {
                    ForEach(TransactionOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.menu).fixedSize().accessibilityIdentifier("ledger-sort")
            }
            HStack(spacing: 9) {
                Text("\(visible.count) \(visible.count == 1 ? "entry" : "entries")")
                    .font(.role(.bodyStrong)).foregroundStyle(Color.text)
                    .accessibilityIdentifier("ledger-count")
                if let name = accounts.first(where: { $0.id == accountID })?.name { token(name) { accountID = nil } }
                if let category { token(category) { self.category = nil } }
                if let merchant { token(merchant) { self.merchant = nil } }
                Spacer(minLength: 0)
                if hasFilter {
                    Button("Clear filters", action: reset).buttonStyle(.plain).foregroundStyle(Color.textSecondary)
                        .accessibilityIdentifier("ledger-clear-filters")
                }
            }.font(.role(.caption))
            if visible.isEmpty {
                EmptyMessage(symbol: "list.bullet.rectangle", title: entries.isEmpty ? "No transactions this month" : "No matching entries",
                             detail: entries.isEmpty ? "Import a statement or select another month." : "Change the scope, clear the search, or adjust the filters.")
            } else {
                ledgerTable(visible)
            }
        }
        .foregroundStyle(Color.text)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background { Button("Find transactions") { searchFocused = true }.keyboardShortcut("f").hidden() }
        .sheet(isPresented: Binding(get: { selectedID != nil }, set: { if !$0 { selectedID = nil } })) {
            if let entry = state.snapshot.transactions.first(where: { AppState.rowKey($0) == selectedID }) {
                let row = LedgerRow(id: AppState.rowKey(entry), transaction: entry,
                                    accountName: state.snapshot.accounts.first(where: { $0.id == entry.accountID })?.name ?? "Account")
                TransactionInspector(state: state, row: row, dismiss: { selectedID = nil }).frame(width: 390, height: 445)
            }
        }
        .onChange(of: state.isSample) { reset(); selectedID = nil }
        .onChange(of: state.currency) { reset(); selectedID = nil }
        .onChange(of: state.ledgerRequest?.id, initial: true) {
            guard let request = state.ledgerRequest else { return }
            scope = .all; query = ""
            accountID = request.accountID; category = request.category; merchant = request.merchant
            selectedID = request.rowKey
            state.ledgerRequest = nil
        }
    }

    private func ledgerTable(_ visible: [LedgerRow]) -> some View {
        Table(visible, selection: $selectedID) {
            TableColumn("Date") { row in
                Text(row.transaction.date.formatted(.dateTime.month(.abbreviated).day())).monospacedDigit()
                    .foregroundStyle(Color.textSecondary)
            }.width(min: 53, ideal: 65, max: 82)
            TableColumn("Merchant") { row in
                HStack(spacing: Space.x2) {
                    Text(row.transaction.merchant).font(.role(.bodyStrong)).lineLimit(1)
                    if row.transaction.isPending { Image(systemName: "clock").foregroundStyle(.textSecondary).help("Pending").accessibilityLabel("Pending") }
                }.padding(.vertical, Space.x1)
            }.width(min: 100, ideal: 190)
            TableColumn("Category") { row in CategoryLabel(category: row.transaction.category) }.width(min: 90, ideal: 130)
            if width > 630 {
                TableColumn("Account") { row in Text(row.accountName).lineLimit(1).foregroundStyle(Color.textSecondary) }.width(min: 73, ideal: 115)
            }
            TableColumn("Amount") { row in
                // Money in is green with its "+"; money out is neutral with its "−". The sign
                // carries the direction for anyone who can't see the colour (DESIGN.md § Money).
                Text(signedMoney(row.transaction.amount, state.currency, cents: true)).font(.role(.amount))
                    .foregroundStyle(Color.amount(row.transaction.amount, category: row.transaction.category))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }.width(min: 84, ideal: 104, max: 145)
        }.alternatingRowBackgrounds(.disabled)
         .scrollContentBackground(.hidden)
         .background(Color.canvas)
         .frame(height: min(560, max(100, CGFloat(visible.count) * 34 + 38)))
         .accessibilityIdentifier("transactions-table")
    }

    private func token(_ name: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) { HStack(spacing: 4) { Text(name).lineLimit(1); Image(systemName: "xmark").font(.role(.caption)) } }
            .buttonStyle(.plain).foregroundStyle(Color.textSecondary)
            .padding(.horizontal, 6).padding(.vertical, 3).background(Color.rule.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel("Remove \(name) filter")
    }

    private func reset() { query = ""; accountID = nil; category = nil; merchant = nil; scope = .all }
}

struct TransactionInspector: View {
    let state: AppState
    let row: LedgerRow
    let dismiss: () -> Void
    @State private var custom = ""
    /// A rule Stashed offers after a category change, so the merchant's other transactions follow.
    @State private var offer: RuleOffer?

    var body: some View {
        let entry = row.transaction
        let categories = Set(state.categoryNames + ["Transfer", entry.category])
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Caption("Transaction detail")
                    Spacer()
                    Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain)
                        .accessibilityLabel("Close transaction").accessibilityIdentifier("transaction-close")
                }
                Text(entry.merchant).font(.role(.heading)).textSelection(.enabled).accessibilityIdentifier("transaction-merchant")
                Text(money(entry.amount, state.currency, cents: true)).font(.role(.figure)).monospacedDigit()
                    .accessibilityIdentifier("transaction-amount")
                Rule()
                LabeledContent("Date", value: entry.date.formatted(date: .abbreviated, time: .omitted))
                LabeledContent("Account", value: row.accountName)
                LabeledContent("Status", value: entry.isPending ? "Pending" : "Posted")
                Rule()
                Picker("Category", selection: Binding(get: { entry.category }, set: { next in
                    change(entry, to: next)
                })) { ForEach(categories.sorted(), id: \.self) { Text($0).tag($0) } }
                    .accessibilityIdentifier("transaction-category")
                if let offer { ruleOffer(offer) }
                HStack {
                    TextField("Custom category", text: $custom).onSubmit(save).accessibilityIdentifier("transaction-custom-category")
                    Button("Apply", action: save).disabled(custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("transaction-apply-category")
                }
                if entry.splitParentID == nil, state.edit(for: entry).category != nil {
                    Button("Restore imported category") { state.setCategory(nil, for: entry) }
                        .foregroundStyle(Color.accent).accessibilityIdentifier("transaction-restore-category")
                }
            }.padding(22)
        }.background(Color.canvas).foregroundStyle(Color.text).onChange(of: row.id) { custom = ""; offer = nil }
    }

    private func save() {
        let value = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        change(row.transaction, to: value)
        custom = ""
    }

    private func change(_ entry: LedgerTransaction, to category: String) {
        guard state.setCategory(category, for: entry) else { return }
        offer = state.ruleOffer(for: entry, category: category)
    }

    private func ruleOffer(_ offer: RuleOffer) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: Space.x2) {
                Text("Always put \(offer.merchant) in \(offer.rule.category)?").font(.role(.bodyStrong))
                    .fixedSize(horizontal: false, vertical: true)
                Text(offer.changes == 0 ? "Later imports from \(offer.merchant) will follow."
                     : "\(AppState.count(offer.changes, "other transaction")) change too, and later imports follow.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.x2) {
                    Button("Create rule") {
                        state.acceptRuleOffer(offer)
                        self.offer = nil
                    }.buttonStyle(.borderedProminent).accessibilityIdentifier("transaction-create-rule")
                    Button("Not now") { self.offer = nil }.accessibilityIdentifier("transaction-skip-rule")
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("transaction-rule-offer")
    }
}
