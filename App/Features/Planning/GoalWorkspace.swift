import SwiftUI
import Charts
import FinanceCore

struct GoalWorkspace: View {
    let state: AppState
    let edit: (SavingsPlan?) -> Void
    @State private var selection: UUID?
    @State private var contribution: SavingsPlan?

    var body: some View {
        let goals = state.preferences.goals.filter { $0.currency.uppercased() == state.currency }
        VStack(alignment: .leading, spacing: Space.x5) {
            PlanningHeading(title: "Goal projections") {
                PlanAction(text: "New goal", icon: "plus", id: "goal-new") { edit(nil) }
            }
            PlanningRule()
            if let goal = goals.first(where: { $0.id == selection }) ?? goals.first {
                Picker("Savings goal", selection: Binding(get: { goal.id }, set: { selection = $0 })) {
                    ForEach(goals) { Text($0.name).tag($0.id) }
                }.fixedSize().accessibilityIdentifier("goal-picker")
                let estimate = SavingsGoal(name: goal.name, target: goal.target, saved: goal.saved, monthlyContribution: goal.monthly)
                HStack(alignment: .top, spacing: Space.x5) {
                    VStack(alignment: .leading, spacing: Space.x2) {
                        let remaining = goal.target - goal.saved
                        let near = remaining > 0 && remaining < goal.saved
                        Caption(near ? "Still needed for " + goal.name : "Saved toward " + goal.name)
                        Text(planningAmount(near ? remaining : goal.saved, state.currency) + (near ? " to go" : ""))
                            .font(PlanningType.number).foregroundStyle(Color.text)
                            .accessibilityIdentifier("goal-progress")
                        Text((near ? planningAmount(goal.saved, state.currency) + " saved " : "") + "of \(planningAmount(goal.target, state.currency)) target")
                            .foregroundStyle(Color.textSecondary)
                        if goal.target > 0 {
                            Meter(fraction: amountValue(goal.saved / goal.target), tint: .gain, overIsAttention: false)
                            GoalProjectionChart(goal: goal, asOf: state.reference, currency: state.currency)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    PlanningDetail {
                        Caption("Contribution plan")
                        Text(goal.saved >= goal.target ? "Goal reached" : estimate.projectedDate(from: state.reference).map { "~" + $0.formatted(.dateTime.month(.abbreviated).year()) } ?? "Open-ended")
                            .font(PlanningType.title).foregroundStyle(Color.text)
                        PlanningDatum(label: "Still needed", value: planningAmount(max(0, goal.target - goal.saved), state.currency))
                        PlanningDatum(label: "Per month", value: planningAmount(goal.monthly, state.currency))
                        Text("Projection assumes a fixed monthly contribution and zero interest.").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        PlanAction(text: "Record contribution", icon: "plus", id: "goal-contribution") { contribution = goal }
                        PlanAction(text: "Edit goal", icon: "pencil", id: "goal-edit") { edit(goal) }
                    }.frame(minWidth: 205, idealWidth: 260, maxWidth: 290)
                }
                if goals.count > 1 {
                    PlanningRule()
                    Caption("All savings goals")
                    ForEach(goals) { item in
                        Button { selection = item.id } label: {
                            HStack {
                                Image(systemName: item.id == goal.id ? "largecircle.fill.circle" : "circle").foregroundStyle(Color.accent)
                                Text(item.name).font(.role(.bodyStrong))
                                Spacer()
                                Text("\(planningAmount(item.saved, state.currency)) / \(planningAmount(item.target, state.currency))").monospacedDigit()
                            }.padding(.vertical, Space.x1).contentShape(Rectangle())
                        }.buttonStyle(.row).accessibilityIdentifier("goal-select-" + item.id.uuidString)
                    }
                }
            } else {
                Text("Add a savings target and a monthly contribution to see when you could reach it.").foregroundStyle(Color.textSecondary)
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
                .foregroundStyle(Color.dataNeutral).lineStyle(.init(lineWidth: 1, dash: [4, 3]))
            ForEach(0...months, id: \.self) { month in
                if let date = cal.date(byAdding: .month, value: month, to: start) {
                    let amount = max(goal.saved, min(goal.target, goal.saved + Decimal(month) * goal.monthly))
                    LineMark(x: .value("Month", date), y: .value("Projected savings", amountValue(amount)))
                        .interpolationMethod(.stepEnd).lineStyle(.init(lineWidth: 2.3)).foregroundStyle(Color.accent)
                    if month == 0 || month == months {
                        PointMark(x: .value("Month", date), y: .value("Projected savings", amountValue(amount)))
                            .foregroundStyle(Color.accent)
                    }
                }
            }
        }.chartYScale(domain: 0...max(1, amountValue(max(goal.target, goal.saved)) * 1.06))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.rule)
                AxisValueLabel { if let n = value.as(Double.self) { Text(n.formatted(.number.notation(.compactName))).font(.role(.caption)) } }
            } }
            .frame(height: 128).padding(.top, Space.x3)
            .accessibilityLabel("Projected savings in " + currency).accessibilityIdentifier("goal-projection")
        HStack {
            Text(start.formatted(.dateTime.month(.abbreviated).year()))
            Spacer()
            Text(end.formatted(.dateTime.month(.abbreviated).year()))
        }.font(.role(.caption)).foregroundStyle(Color.textSecondary)
    }
}

private struct ContributionForm: View {
    let state: AppState
    let goal: SavingsPlan
    @State private var value = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Record contribution").font(PlanningType.title).foregroundStyle(Color.text)
            Text(goal.name).font(.role(.bodyStrong))
            TextField("Amount (\(goal.currency))", text: $value).accessibilityIdentifier("goal-contribution-value")
            Text("Adds to the amount saved in this goal.").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Record") {
                    guard let amount = parsedMoney(value, currency: goal.currency), amount > 0,
                          state.preferences.goals.contains(where: { $0.id == goal.id }) else { return }
                    if state.updatePreferences({ p in
                        if let index = p.goals.firstIndex(where: { $0.id == goal.id }) { p.goals[index].saved += amount }
                    }) { dismiss() }
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("goal-contribution-save").disabled((parsedMoney(value, currency: goal.currency) ?? 0) <= 0)
            }
        }.padding(Space.x6).frame(width: 370).background(Color.canvas)
    }
}
