import FinanceCore
import SwiftUI

struct LedgerRow: Identifiable, Sendable {
    let id: String
    let transaction: LedgerTransaction
    let accountName: String
}

enum TransactionOrder: String, CaseIterable {
    case newest = "Newest first", oldest = "Oldest first", largest = "Largest amount"
}

enum TransactionScope: String, CaseIterable {
    case all = "All", inflows = "Money in", outflows = "Money out", transfer = "Transfers", pending = "Pending", hidden = "Hidden"

    func accepts(_ entry: LedgerTransaction) -> Bool {
        switch self {
        case .all, .hidden: true
        case .inflows: entry.amount > 0 && entry.contributesToEarningsOrSpending
        case .outflows: entry.amount < 0 && entry.contributesToEarningsOrSpending
        case .transfer: entry.isMovement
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
        case .hidden: "hidden"
        }
    }
}

/// A view redraw (including focus or resize) never sorts rows or rebuilds a cash-flow diagram.
struct TransactionList: Sendable {
    let rows: [LedgerRow]
    let categories: [String]
    let totals: MonthSummary?
}

struct TransactionQuery: Equatable, Sendable {
    let revision: UInt64
    let currency: String
    let month: Date
    let periodEnd: Date
    let through: Date
    let allTime: Bool
    let selection: LedgerSelection?
    let scope: TransactionScope
    let order: TransactionOrder
    let query: String
    let accountID: String?
    let category: String?
    let merchant: String?
    let day: Date?
    let budget: String?
    let cashFilter: CashFlowFilter?
    /// Row keys of the transactions with the chosen tag. Nil when no tag is chosen.
    var tagged: Set<String>? = nil

    /// `hidden` is what the person hid. It is listed only on its own and counts in nothing.
    func evaluate(_ visible: LedgerSnapshot, hidden: [LedgerTransaction] = [], placements: [String: String]) throws -> TransactionList {
        var snapshot = visible
        if scope == .hidden { snapshot.transactions = hidden }
        let entries = AppState.entries(in: snapshot, currency: currency, month: month, through: through,
                                       allTime: allTime, selection: selection)
        let names = Dictionary(snapshot.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let budgetKeys = budget.map { name in
            var analytics = LedgerAnalytics(snapshot: snapshot, currency: currency)
            analytics.placements = placements
            return Set(analytics.budgetActivity(category: name, month: month, through: periodEnd).rows.map(AppState.rowKey))
        }
        let merchantKey = merchant.map(MerchantName.key)
        let categoryKey = category.map(SpendingCategory.key)
        let calendar = Calendar.current
        var filtered = try entries.compactMap { entry -> LedgerRow? in
            try Task.checkCancellation()
            guard scope.accepts(entry), cashFilter?.includes(entry) ?? true, accountID == nil || accountID == entry.accountID,
                  categoryKey.map({ $0 == SpendingCategory.key(CashTotals.expenseName(entry)) }) ?? true,
                  day.map({ calendar.isDate(entry.date, inSameDayAs: $0) }) ?? true,
                  budgetKeys?.contains(AppState.rowKey(entry)) ?? true,
                  tagged?.contains(entry.ledgerKey.rowKey) ?? true,
                  merchantKey == nil || merchantKey == MerchantName.key(entry.merchant) else { return nil }
            let name = names[entry.accountID] ?? "Account"
            guard term.isEmpty || entry.merchant.localizedCaseInsensitiveContains(term) ||
                    entry.category.localizedCaseInsensitiveContains(term) || name.localizedCaseInsensitiveContains(term) ||
                    entry.note?.localizedCaseInsensitiveContains(term) == true ||
                    NSDecimalNumber(decimal: entry.amount).stringValue.localizedCaseInsensitiveContains(term) else { return nil }
            return LedgerRow(id: AppState.rowKey(entry), transaction: entry, accountName: name)
        }
        try Task.checkCancellation()
        filtered.sort { lhs, rhs in
            if order == .largest, abs(lhs.transaction.amount) != abs(rhs.transaction.amount) { return abs(lhs.transaction.amount) > abs(rhs.transaction.amount) }
            if lhs.transaction.date == rhs.transaction.date { return lhs.id < rhs.id }
            return order == .oldest ? lhs.transaction.date < rhs.transaction.date : lhs.transaction.date > rhs.transaction.date
        }
        try Task.checkCancellation()
        let activity = filtered.compactMap { item -> LedgerTransaction? in
            let row = item.transaction
            return scope != .hidden && !row.isPending && !row.isMovement && row.contributesToEarningsOrSpending ? row : nil
        }
        return TransactionList(rows: filtered, categories: Set(entries.map(\.category)).sorted(),
                               totals: activity.isEmpty ? nil : CashTotals(activity).summary)
    }
}

struct TransactionsView: View {
    let state: AppState
    @State private var query = ""
    @State private var accountID: String?
    @State private var category: String?
    @State private var merchant: String?
    @State private var showBreakdown = false
    @State private var day: Date?
    @State private var budget: String?
    @State private var cashFilter: CashFlowFilter?
    @State private var overviewSelection: LedgerSelection?
    @State private var scope = TransactionScope.all
    @State private var order = TransactionOrder.newest
    @State private var selectedID: String?
    @State private var tag: String?
    @State private var showTags = false
    @State private var naming = false
    /// A saved view in another currency, opened once the change of currency has cleared the filters.
    @State private var opening: SavedView?
    @State private var selecting = false
    @State private var picked = RowSelection()
    @State private var tagTotals: (id: String, totals: [TagTotal])?
    @FocusState private var searchFocused: Bool
    @Environment(\.undoManager) private var undoManager

    private var accounts: [FinancialAccount] {
        state.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }.sorted { $0.name < $1.name }
    }
    private var hasFilter: Bool {
        overviewSelection != nil || day != nil || budget != nil || cashFilter != nil || accountID != nil ||
            category != nil || merchant != nil || tag != nil || !query.isEmpty || scope != .all
    }
    /// Hidden entries have no details to open, so a press there always selects.
    private var picking: Bool { selecting || scope == .hidden }
    private var scopes: [TransactionScope] {
        let accountIDs = Set(accounts.map(\.id))
        return TransactionScope.allCases.filter { $0 != .hidden || scope == .hidden || state.hiddenTransactions.contains { accountIDs.contains($0.accountID) } }
    }

    @State private var loaded: TransactionQuery?
    @State private var result: TransactionList?

    private var request: TransactionQuery {
        TransactionQuery(revision: state.ledgerRevision, currency: state.currency, month: state.selectionDate,
                         periodEnd: state.periodEnd, through: state.throughToday, allTime: state.transactionsAllTime,
                         selection: overviewSelection, scope: scope, order: order, query: query, accountID: accountID,
                         category: category, merchant: merchant, day: day, budget: budget, cashFilter: cashFilter,
                         tagged: tag.map { id in Set(state.tagBook.rows.filter { $0.value.contains(id) }.keys) })
    }
    private struct TagRequest: Equatable { let id: String?; let book: TagBook; let revision: UInt64 }

    var body: some View {
        let input = request
        let list = loaded == input ? result : nil
        let visible = list?.rows ?? []
        let categories = list?.categories ?? []
        let flow = list?.totals
        let observed = flow != nil
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack(alignment: .bottom, spacing: Space.x10) {
                // With a filter on, these cover only the entries listed, and say so.
                Figure(label: hasFilter ? "Income in these entries" : "Posted income", value: flow.map { money($0.income, state.currency) } ?? "—")
                Figure(label: hasFilter ? "Net spending in these entries" : "Net spending", value: flow.map { money($0.expenses, state.currency) } ?? "—", identifier: "ledger-spending")
                Figure(label: hasFilter ? "Net of these entries" : "Net cash flow", value: flow.map { signedMoney($0.saved, state.currency) } ?? "—",
                       tint: .change(flow?.saved ?? 0))
                Spacer(minLength: 0)
            }.padding(.vertical, Space.x1)
            if !hasFilter, observed, !state.transactionsAllTime {
                DisclosureGroup("Spending breakdown", isExpanded: $showBreakdown) {
                    SpendingShapeSection(state: state, category: $category).padding(.top, Space.x3)
                }.accessibilityIdentifier("ledger-breakdown")
            }
            if let tag, let tagTotals, tagTotals.id == tag { tagLine(tagTotals.totals) }
            if scope == .hidden, !visible.isEmpty {
                Caption("Hidden entries count in no list or total. Restore them to bring them back.")
            } else if !visible.isEmpty && !observed {
                Caption("Only posted income, purchases and refunds through the selected period count toward these totals.")
            }
            Rule()
            SavedViewsBar(state: state, undo: undoManager, current: currentView, open: open)
            let scopes = scopes
            ViewThatFits(in: .horizontal) {
                PulseTabs(labels: scopes.map(\.rawValue), value: Binding(
                    get: { scopes.firstIndex(of: scope) ?? 0 },
                    set: { if scopes.indices.contains($0) { scope = scopes[$0] } }
                ), identifier: { "ledger-scope-" + scopes[$0].identifier })
                Picker("Show", selection: $scope) {
                    ForEach(scopes, id: \.self) { item in Text(item.rawValue).tag(item) }
                }
            }
            HStack(spacing: Space.x2) {
                HStack(spacing: Space.x2) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.textSecondary)
                    TextField("Search transactions", text: $query).accessibilityLabel("Search transactions").help("Search by merchant, category, account, note or amount").textFieldStyle(.plain)
                        .focused($searchFocused).accessibilityIdentifier("ledger-search")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.pressable).foregroundStyle(Color.textSecondary).accessibilityLabel("Clear search")
                    }
                }.padding(.horizontal, Space.x3).frame(height: 30)
                 .overlay { RoundedRectangle(cornerRadius: Radius.element).strokeBorder(searchFocused ? Color.accent : Color.ruleStrong, lineWidth: Metrics.hairline).allowsHitTesting(false) }
                Menu {
                    Picker("Account", selection: $accountID) {
                        Text("All accounts").tag(String?.none)
                        ForEach(accounts) { Text(state.label(for: $0)).tag(Optional($0.id)) }
                    }
                    Picker("Category", selection: $category) {
                        Text("All categories").tag(String?.none)
                        ForEach(Array(Set(categories + [category].compactMap { $0 })).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                    }
                } label: { Label("Filter", systemImage: "line.3.horizontal.decrease") }
                    .fixedSize().accessibilityIdentifier("ledger-filter")
                Button("Tags", systemImage: "number") { showTags = true }.fixedSize().accessibilityIdentifier("ledger-tags")
                    .popover(isPresented: $showTags) { TagList(state: state, tag: $tag, undo: undoManager) { showTags = false }.buttonStyle(QuietButton()) }
                Picker("Sort order", selection: $order) {
                    ForEach(TransactionOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.menu).fixedSize().accessibilityIdentifier("ledger-sort")
                Button("Export…") { state.exportTransactions(visible.map(\.transaction)) }
                    .disabled(visible.isEmpty).fixedSize().accessibilityIdentifier("ledger-export")
                    .help("Save the entries listed here as a CSV file")
            }
            HStack(spacing: Space.x2) {
                Text(list == nil ? "Updating…" : "\(visible.count) \(visible.count == 1 ? "entry" : "entries")")
                    .font(.role(.bodyStrong)).foregroundStyle(Color.text)
                    .accessibilityIdentifier("ledger-count")
                if let overviewSelection {
                    token(overviewSelection.label) { self.overviewSelection = nil }
                        .help(overviewSelection.label)
                        .accessibilityIdentifier("ledger-overview-filter")
                }
                if let account = accounts.first(where: { $0.id == accountID }) { token(state.label(for: account)) { accountID = nil } }
                if let category { token(category) { self.category = nil } }
                if let day { token(day.formatted(.dateTime.month(.wide).day())) { self.day = nil } }
                if let budget { token(budget + " budget") { self.budget = nil } }
                if let cashFilter { token(cashFilter.rawValue) { self.cashFilter = nil } }
                if let merchant { token(merchant) { self.merchant = nil } }
                if let tag { token(state.tagBook.tag(tag).map(state.label(for:)) ?? "Deleted tag") { self.tag = nil } }
                if accountID != nil, !accounts.contains(where: { $0.id == accountID }) { token("Missing account") { accountID = nil } }
                Spacer(minLength: 0)
                if !picking, !visible.isEmpty {
                    Button("Select") { selecting = true }.buttonStyle(.pressable).foregroundStyle(Color.textSecondary)
                        .help("Change several at once. You can also Command-click or Shift-click entries.").accessibilityIdentifier("ledger-select")
                }
                if hasFilter, overviewSelection == nil, currentView == nil, scope != .hidden {
                    Button("Save view") { naming = true }.buttonStyle(.pressable).foregroundStyle(Color.textSecondary)
                        .accessibilityIdentifier("ledger-save-view")
                        .popover(isPresented: $naming) { SaveViewPopover(suggestion: suggestedName, save: saveView).buttonStyle(QuietButton()).foregroundStyle(Color.text) }
                }
                if hasFilter {
                    Button("Clear filters", action: reset).buttonStyle(.pressable).foregroundStyle(Color.textSecondary)
                        .accessibilityIdentifier("ledger-clear-filters")
                }
            }.font(.role(.caption))
            if picking {
                BulkBar(state: state, rows: visible.filter { picked.ids.contains($0.id) }.map(\.transaction), shown: visible.count, undo: undoManager,
                        selectAll: { picked.select(visible.map(\.id)) }, clear: { picked.clear() }, done: stopPicking)
            }
            if list == nil {
                ProgressView("Loading transactions").controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                let emptyPeriod = categories.isEmpty && overviewSelection == nil
                EmptyMessage(symbol: "list.bullet.rectangle", title: emptyPeriod ? "No transactions in this period" : "No matching entries",
                             detail: emptyPeriod ? "Try another period or check your bank connection." : "Change the scope, clear the search, or adjust the filters.")
            } else {
                TransactionRows(visible: visible, currency: state.currency, selectedID: $selectedID, picked: $picked, picking: picking, tags: tagLabels) { selecting = true }
            }
        }
        .foregroundStyle(Color.text)
        .task(id: input) {
            guard state.isReady, !state.isLocked, input == request, loaded != input else { return }
            if !input.query.isEmpty { try? await Task.sleep(for: .milliseconds(90)) }
            guard !Task.isCancelled, input == request else { return }
            let snapshot = state.snapshot, hidden = input.scope == .hidden ? state.hiddenTransactions : [], placements = state.overlay.categoryGroups
            guard let next = try? await state.screenReport(for: input, build: {
                try input.evaluate(snapshot, hidden: hidden, placements: placements)
            }), !Task.isCancelled, input == request, !state.isLocked else { return }
            result = next
            loaded = input
            picked.keep(Set(next.rows.map(\.id)))
        }
        .task(id: TagRequest(id: tag, book: state.tagBook, revision: state.ledgerRevision)) {
            guard let tag else { tagTotals = nil; return }
            let book = state.tagBook, ledger = state.snapshot, through = state.throughToday
            let totals = try? await AppState.background { book.totals(for: tag, in: ledger, through: through) }
            if !Task.isCancelled, let totals { tagTotals = (tag, totals) }
        }
        .background { Button("Find transactions") { searchFocused = true }.keyboardShortcut("f").hidden() }
        .sheet(isPresented: Binding(get: { selectedID != nil }, set: { if !$0 { selectedID = nil } })) {
            if let id = selectedID, let entry = state.presentedRow(id: id) {
                let row = LedgerRow(id: AppState.rowKey(entry), transaction: entry,
                                    accountName: state.snapshot.accounts.first(where: { $0.id == entry.accountID })?.name ?? "Account")
                TransactionInspector(state: state, row: row, dismiss: { selectedID = nil }).frame(width: 430, height: 620)
            }
        }
        .onChange(of: state.selectionDate) {
            if state.ledgerRequest == nil { day = nil; overviewSelection = nil }
        }
        .onChange(of: state.transactionsAllTime) {
            if state.ledgerRequest == nil { day = nil; overviewSelection = nil }
        }
        .onChange(of: state.isSample) { reset(); selectedID = nil }
        .onChange(of: state.currency) {
            reset(); selectedID = nil
            if let view = opening { opening = nil; show(view) }
        }
        .onChange(of: state.overlay.privateMerchants) { reset() }
        .onChange(of: scope) { picked.clear() }
        .onChange(of: state.exportRequested, initial: true) { exportIfAsked(visible, ready: list != nil) }
        .onChange(of: list == nil) { exportIfAsked(visible, ready: list != nil) }
        .onChange(of: state.ledgerRequest?.id, initial: true) {
            guard let request = state.ledgerRequest else { return }
            scope = .all; query = ""; tag = nil
            stopPicking()
            accountID = request.accountID; category = request.category; merchant = request.merchant
            state.transactionsAllTime = request.allTime
            day = request.day; budget = request.budget; cashFilter = request.flow
            overviewSelection = request.selection
            selectedID = request.rowKey
            state.ledgerRequest = nil
        }
    }

    /// File > Export Transactions opens this screen first, then saves what it lists.
    private func exportIfAsked(_ rows: [LedgerRow], ready: Bool) {
        guard state.exportRequested, ready else { return }
        state.exportRequested = false
        if !rows.isEmpty { state.exportTransactions(rows.map(\.transaction)) }
    }

    private func token(_ name: String, remove: @escaping () -> Void) -> some View {
        Button(action: remove) { HStack(spacing: Space.x1) { Text(name).lineLimit(1); Image(systemName: "xmark").font(.role(.caption)) } }
            .buttonStyle(.pressable).foregroundStyle(Color.textSecondary)
            .padding(.horizontal, Space.x2).padding(.vertical, Space.x1).background(Color.rule.opacity(0.32), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel("Remove \(name) filter")
    }

    private func reset() {
        query = ""; accountID = nil; category = nil; merchant = nil; day = nil; budget = nil
        cashFilter = nil; overviewSelection = nil; scope = .all; tag = nil
        stopPicking()
    }

    private func stopPicking() {
        selecting = false; picked.clear()
        if scope == .hidden { scope = .all }
    }

    // MARK: Tags

    private func tagLabels(_ row: LedgerTransaction) -> [String] { state.tagBook.tags(for: row.ledgerKey).map(state.label(for:)) }

    /// The whole tag, whatever else is filtered, so it is never taken for the list's own total.
    private func tagLine(_ totals: [TagTotal]) -> some View {
        HStack(spacing: Space.x3) {
            let count = totals.reduce(0) { $0 + $1.transactions }, leftOut = totals.reduce(0) { $0 + $1.leftOut }
            Label("All time, \(AppState.count(count, "transaction"))", systemImage: "number").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            TagTotals(totals: totals)
            if leftOut > 0 {
                InfoSign("\(AppState.count(leftOut, "transfer or pending transaction")) with this tag \(leftOut == 1 ? "doesn’t" : "don’t") count.", about: "Tag total")
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("ledger-tag-total")
    }

    // MARK: Saved views

    private func view(named name: String, id: UUID = UUID()) -> SavedView {
        var view = SavedView(id: id, name: name)
        view.text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        view.scope = scope.rawValue; view.order = order.rawValue; view.flow = cashFilter?.rawValue; view.currency = state.currency
        view.accountID = accountID; view.category = category; view.merchant = merchant; view.budget = budget; view.tagID = tag
        view.day = day; view.allTime = state.transactionsAllTime
        return view
    }

    /// The saved view that shows exactly what is on screen.
    private var currentView: UUID? {
        guard overviewSelection == nil else { return nil }
        return state.savedViews.first { $0 == view(named: $0.name, id: $0.id) }?.id
    }

    private var suggestedName: String {
        let account = accounts.first { $0.id == accountID }.map(state.label(for:))
        let parts = [tag.flatMap { state.tagBook.tag($0) }.map(state.label(for:)), category, budget, merchant, query.isEmpty ? nil : query, account,
                     scope == .all ? nil : scope.rawValue].compactMap { $0 }
        return parts.prefix(2).joined(separator: ", ")
    }

    private func saveView(_ name: String) -> String? {
        if let problem = state.save(view(named: name)) { return problem.message }
        naming = false
        return nil
    }

    private func open(_ view: SavedView) {
        if view.id == currentView { reset(); return }
        if let currency = view.currency, currency != state.currency {
            guard state.currencies.contains(currency) else { return }
            opening = view
            state.currency = currency
        } else { show(view) }
    }

    private func show(_ view: SavedView) {
        reset()
        query = view.text; accountID = view.accountID; category = view.category; merchant = view.merchant; budget = view.budget
        scope = view.scope.flatMap(TransactionScope.init) ?? .all; order = view.order.flatMap(TransactionOrder.init) ?? .newest
        cashFilter = view.flow.flatMap(CashFlowFilter.init); tag = view.tagID
        // The month clears the day when it changes, so the day is set after it has.
        if state.transactionsAllTime != view.allTime || view.day != nil {
            state.transactionsAllTime = view.allTime
            if let day = view.day { state.selectionDate = day }
            Task { day = view.day }
        }
    }
}

/// Overview and Transactions use the same amount, date, pending state and selection rules.
struct TransactionRows: View {
    let visible: [LedgerRow]
    let currency: String
    @Binding var selectedID: String?
    var overview = false
    /// Selecting several, in Transactions only.
    var picked: Binding<RowSelection>? = nil
    var picking = false
    var tags: (LedgerTransaction) -> [String] = { _ in [] }
    var pick: () -> Void = {}
    @State private var listWidth: CGFloat = 0
    private var showAccount: Bool { listWidth >= 820 }

    var body: some View {
        Group {
            if listWidth < 660 {
                compactLedger(visible)
            } else {
                ledgerTable(visible)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { listWidth = $0 }
        .accessibilityIdentifier(overview ? "overview-ledger-table" : "transactions-table")
    }

    /// On compact windows keep amount and merchant together at every scroll position.
    private func compactLedger(_ visible: [LedgerRow]) -> some View {
        ScrollView {
            LazyVStack(spacing: Space.x1) {
                ForEach(visible) { row in
                    let item = row.transaction
                    let isPicked = picking && picked?.wrappedValue.ids.contains(row.id) == true
                    Button { press(row.id, in: visible) } label: {
                        HStack(spacing: Space.x3) {
                            if picking { mark(isPicked) }
                            MerchantMark(name: item.displayName, category: item.category)
                            VStack(alignment: .leading, spacing: Space.x1) {
                                HStack(spacing: Space.x2) { Text(item.displayName).font(PS.strong).lineLimit(1).layoutPriority(1); marks(item) }
                                Text(item.category + ", " + row.accountName)
                                    .font(PS.small).foregroundStyle(PS.secondary).lineLimit(1)
                            }
                            Spacer(minLength: Space.x1)
                            VStack(alignment: .trailing, spacing: Space.x1) {
                                Text(signedMoney(item.amount, currency, cents: true))
                                    .pulseMetric(PS.strong).foregroundStyle(Color.amount(item.amount, category: item.category))
                                Text(item.isPending ? "Pending" : item.date.formatted(date: .abbreviated, time: .omitted))
                                    .font(PS.small).foregroundStyle(PS.secondary)
                            }.layoutPriority(1)
                        }.padding(.vertical, Space.x2).padding(.horizontal, Space.x1)
                            .contentShape(Rectangle())
                    }.buttonStyle(.row).accessibilityAddTraits(isPicked ? .isSelected : [])
                    Rule()
                }
            }
        }
        .frame(height: min(overview ? 392 : 520, CGFloat(visible.count) * 70))
    }

    private func ledgerTable(_ visible: [LedgerRow]) -> some View {
        Table(visible, selection: tableSelection(visible)) {
            if picking {
                TableColumn("") { row in
                    let on = picked?.wrappedValue.ids.contains(row.id) == true
                    Button { picked?.wrappedValue.click(row.id, in: visible.map(\.id), toggling: true, extending: false) } label: {
                        mark(on).frame(width: 24, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.pressable).accessibilityLabel("Select \(row.transaction.displayName)").accessibilityAddTraits(on ? .isSelected : [])
                }.width(28)
            }
            TableColumn("Date") { row in
                Text(row.transaction.date.formatted(.dateTime.month(.abbreviated).day().year())).monospacedDigit()
                    .foregroundStyle(Color.textSecondary)
            }.width(min: 86, ideal: 108, max: 130)
            TableColumn("Merchant") { row in
                HStack(spacing: Space.x2) {
                    MerchantMark(name: row.transaction.displayName, category: row.transaction.category, size: 24, showsCategory: false)
                    Text(row.transaction.displayName).font(.role(.bodyStrong)).lineLimit(1).layoutPriority(1)
                    marks(row.transaction)
                    if row.transaction.isPending { Image(systemName: "clock").foregroundStyle(.textSecondary).help("Pending").accessibilityLabel("Pending") }
                }.padding(.vertical, Space.x1)
            }.width(min: 100, ideal: 190)
            TableColumn("Category") { row in CategoryLabel(category: row.transaction.category) }.width(min: 90, ideal: 130)
            if showAccount {
                TableColumn("Account") { row in Text(row.accountName).lineLimit(1).foregroundStyle(Color.textSecondary) }.width(min: 73, ideal: 115)
            }
            TableColumn("Amount") { row in
                // Money in is green with its "+"; money out is neutral with its "−". The sign
                // carries the direction for anyone who can't see the colour (DESIGN.md § Money).
                Text(signedMoney(row.transaction.amount, currency, cents: true)).font(.role(.amount))
                    .foregroundStyle(Color.amount(row.transaction.amount, category: row.transaction.category))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }.width(min: 84, ideal: 104, max: 145)
        }.alternatingRowBackgrounds(.disabled)
         .scrollContentBackground(.hidden)
         .background(PS.panel)
         .frame(height: min(overview ? 392 : 560, max(100, CGFloat(visible.count) * 34 + 38)))
         .accessibilityLabel("Transactions")
     }

    private func mark(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.role(.heading)).foregroundStyle(on ? Color.accent : .textTertiary).accessibilityHidden(true)
    }

    /// A transaction's first tag beside its name and how many more it has, or only how many where there is no room.
    @ViewBuilder private func marks(_ row: LedgerTransaction) -> some View {
        let names = tags(row)
        if let first = names.first {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.x2) {
                    mark(Text(first))
                    if names.count > 1 { Text("+\(names.count - 1)").font(.role(.caption)).foregroundStyle(Color.textSecondary) }
                }
                mark(Text("\(Image(systemName: "number"))\(names.count)"))
            }
            .help(names.joined(separator: ", "))
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)
            .accessibilityLabel((names.count == 1 ? "Tag " : "Tags ") + names.joined(separator: ", "))
        }
    }

    private func mark(_ text: Text) -> some View {
        text.font(.role(.caption)).foregroundStyle(Color.accent).lineLimit(1).fixedSize().padding(.horizontal, Space.x2).padding(.vertical, Space.half)
            .background(Color.accentWash, in: Capsule())
    }

    /// A plain press opens an entry. With Command or Shift, or while selecting, it selects.
    private func press(_ id: String, in visible: [LedgerRow]) {
        let keys = NSApp.currentEvent?.modifierFlags ?? [], several = keys.contains(.command) || keys.contains(.shift)
        guard let picked, picking || several else { selectedID = id; return }
        if !picking { pick() }
        picked.wrappedValue.click(id, in: visible.map(\.id), toggling: !keys.contains(.shift), extending: keys.contains(.shift))
    }

    private func tableSelection(_ visible: [LedgerRow]) -> Binding<Set<String>> {
        Binding(get: { picking ? picked?.wrappedValue.ids ?? [] : Set([selectedID].compactMap { $0 }) }, set: { next in
            let keys = NSApp.currentEvent?.modifierFlags ?? [], several = keys.contains(.command) || keys.contains(.shift)
            guard let picked, picking || several || next.count > 1 else { selectedID = next.first; return }
            if !picking { pick() }
            picked.wrappedValue = RowSelection(next)
        })
    }
}

extension EconomicKind {
    var title: String {
        switch self {
        case .income: "Income"
        case .expense: "Expense or refund"
        case .savings: "Savings transfer"
        case .cardPayment: "Card payment"
        case .transfer: "Transfer"
        case .debtPrincipal: "Loan principal"
        case .investment: "Investment transfer"
        case .valuation: "Valuation change"
        case .unresolved: "Unresolved"
        }
    }
}

extension JournalEvent {
    var explanation: String {
        let source: String = switch basis {
        case .automaticPair: "The amount, currency, dates and transfer details match one other account."
        case .confirmedPair: "You linked these two entries."
        case .correction: "You set this purpose."
        case .statementAllocation: "The statement itemizes this part of the payment."
        case .split: "This amount comes from a split."
        case .invalidLink: "The linked entry is missing or no longer matches."
        case .invalidSplit: "The split no longer adds up to this entry."
        case .classification: "Based on the description, account and category."
        }
        let effect: String = switch kind {
        case .income: "Included in income."
        case .expense: "Included in spending after credits."
        case .valuation: "Changes account value only."
        case .unresolved: "Included in account activity only. Choose a purpose to resolve it."
        default: resolution == .paired ? "Counted once as movement." : "Only one side is recorded. Excluded from income and spending."
        }
        return source + " " + effect
    }
}
