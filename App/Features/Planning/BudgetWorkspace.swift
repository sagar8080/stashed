import SwiftUI
import FinanceCore

struct BudgetWorkspace: View {
    let state: AppState
    let edit: (BudgetLimit?) -> Void
    @State private var selection: UUID?
    @State private var moving = false
    @State private var confirmingGroup = false
    @State private var showAllUncovered = false
    /// The list and its detail stack when they cannot sit side by side.
    @State private var narrow = false
    /// The limit before it was changed in place, so one press puts it back.
    @State private var undo: (id: UUID, limit: Decimal)?

    private struct Summary: Sendable {
        let rows: [BudgetStanding]
        let uncovered: [(category: String, amount: Decimal)]
        let outer: [BudgetStanding]
        /// The months a rollover can start from, newest first.
        let starts: [Date]

        func with(_ limits: [BudgetLimit]) -> Summary {
            func current(_ rows: [BudgetStanding]) -> [BudgetStanding] {
                rows.compactMap { row in limits.first { $0.id == row.id }.map(row.with) }
            }
            return Summary(rows: current(rows), uncovered: uncovered, outer: current(outer), starts: starts)
        }
    }

    private struct Plan: Equatable, Sendable {
        let budgets: [BudgetLimit], rollovers: [UUID: BudgetRollover], today: Date
    }

    private func setLimit(_ limit: BudgetLimit, to amount: Decimal) -> Bool {
        let kept = state.updatePreferences { preferences in
            if let index = preferences.budgets.firstIndex(where: { $0.id == limit.id }) { preferences.budgets[index].limit = amount }
        }
        if kept, undo?.id != limit.id { undo = (limit.id, limit.limit) }
        return kept
    }

    /// The group a budget could widen to: its category sits in a group with other categories, and no budget is named for that group yet.
    private func widerGroup(for limit: BudgetLimit) -> String? {
        let group = state.overlay.group(of: limit.category)
        guard group != CategoryCatalog.customGroup,
              SpendingCategory.key(group) != SpendingCategory.key(limit.category),
              (state.categoryGroups.first { $0.name == group }?.categories.count ?? 0) > 1,
              !state.preferences.budgets.contains(where: { $0.isInCurrency(limit.currency) && SpendingCategory.key($0.category) == SpendingCategory.key(group) })
        else { return nil }
        return group
    }

    var body: some View {
        // One number or one for each category: two ways to look at the same spending, never added together.
        VStack(alignment: .leading, spacing: PS.gap) {
            PulseTabs(labels: ["By category", "One number"], value: Binding(get: { state.budgetBook.leadsWithFlexible ? 1 : 0 }, set: { choice in
                state.updateFeature(BudgetBook.self) { $0.leadsWithFlexible = choice == 1 }
            })) { ["budget-mode-categories", "budget-mode-flexible"][$0] }
            if state.budgetBook.leadsWithFlexible { FlexibleBudgetView(state: state) } else { categories }
        }
        .onChange(of: state.budgetRequest, initial: true) { _, request in
            // A budget opened from elsewhere is one of the categories.
            if request != nil, state.budgetBook.leadsWithFlexible { state.updateFeature(BudgetBook.self) { $0.leadsWithFlexible = false } }
        }
    }

    @ViewBuilder private var categories: some View {
        let limits = state.preferences.budgets.filter { $0.isInCurrency(state.currency) }.sorted { $0.category < $1.category }
        // Spending depends on the categories, not the limits, so a limit can change without working it out again.
        let covered = limits.map { item in var copy = item; copy.limit = 0; return copy }
        // The same goes for what earlier months left: this month's limit has no part in it.
        let rollovers = state.budgetBook.byBudget.filter { $0.value.isOn }.mapValues { $0.settled(before: state.budgetMonth) }
        MonthlyReport(state: state, input: Plan(budgets: covered, rollovers: rollovers, today: state.throughToday)) { analytics, month, through, plan in
            let budgets = plan.budgets
            let rows = try analytics.standings(of: budgets, rollovers: plan.rollovers, month: month, through: through, today: plan.today)
            let uncovered = rows.isEmpty ? [] : analytics.uncoveredSpending(
                budgets: budgets.map(\.category), month: month, through: through)
            // A nested category consumes its group limit. Count only the outer limits.
            let ids = Set(analytics.outerBudgets(budgets).map(\.id))
            return Summary(rows: rows, uncovered: uncovered, outer: rows.filter { ids.contains($0.id) },
                           starts: analytics.recordedMonths(upTo: plan.today, through: plan.today))
        } content: { result in
            VStack(spacing: 0) {
                // Measures the room on offer, which wide content below cannot stretch.
                Color.clear.frame(height: 0).accessibilityHidden(true)
                    .onGeometryChange(for: Bool.self) { $0.size.width < 700 } action: { narrow = $0 }
                dashboard(result.with(limits))
            }
        }
        .onChange(of: limits.map(\.id)) { previous, current in
            if let added = current.first(where: { !previous.contains($0) }) { selection = added }
        }
    }

    private func dashboard(_ result: Summary) -> some View {
        let rows = result.rows, outer = result.outer, uncovered = result.uncovered
        let total = outer.reduce(Decimal.zero) { $0 + $1.room }, carried = outer.reduce(Decimal.zero) { $0 + $1.carried }
        let spent = outer.reduce(Decimal.zero) { $0 + $1.activity.spent }
        let month = rows.first?.activity
        let overall = rows.isEmpty ? nil : combined(outer, total: total, spent: spent)
        return VStack(alignment: .leading, spacing: PS.gap) {
            if let overall, let month {
                VStack(alignment: .leading, spacing: Space.x5) {
                // What is left leads, as in most budgeting apps; how long it has to last sits beside it.
                VStack(alignment: .leading, spacing: Space.x3) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Caption(total >= spent ? "Left across budgets" : "Over combined limits")
                            HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                                MoneyFigure(planningAmount(abs(total - spent), state.currency), .display)
                                    .foregroundStyle(total >= spent ? Color.text : Color.attention)
                                if total >= spent { Text(duration(month)).font(.role(.body)).foregroundStyle(Color.textSecondary) }
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: Space.x1) {
                            Text("\(planningAmount(spent, state.currency)) spent").font(.role(.bodyStrong))
                            Text("of \(planningAmount(total, state.currency)) " + (carried == 0 ? "planned" : "to spend")).foregroundStyle(Color.textSecondary)
                            if carried != 0 { Caption(signedMoney(carried, state.currency) + " carried in") }
                        }
                    }
                    Meter(fraction: total > 0 ? amountValue(spent / total) : 0, tint: overall.tint,
                          marker: month.finished ? nil : month.elapsedFraction)
                    BudgetStatusLabel(status: overall, currency: state.currency, month: month)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("budget-summary")
                Rule()
                rings(rows)
                }.leadSurface()
            }
            VStack(alignment: .leading, spacing: Space.x5) {
            PlanningHeading(title: rows.isEmpty ? "Set your first budget" : "Category limits") {
                if outer.count > 1, outer.allSatisfy(\.limitCanChange) {
                    PlanAction(text: "Move limits", icon: "arrow.left.arrow.right", id: "budget-move") { moving = true }
                        .sheet(isPresented: $moving) {
                            let preferred = outer.first { $0.left < 0 } ?? outer.first { $0.id == selection } ?? outer[0]
                            let sources = outer.filter { $0.id != preferred.id }
                            let source = sources.max { $0.left < $1.left } ?? outer[0]
                            MoveLimits(state: state, choices: outer, source: source.id, target: preferred.id)
                        }
                }
                PlanAction(text: "New budget", icon: "plus", id: "budget-new") { edit(nil) }
            }
            if rows.isEmpty {
                SceneryView(scene: .terraces).frame(height: 200).clipShape(RoundedRectangle(cornerRadius: Radius.container, style: .continuous))
                Text("Choose a category and a monthly limit. Purchases and refunds count against it.").foregroundStyle(Color.textSecondary)
                BudgetSuggestions(state: state, limit: 6)
            } else {
                let picked = rows.first { $0.id == selection } ?? rows[0]
                let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x5))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: Space.x5))
                layout {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { item in
                            Button { selection = item.id } label: {
                                VStack(alignment: .leading, spacing: Space.x2) {
                                    HStack(alignment: .center, spacing: Space.x2) {
                                        CategoryIcon(category: item.budget.category)
                                        Text(item.budget.category).font(.role(.bodyStrong))
                                        Spacer()
                                        // What is left leads the row; spent is the supporting figure below.
                                        Text(item.left < 0 ? "\(planningAmount(-item.left, state.currency)) over"
                                                           : "\(planningAmount(item.left, state.currency)) left")
                                            .font(.role(.amountStrong))
                                            .foregroundStyle(item.left < 0 ? Color.attention : Color.text)
                                    }
                                    Meter(fraction: item.fraction, tint: item.meterTint,
                                          marker: item.activity.finished ? nil : item.activity.elapsedFraction)
                                    HStack(alignment: .firstTextBaseline) {
                                        Text("\(planningAmount(item.activity.spent, state.currency)) of \(planningAmount(item.room, state.currency)) spent")
                                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                                        Spacer()
                                        BudgetStatusLabel(status: item.status, currency: state.currency, month: item.activity)
                                    }
                                }.padding(Space.x3).frame(maxWidth: .infinity)
                                    .accessibilityElement(children: .combine)
                                    .background(item.id == picked.id ? Color.accentWash : .clear,
                                                in: RoundedRectangle(cornerRadius: Radius.inner)).contentShape(Rectangle())
                            }.buttonStyle(.row).accessibilityIdentifier("budget-category-" + SpendingCategory.key(item.budget.category))
                                .accessibilityAddTraits(item.id == picked.id ? .isSelected : [])
                            PlanningRule()
                        }
                    }.frame(minWidth: 240, idealWidth: 300, maxWidth: narrow ? .infinity : 340)
                    PlanningDetail {
                        HStack(spacing: Space.x2) {
                            CategoryIcon(category: picked.budget.category, size: 26)
                            Text(picked.budget.category).font(PlanningType.title).foregroundStyle(Color.text)
                            Spacer(minLength: Space.x2)
                            if picked.limitCanChange {
                            if let undo, undo.id == picked.id, undo.limit != picked.limit {
                                Button("Undo") { if setLimit(picked.budget, to: undo.limit) { self.undo = nil } }
                                    .controlSize(.small).help("Back to " + planningAmount(undo.limit, state.currency))
                                    .accessibilityLabel("Undo, back to " + planningAmount(undo.limit, state.currency))
                                    .accessibilityIdentifier("budget-limit-undo")
                            }
                            AmountStepper(label: "Monthly limit", value: picked.limit, currency: state.currency,
                                          identifier: "budget-limit") { setLimit(picked.budget, to: $0) }.id(picked.id)
                            } else {
                                Text("Limit then, " + planningAmount(picked.limit, state.currency)).font(.role(.amount)).foregroundStyle(Color.textSecondary)
                            }
                        }
                        BudgetStatusLabel(status: picked.status, currency: state.currency, month: picked.activity)
                        MonthlyReport(state: state, input: picked.budget.category) { analytics, month, through, category in
                            analytics.spendingPace(month: month, through: through, category: category)
                        } content: { pace in
                            PaceChart(pace: pace, currency: state.currency, limit: picked.limit, carried: picked.carried,
                                      tint: .category(picked.budget.category), height: 230,
                                      onLimit: picked.limitCanChange ? { setLimit(picked.budget, to: $0) } : nil)
                        }.accessibilityIdentifier("budget-pace")
                        BudgetRolloverRow(state: state, standing: picked, starts: result.starts).id(picked.id)
                        PlanningDatum(label: "Purchases", value: planningAmount(picked.activity.purchases, state.currency))
                        PlanningDatum(label: "Refunds", value: planningAmount(picked.activity.refunds, state.currency))
                        if !picked.activity.finished, picked.left > 0, picked.activity.daysLeft > 0 {
                            Divider()
                            PlanningDatum(label: "Left per day", value: planningAmount(
                                CurrencyPrecision.rounded(picked.left / Decimal(picked.activity.daysLeft + 1), currency: state.currency, mode: .down), state.currency))
                            Text("For the rest of \(state.periodEnd.formatted(.dateTime.month(.wide))), today included")
                                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }
                        if let projection = picked.activity.projectedSpend {
                            PlanningDatum(label: "Month-end estimate", value: "~" + money(projection, state.currency))
                            Text("What is spent so far, plus what the months before spent after \(state.periodEnd.formatted(.dateTime.month(.abbreviated).day())).")
                                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }
                        if let group = widerGroup(for: picked.budget) {
                            Divider()
                            Text("This budget counts only " + picked.budget.category + ". The " + group + " group also holds " +
                                 ListFormatter.localizedString(byJoining: (state.categoryGroups.first { $0.name == group }?.categories ?? [])
                                    .filter { SpendingCategory.key($0) != SpendingCategory.key(picked.budget.category) }.prefix(3).map { $0 }) + ".")
                                .font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                            PlanAction(text: "Cover all of " + group, icon: "arrow.up.left.and.arrow.down.right", id: "budget-widen") {
                                confirmingGroup = true
                            }
                            .confirmationDialog("Combine limits into \(group)?", isPresented: $confirmingGroup) {
                                Button("Combine limits") { state.combineBudgets(into: picked.budget, group: group) }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                let inside = rows.filter { SpendingCategory.key(state.overlay.group(of: $0.budget.category)) == SpendingCategory.key(group) }
                                let names = ListFormatter.localizedString(byJoining: inside.map(\.budget.category))
                                let limit = inside.reduce(Decimal.zero) { $0 + $1.budget.limit }
                                let carries = inside.contains { state.budgetBook[$0.id]?.isOn == true }
                                Text("This replaces \(names) with one \(money(limit, state.currency)) monthly limit for all of \(group). "
                                     + (carries ? "What they carried over stays." : "It applies to every month."))
                            }
                        }
                        HStack {
                            PlanAction(text: "Edit limit", icon: "pencil", id: "budget-edit") { edit(picked.budget) }
                            if !picked.activity.rows.isEmpty {
                                PlanAction(text: "Transactions", icon: Destination.transactions.symbol, id: "budget-ledger") {
                                    state.openLedger(month: state.selectionDate, budget: picked.budget.category)
                                }
                            }
                        }
                    }.frame(minWidth: 320, maxWidth: .infinity)
                }
                }
            }.reportSurface()
            if !rows.isEmpty {
                let picked = rows.first { $0.id == selection } ?? rows[0]
                if !uncovered.isEmpty {
                    VStack(alignment: .leading, spacing: Space.x2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Spending no budget covers").font(.role(.bodyStrong))
                            Spacer()
                            Text(planningAmount(uncovered.reduce(Decimal.zero) { $0 + $1.amount }, state.currency)).font(.role(.amountStrong))
                        }
                        RankBars(items: uncovered.prefix(showAllUncovered ? uncovered.count : 6).map {
                            RankItem(name: $0.category, amount: $0.amount, color: .category($0.category), symbolCategory: $0.category)
                        }, currency: state.currency) { item in
                            state.openLedger(category: item.name, month: state.selectionDate)
                        }
                        if uncovered.count > 6 {
                            Button(showAllUncovered ? "Show fewer" : "Show all \(uncovered.count) categories") { showAllUncovered.toggle() }
                                .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                        }
                    }.accessibilityIdentifier("budget-uncovered").reportSurface()
                }
                BudgetSuggestions(state: state, limit: 3, card: true)
                if !picked.activity.rows.isEmpty {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        Text(picked.budget.category + " activity").font(.role(.bodyStrong))
                        ForEach(Array(picked.activity.rows.prefix(5)), id: \.planningKey) { row in
                            PlanningEntry(row: row, state: state)
                        }
                    }.reportSurface()
                }
            }
        }
        .onChange(of: state.budgetRequest, initial: true) { _, request in
            if let request { selection = request; state.budgetRequest = nil }
        }
    }

    /// Every budget at a glance. A ring picks the budget shown below.
    private func rings(_ rows: [BudgetStanding]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 116, maximum: 180), spacing: Space.x3)], alignment: .leading, spacing: Space.x5) {
            ForEach(rows) { item in
                Button { selection = item.id } label: {
                    BudgetRingTile(item, currency: state.currency).padding(.vertical, Space.x2).contentShape(Rectangle())
                }.buttonStyle(.row).accessibilityIdentifier("budget-ring-" + SpendingCategory.key(item.budget.category))
            }
        }
    }

    /// The status of all budgets together, judged the same way as one budget.
    private func combined(_ rows: [BudgetStanding], total: Decimal, spent: Decimal) -> BudgetStatus {
        if spent > total { return .over(by: spent - total) }
        if rows.contains(where: { $0.activity.finished }) { return .finishedUnder(by: total - spent) }
        let projected = rows.reduce(Decimal.zero) { $0 + ($1.activity.projectedSpend ?? max(0, $1.activity.spent)) }
        if rows.contains(where: { $0.activity.projectedSpend != nil }), projected > total + total / 20 { return .aheadOfPace(projectedOver: projected - total) }
        return .onTrack(left: total - spent)
    }

    private func duration(_ month: BudgetActivity) -> String {
        if month.finished { return "at month end" }
        switch month.daysLeft {
        case 0: return "for today"
        default: return "for \(month.daysLeft + 1) days"
        }
    }

}

extension BudgetStanding {
    /// Its own colour while it is on track, the warning's colour once it is not.
    var meterTint: Color {
        switch status {
        case .onTrack, .finishedUnder: .category(budget.category)
        case .aheadOfPace, .over: status.tint
        }
    }
}

/// A budget's status in a word, a symbol and its colour: green on track, amber ahead of pace,
/// red over. The symbol and the words carry it for anyone who cannot see the colour.
struct BudgetStatusLabel: View {
    let status: BudgetStatus
    let currency: String
    let month: BudgetActivity

    var body: some View {
        Label {
            Text(words)
        } icon: {
            Image(systemName: status.symbol)
        }
        .font(.role(.caption))
        .foregroundStyle(status.tint)
        .labelStyle(.titleAndIcon)
    }

    private var words: String {
        switch status {
        case .onTrack: return month.projectedSpend == nil && month.spent <= 0 ? "Nothing spent yet" : "On track"
        case .aheadOfPace(let over): return "Estimated ~\(money(over, currency)) over"
        case .over(let by): return month.finished ? "Ended \(money(by, currency)) over" : "Over by \(money(by, currency))"
        case .finishedUnder(let by): return "Ended \(money(by, currency)) under"
        }
    }
}

extension BudgetStatus {
    var tint: Color {
        switch self {
        case .onTrack, .finishedUnder: .gain
        case .aheadOfPace: .caution
        case .over: .attention
        }
    }

    var symbol: String {
        switch self {
        case .onTrack, .finishedUnder: "checkmark.circle"
        case .aheadOfPace: "exclamationmark.triangle"
        case .over: "exclamationmark.circle"
        }
    }
}

/// Limits worked out from past months, each with its reason and one click to accept.
private struct BudgetSuggestions: View {
    let state: AppState
    let limit: Int
    /// On its own card, or as a part of the one it is in.
    var card = false
    @State private var found: [BudgetSuggestion] = []

    private struct Key: Equatable {
        let revision: UInt64, budgets: [BudgetLimit], currency: String
    }

    var body: some View {
        Group {
            if !found.isEmpty, card { list.reportSurface() } else if !found.isEmpty { list }
        }
        .task(id: Key(revision: state.ledgerRevision, budgets: state.preferences.budgets, currency: state.currency)) {
            found = state.budgetSuggestions
        }
    }

    private var list: some View {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text("Suggested from your past spending").font(.role(.bodyStrong))
                    ForEach(found.prefix(limit)) { item in
                        HStack(spacing: Space.x3) {
                            CategoryIcon(category: item.category)
                            VStack(alignment: .leading, spacing: Space.half) {
                                Text(item.category).font(.role(.bodyStrong))
                                Text(reason(item)).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: Space.x2)
                            Text(money(item.suggested, state.currency) + " a month").font(.role(.amountStrong))
                            Button(item.current == nil ? "Add" : "Change") { state.accept(item) }
                                .accessibilityLabel((item.current == nil ? "Add a budget for " : "Change the budget for ") + item.category)
                                .accessibilityIdentifier("budget-suggestion-" + item.id)
                        }.padding(.vertical, Space.x1)
                    }
                }.accessibilityElement(children: .contain).accessibilityIdentifier("budget-suggestions")
    }

    private func reason(_ item: BudgetSuggestion) -> String {
        switch item.reason {
        case .noBudget: "You usually spend about \(money(item.typical, state.currency)) a month."
        case .oftenOver(let months, let total): "You went over in \(months) of the last \(total) months."
        case .alwaysUnder(let highest): "Your highest month was \(money(highest, state.currency)), well under the limit."
        }
    }
}

private struct MoveLimits: View {
    let state: AppState
    let choices: [BudgetStanding]
    @State var source: UUID
    @State var target: UUID
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var preview: [BudgetLimit]? {
        guard let amount = parsedMoney(text, currency: state.currency) else { return nil }
        return state.analytics.movingLimit(amount, from: source, to: target, in: state.preferences.budgets,
                                           month: state.selectionDate, through: state.periodEnd,
                                           carried: Dictionary(uniqueKeysWithValues: choices.map { ($0.id, $0.carried) }))
    }

    var body: some View {
        let changes = preview
        let carries = choices.contains { ($0.id == source || $0.id == target) && state.budgetBook[$0.id]?.isOn == true }
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Move budget limits").font(.role(.title))
            Text((carries ? "Changes both limits from this month on. A budget that carries over keeps its earlier limits. " : "Changes the monthly limits for every month. ") + "The combined limit stays the same. No money moves between accounts.")
                .font(.role(.body)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: Space.x3, verticalSpacing: Space.x3) {
                choice("From", $source, changes)
                choice("To", $target, changes)
                GridRow {
                    Text("Amount")
                    TextField("Amount (\(state.currency))", text: $text).accessibilityLabel("Amount (\(state.currency))").focused($focused).textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("budget-move-amount")
                }
            }
            if let donor = choices.first(where: { $0.id == source }) {
                let left = max(0, min(donor.left, donor.room))
                if source == target {
                    Text("Choose two different budgets.").foregroundStyle(Color.attention)
                } else if !text.isEmpty && changes == nil {
                    Text("Enter a positive amount within \(money(left, state.currency)) and leave a positive limit.").foregroundStyle(Color.attention)
                } else {
                    Caption("\(money(left, state.currency)) uncommitted in \(donor.budget.category) for \(state.selectionDate.formatted(.dateTime.month(.wide))).")
                }
            }
            Rule()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("budget-move-cancel")
                Spacer()
                Button("Save limits") {
                    guard let result = preview else { return }
                    if state.updatePreferences({ $0.budgets = result }) { dismiss() }
                }
                .buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(changes == nil).accessibilityIdentifier("budget-move-save")
            }
        }
        .frame(width: 460).padding(Space.x6)
        .onAppear { focused = true }
    }

    private func choice(_ title: String, _ id: Binding<UUID>, _ changes: [BudgetLimit]?) -> some View {
        GridRow {
            Text(title)
            Picker(title, selection: id) {
                ForEach(choices) { item in Text(item.budget.category).tag(item.id) }
            }.labelsHidden().frame(minWidth: 150)
            if let item = choices.first(where: { $0.id == id.wrappedValue }) {
                Text(money(item.limit, state.currency)).font(.role(.amount)).foregroundStyle(Color.textSecondary)
                if let updated = changes?.first(where: { $0.id == item.id }) {
                    Image(systemName: "arrow.right").accessibilityLabel("becomes")
                    Text(money(updated.limit, state.currency)).font(.role(.amountStrong))
                        .accessibilityIdentifier("budget-move-preview-" + title.lowercased())
                }
            }
        }
    }
}
