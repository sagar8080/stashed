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
        VStack(alignment: .leading, spacing: 20) {
            if !rows.isEmpty {
                HStack(alignment: .lastTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        OverviewCaption(title: total >= spent ? "Available across budgets" : "Over combined limits")
                        Text(planningAmount(abs(total - spent), state.currency)).font(PlanningType.number)
                            .foregroundStyle(OverviewStyle.ink)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 5) {
                        Text("\(planningAmount(spent, state.currency)) spent").font(.headline)
                        Text("of \(planningAmount(total, state.currency)) planned").foregroundStyle(OverviewStyle.muted)
                    }
                }
            }
            PlanningRule()
            PlanningHeading(title: "Category limits") {
                PlanAction(text: "New budget", icon: "plus", id: "budget-new") { edit(nil) }
            }
            if rows.isEmpty {
                Text("Set a monthly limit for a spending category. Posted purchases and refunds determine the remaining amount.").foregroundStyle(OverviewStyle.muted)
            } else {
                let picked = rows.first { $0.id == selection } ?? rows[0]
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { item in
                            Button { selection = item.id } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(item.limit.category).font(.system(size: 13, weight: .semibold))
                                        Spacer()
                                        Text(planningAmount(item.activity.spent, state.currency)).monospacedDigit()
                                    }
                                    GeometryReader { g in
                                        ZStack(alignment: .leading) {
                                            Rectangle().fill(OverviewStyle.rule.opacity(0.65))
                                            Rectangle().fill(item.left < 0 ? Color(red: 0.65, green: 0.30, blue: 0.22) : OverviewStyle.accent)
                                                .frame(width: g.size.width * min(1, max(0, amountValue(item.activity.spent / max(1, item.limit.limit)))))
                                        }
                                    }.frame(height: 5).accessibilityHidden(true)
                                    Text("\(planningAmount(abs(item.left), state.currency)) \(item.left < 0 ? "over limit" : "remaining")")
                                        .font(.caption).foregroundStyle(OverviewStyle.muted)
                                }.padding(11).frame(maxWidth: .infinity)
                                    .background(item.id == picked.id ? OverviewStyle.selection : .clear,
                                                in: RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("budget-category-" + SpendingCategory.key(item.limit.category))
                                .accessibilityAddTraits(item.id == picked.id ? .isSelected : [])
                            PlanningRule()
                        }
                    }.frame(maxWidth: .infinity)
                    PlanningDetail {
                        OverviewCaption(title: "Budget detail")
                        Text(picked.limit.category).font(PlanningType.title).foregroundStyle(OverviewStyle.ink)
                        PlanningDatum(label: "Monthly limit", value: planningAmount(picked.limit.limit, state.currency))
                        PlanningDatum(label: "Purchases", value: planningAmount(picked.activity.purchases, state.currency))
                        PlanningDatum(label: "Refunds", value: planningAmount(picked.activity.refunds, state.currency))
                        if let projection = picked.activity.projectedSpend {
                            Divider()
                            PlanningDatum(label: "Month-end estimate", value: money(projection, state.currency, cents: true))
                            Text("At the average daily pace through \(state.periodEnd.formatted(.dateTime.month(.abbreviated).day())).")
                                .font(.caption).foregroundStyle(OverviewStyle.muted)
                        }
                        HStack {
                            PlanAction(text: "Edit limit", icon: "pencil", id: "budget-edit") { edit(picked.limit) }
                            if !picked.activity.rows.isEmpty {
                                PlanAction(text: "Ledger", icon: "arrow.up.right", id: "budget-ledger") {
                                    state.openLedger(category: picked.limit.category, month: state.selectionDate)
                                }
                            }
                        }
                    }.frame(minWidth: 216, idealWidth: 280, maxWidth: 320)
                }
                if !picked.activity.rows.isEmpty {
                    PlanningRule()
                    OverviewCaption(title: picked.limit.category + " activity")
                    ForEach(Array(picked.activity.rows.prefix(5)), id: \.planningKey) { row in
                        PlanningEntry(row: row, state: state)
                    }
                }
            }
        }.onChange(of: rows.map(\.id)) { previous, current in
            if let added = current.first(where: { !previous.contains($0) }) { selection = added }
        }
    }
}
