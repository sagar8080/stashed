import SwiftUI
import Charts
import FinanceCore

struct GoalWorkspace: View {
    let state: AppState
    let edit: (SavingsPlan?) -> Void
    @State private var selection: UUID?
    @State private var contribution: SavingsPlan?

    var body: some View {
        let goals = state.preferences.goals.filter { $0.currency == state.currency }
        VStack(alignment: .leading, spacing: 18) {
            PlanningHeading(title: "Goal projections") {
                PlanAction(text: "New goal", icon: "plus", id: "goal-new") { edit(nil) }
            }
            PlanningRule()
            if let goal = goals.first(where: { $0.id == selection }) ?? goals.first {
                Picker("Savings goal", selection: Binding(get: { goal.id }, set: { selection = $0 })) {
                    ForEach(goals) { Text($0.name).tag($0.id) }
                }.fixedSize().accessibilityIdentifier("goal-picker")
                let estimate = SavingsGoal(name: goal.name, target: goal.target, saved: goal.saved, monthlyContribution: goal.monthly)
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        OverviewCaption(title: "Saved toward " + goal.name)
                        Text(planningAmount(goal.saved, state.currency)).font(PlanningType.number).foregroundStyle(OverviewStyle.ink)
                        Text("of \(planningAmount(goal.target, state.currency)) target").foregroundStyle(OverviewStyle.muted)
                        if goal.target > 0 {
                            GoalProjectionChart(goal: goal, asOf: state.reference, currency: state.currency)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    PlanningDetail {
                        OverviewCaption(title: "Contribution plan")
                        Text(goal.saved >= goal.target ? "Goal reached" : estimate.projectedDate(from: state.reference)?.formatted(.dateTime.month(.abbreviated).year()) ?? "Open-ended")
                            .font(PlanningType.title).foregroundStyle(OverviewStyle.ink)
                        PlanningDatum(label: "Still needed", value: planningAmount(max(0, goal.target - goal.saved), state.currency))
                        PlanningDatum(label: "Per month", value: planningAmount(goal.monthly, state.currency))
                        Text("Projection assumes a fixed monthly contribution and zero interest.").font(.caption).foregroundStyle(OverviewStyle.muted)
                        PlanAction(text: "Record contribution", icon: "plus", id: "goal-contribution") { contribution = goal }
                        PlanAction(text: "Edit goal", icon: "pencil", id: "goal-edit") { edit(goal) }
                    }.frame(minWidth: 205, idealWidth: 260, maxWidth: 290)
                }
                if goals.count > 1 {
                    PlanningRule()
                    OverviewCaption(title: "All savings goals")
                    ForEach(goals) { item in
                        Button { selection = item.id } label: {
                            HStack {
                                Image(systemName: item.id == goal.id ? "largecircle.fill.circle" : "circle").foregroundStyle(OverviewStyle.accent)
                                Text(item.name).fontWeight(.medium)
                                Spacer()
                                Text("\(planningAmount(item.saved, state.currency)) / \(planningAmount(item.target, state.currency))").monospacedDigit()
                            }.padding(.vertical, 3).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("goal-select-" + item.id.uuidString)
                    }
                }
            } else {
                Text("Add a savings target and a monthly contribution to see when you could reach it.").foregroundStyle(OverviewStyle.muted)
            }
        }.onChange(of: goals.map(\.id)) { previous, current in
            if let added = current.first(where: { !previous.contains($0) }) { selection = added }
        }.sheet(item: $contribution) { goal in
            ContributionForm(state: state, goal: goal)
        }
    }
}

private struct GoalProjectionChart: View {
    let goal: SavingsPlan, asOf: Date, currency: String

    var body: some View {
        let estimate = SavingsGoal(name: goal.name, target: goal.target, saved: goal.saved, monthlyContribution: goal.monthly)
        let cal = Calendar.current
        let start = cal.startOfDay(for: asOf)
        let target = estimate.projectedDate(from: start)
        let months = min(24, max(1, target.flatMap { cal.dateComponents([.month], from: start, to: $0).month } ?? 12))
        let end = cal.date(byAdding: .month, value: months, to: start) ?? start
        Chart {
            RuleMark(y: .value("Target", amountValue(goal.target)))
                .foregroundStyle(OverviewStyle.muted.opacity(0.7)).lineStyle(.init(lineWidth: 1, dash: [4, 3]))
            ForEach(0...months, id: \.self) { month in
                if let date = cal.date(byAdding: .month, value: month, to: start) {
                    let amount = max(goal.saved, min(goal.target, goal.saved + Decimal(month) * goal.monthly))
                    LineMark(x: .value("Month", date), y: .value("Projected savings", amountValue(amount)))
                        .interpolationMethod(.stepEnd).lineStyle(.init(lineWidth: 2.3)).foregroundStyle(OverviewStyle.accent)
                    if month == 0 || month == months {
                        PointMark(x: .value("Month", date), y: .value("Projected savings", amountValue(amount)))
                            .foregroundStyle(OverviewStyle.accent)
                    }
                }
            }
        }.chartYScale(domain: 0...max(1, amountValue(max(goal.target, goal.saved)) * 1.06))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(OverviewStyle.rule.opacity(0.6))
                AxisValueLabel { if let n = value.as(Double.self) { Text(n.formatted(.number.notation(.compactName))).font(.caption2) } }
            } }
            .frame(height: 128).padding(.top, 11)
            .accessibilityLabel("Projected savings in " + currency).accessibilityIdentifier("goal-projection")
        HStack {
            Text(start.formatted(.dateTime.month(.abbreviated).year()))
            Spacer()
            Text(end.formatted(.dateTime.month(.abbreviated).year()))
        }.font(.caption2).foregroundStyle(OverviewStyle.muted)
    }
}

private struct ContributionForm: View {
    let state: AppState
    let goal: SavingsPlan
    @State private var value = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Record contribution").font(PlanningType.title).foregroundStyle(OverviewStyle.ink)
            Text(goal.name).font(.headline)
            TextField("Amount (\(goal.currency))", text: $value).accessibilityIdentifier("goal-contribution-value")
            Text("Adds to the amount saved in this goal.").font(.caption).foregroundStyle(OverviewStyle.muted)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Record") {
                    guard let amount = parsedDecimal(value), amount > 0,
                          state.preferences.goals.contains(where: { $0.id == goal.id }) else { return }
                    if state.updatePreferences({ p in
                        if let index = p.goals.firstIndex(where: { $0.id == goal.id }) { p.goals[index].saved += amount }
                    }) { dismiss() }
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("goal-contribution-save").disabled((parsedDecimal(value) ?? 0) <= 0)
            }
        }.padding(24).frame(width: 370).background(OverviewStyle.paper)
    }
}
