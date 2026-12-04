import SwiftUI
import FinanceCore

struct BudgetWorkspace: View {
    let state: AppState
    let edit: (BudgetLimit?) -> Void
    @State private var selection: UUID?

    private struct Line: Identifiable {
        var id: UUID { limit.id }
        let limit: BudgetLimit
        let activity: BudgetActivity
        var left: Decimal { limit.limit - activity.spent }
        var status: BudgetStatus { activity.status(limit: limit.limit) }
        var fraction: Double { amountValue(activity.spent / max(1, limit.limit)) }
    }

    private var lines: [Line] {
        let analytics = state.analytics
        return state.preferences.budgets.filter { $0.currency == state.currency }.sorted { $0.category < $1.category }.map {
            Line(limit: $0, activity: analytics.budgetActivity(category: $0.category, month: state.selectionDate, through: state.periodEnd))
        }
    }

    var body: some View {
        let rows = lines
        let total = rows.reduce(Decimal.zero) { $0 + $1.limit.limit }
        let spent = rows.reduce(Decimal.zero) { $0 + $1.activity.spent }
        let month = rows.first?.activity
        let overall = rows.isEmpty ? nil : combined(rows, total: total, spent: spent)
        VStack(alignment: .leading, spacing: 20) {
            if let overall, let month {
                // What is left leads, as in most budgeting apps; how long it has to last sits beside it.
                VStack(alignment: .leading, spacing: Space.x3) {
                    HStack(alignment: .lastTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Caption(total >= spent ? "Left across budgets" : "Over combined limits")
                            HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                                Text(planningAmount(abs(total - spent), state.currency)).font(PlanningType.number)
                                    .foregroundStyle(total >= spent ? Color.text : Color.attention)
                                if total >= spent { Text(duration(month)).font(.role(.body)).foregroundStyle(Color.textSecondary) }
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 5) {
                            Text("\(planningAmount(spent, state.currency)) spent").font(.role(.bodyStrong))
                            Text("of \(planningAmount(total, state.currency)) planned").foregroundStyle(Color.textSecondary)
                        }
                    }
                    Meter(fraction: amountValue(spent / max(1, total)), tint: overall.tint,
                          marker: month.finished ? nil : month.elapsedFraction)
                    BudgetStatusLabel(status: overall, currency: state.currency, month: month)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("budget-summary")
            }
            PlanningRule()
            PlanningHeading(title: "Category limits") {
                PlanAction(text: "New budget", icon: "plus", id: "budget-new") { edit(nil) }
            }
            if rows.isEmpty {
                Text("Set a monthly limit for a spending category. Posted purchases and refunds determine the remaining amount.").foregroundStyle(Color.textSecondary)
            } else {
                let picked = rows.first { $0.id == selection } ?? rows[0]
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { item in
                            Button { selection = item.id } label: {
                                VStack(alignment: .leading, spacing: Space.x2) {
                                    HStack(alignment: .center, spacing: Space.x2) {
                                        CategoryIcon(category: item.limit.category)
                                        Text(item.limit.category).font(.role(.bodyStrong))
                                        Spacer()
                                        // What is left leads the row; spent is the supporting figure below.
                                        Text(item.left < 0 ? "\(planningAmount(-item.left, state.currency)) over"
                                                           : "\(planningAmount(item.left, state.currency)) left")
                                            .font(.role(.amountStrong))
                                            .foregroundStyle(item.left < 0 ? Color.attention : Color.text)
                                    }
                                    Meter(fraction: item.fraction, tint: item.status.tint,
                                          marker: item.activity.finished ? nil : item.activity.elapsedFraction)
                                    HStack(alignment: .firstTextBaseline) {
                                        Text("\(planningAmount(item.activity.spent, state.currency)) of \(planningAmount(item.limit.limit, state.currency)) spent")
                                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                                        Spacer()
                                        BudgetStatusLabel(status: item.status, currency: state.currency, month: item.activity)
                                    }
                                }.padding(Space.x3).frame(maxWidth: .infinity)
                                    .accessibilityElement(children: .combine)
                                    .background(item.id == picked.id ? Color.accentWash : .clear,
                                                in: RoundedRectangle(cornerRadius: Radius.inner)).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("budget-category-" + SpendingCategory.key(item.limit.category))
                                .accessibilityAddTraits(item.id == picked.id ? .isSelected : [])
                            PlanningRule()
                        }
                    }.frame(maxWidth: .infinity)
                    PlanningDetail {
                        Caption("Budget detail")
                        HStack(spacing: Space.x2) {
                            CategoryIcon(category: picked.limit.category, size: 26)
                            Text(picked.limit.category).font(PlanningType.title).foregroundStyle(Color.text)
                        }
                        BudgetStatusLabel(status: picked.status, currency: state.currency, month: picked.activity)
                        PlanningDatum(label: "Monthly limit", value: planningAmount(picked.limit.limit, state.currency))
                        PlanningDatum(label: "Purchases", value: planningAmount(picked.activity.purchases, state.currency))
                        PlanningDatum(label: "Refunds", value: planningAmount(picked.activity.refunds, state.currency))
                        if !picked.activity.finished, picked.left > 0, picked.activity.daysLeft > 0 {
                            Divider()
                            PlanningDatum(label: "Left per day", value: planningAmount(
                                roundedCents(picked.left / Decimal(picked.activity.daysLeft + 1)), state.currency))
                            Text("To stay within the limit for the rest of \(state.periodEnd.formatted(.dateTime.month(.wide))), today included.")
                                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }
                        if let projection = picked.activity.projectedSpend {
                            PlanningDatum(label: "Month-end estimate", value: "~" + money(projection, state.currency))
                            Text("At the average daily pace through \(state.periodEnd.formatted(.dateTime.month(.abbreviated).day())).")
                                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }
                        HStack {
                            PlanAction(text: "Edit limit", icon: "pencil", id: "budget-edit") { edit(picked.limit) }
                            if !picked.activity.rows.isEmpty {
                                PlanAction(text: "Ledger", icon: Destination.transactions.symbol, id: "budget-ledger") {
                                    state.openLedger(category: picked.limit.category, month: state.selectionDate)
                                }
                            }
                        }
                    }.frame(minWidth: 216, idealWidth: 280, maxWidth: 320)
                }
                if !picked.activity.rows.isEmpty {
                    PlanningRule()
                    Caption(picked.limit.category + " activity")
                    ForEach(Array(picked.activity.rows.prefix(5)), id: \.planningKey) { row in
                        PlanningEntry(row: row, state: state)
                    }
                }
            }
        }.onChange(of: rows.map(\.id)) { previous, current in
            if let added = current.first(where: { !previous.contains($0) }) { selection = added }
        }
    }

    /// The status of all budgets together, judged the same way as one budget.
    private func combined(_ rows: [Line], total: Decimal, spent: Decimal) -> BudgetStatus {
        if spent > total { return .over(by: spent - total) }
        if rows.contains(where: { $0.activity.finished }) { return .finishedUnder(by: total - spent) }
        let projected = rows.reduce(Decimal.zero) { $0 + ($1.activity.projectedSpend ?? max(0, $1.activity.spent)) }
        let elapsed = rows.first?.activity.elapsedFraction ?? 1
        if spent > total * Decimal(elapsed) + total / 20, projected > total { return .aheadOfPace(projectedOver: projected - total) }
        return .onTrack(left: total - spent)
    }

    private func duration(_ month: BudgetActivity) -> String {
        if month.finished { return "at month end" }
        switch month.daysLeft {
        case 0: return "for today"
        default: return "for \(month.daysLeft + 1) days"
        }
    }

    private func roundedCents(_ value: Decimal) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, 2, .down)
        return result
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
        case .aheadOfPace(let over): return "Trending \(money(over, currency)) over"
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
