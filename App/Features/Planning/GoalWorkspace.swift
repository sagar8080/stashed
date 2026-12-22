import SwiftUI
import Charts
import FinanceCore

struct GoalWorkspace: View {
    let state: AppState
    let edit: (SavingsPlan?) -> Void
    @State private var selection: UUID?
    @State private var contribution: SavingsPlan?
    @State private var narrow = false
    /// The monthly amount before it was changed in place, so one press puts it back.
    @State private var undo: (id: UUID, monthly: Decimal)?

    var body: some View {
        let goals = state.preferences.goals.filter { $0.currency.uppercased() == state.currency }
        VStack(alignment: .leading, spacing: PS.gap) {
            if let goal = goals.first(where: { $0.id == selection }) ?? goals.first {
                let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x8))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: Space.x10))
                layout {
                    summary(goal, goals: goals).frame(minWidth: 260, idealWidth: 300, maxWidth: narrow ? .infinity : 330, alignment: .leading)
                    if goal.target > 0 {
                        GoalProjectionChart(state: state, goal: goal, others: others(than: goal, in: goals), asOf: state.reference, currency: state.currency) { setMonthly(goal, to: $0) }
                            .id(goal.id)
                    }
                }.leadSurface()
                VStack(alignment: .leading, spacing: Space.x3) {
                    PlanningHeading(title: "All goals") { PlanAction(text: "New goal", icon: "plus", id: "goal-new") { edit(nil) } }
                    ForEach(goals) { item in
                        Button { selection = item.id } label: {
                            HStack(spacing: Space.x4) {
                                // The balloon climbs with the savings.
                                SceneryView(scene: .lake, progress: item.target > 0 ? amountValue(item.saved / item.target) : 0, compact: true)
                                    .frame(width: 84, height: 56).clipShape(RoundedRectangle(cornerRadius: Radius.element, style: .continuous))
                                VStack(spacing: Space.x2) {
                                    HStack {
                                        Text(item.name).font(.role(.bodyStrong))
                                        Spacer()
                                        Text(planningAmount(item.saved, state.currency)).font(.role(.amountStrong))
                                        Text("of " + planningAmount(item.target, state.currency)).font(.role(.amount)).foregroundStyle(Color.textSecondary)
                                    }
                                    Meter(fraction: item.target > 0 ? amountValue(item.saved / item.target) : 0, tint: .gain, overIsAttention: false)
                                }
                            }
                            .padding(Space.x3)
                            .background(item.id == goal.id ? Color.accentWash : .clear, in: RoundedRectangle(cornerRadius: Radius.element))
                            .contentShape(Rectangle()).accessibilityElement(children: .combine)
                        }.buttonStyle(.row).accessibilityIdentifier("goal-select-" + item.id.uuidString)
                            .accessibilityAddTraits(item.id == goal.id ? .isSelected : [])
                    }
                }.reportSurface()
            } else {
                EmptyMessage(symbol: "flag", title: "Your first goal", detail: "Set a target, then drag its finish date to see what it takes each month.", scene: .lake) {
                    Button("New goal") { edit(nil) }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("goal-new")
                }.reportSurface()
            }
        }.onGeometryChange(for: Bool.self) { $0.size.width < 700 } action: { narrow = $0 }
        .onChange(of: goals.map(\.id)) { previous, current in
            if let added = current.first(where: { !previous.contains($0) }) { selection = added }
        }.sheet(item: $contribution) { goal in
            ContributionForm(state: state, goal: goal)
        }
    }

    private func summary(_ goal: SavingsPlan, goals: [SavingsPlan]) -> some View {
        let remaining = goal.target - goal.saved
        let near = remaining > 0 && remaining < goal.saved
        return VStack(alignment: .leading, spacing: Space.x3) {
            Picker("Savings goal", selection: Binding(get: { goal.id }, set: { selection = $0 })) {
                ForEach(goals) { Text($0.name).tag($0.id) }
            }.labelsHidden().fixedSize().accessibilityLabel("Savings goal").accessibilityIdentifier("goal-picker")
            VStack(alignment: .leading, spacing: Space.x1) {
                Caption(near ? "Still needed" : "Saved")
                HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                    MoneyFigure(planningAmount(near ? remaining : goal.saved, state.currency), .display)
                    if near { Text("to go").foregroundStyle(Color.textSecondary) }
                }.accessibilityElement(children: .combine).accessibilityIdentifier("goal-progress")
                Text((near ? planningAmount(goal.saved, state.currency) + " saved " : "") + "of \(planningAmount(goal.target, state.currency))")
                    .foregroundStyle(Color.textSecondary)
            }
            if goal.target > 0 { Meter(fraction: amountValue(goal.saved / goal.target), tint: .gain, overIsAttention: false) }
            HStack(spacing: Space.x3) {
                Text("Each month").font(.role(.bodyStrong))
                Spacer(minLength: 0)
                if let undo, undo.id == goal.id, undo.monthly != goal.monthly {
                    Button("Undo") { if setMonthly(goal, to: undo.monthly) { self.undo = nil } }.controlSize(.small)
                        .accessibilityLabel("Undo, back to " + planningAmount(undo.monthly, state.currency) + " a month")
                        .accessibilityIdentifier("goal-monthly-undo")
                }
                AmountStepper(label: "Monthly contribution", value: goal.monthly, currency: state.currency, step: 25,
                              identifier: "goal-monthly") { setMonthly(goal, to: $0) }.id(goal.id)
            }.padding(.top, Space.x2)
            HStack(spacing: Space.x2) {
                PlanAction(text: "Add money", icon: "plus", id: "goal-contribution") { contribution = goal }
                PlanAction(text: "Edit goal", icon: "pencil", id: "goal-edit") { edit(goal) }
            }
        }
    }

    /// What the other goals still being saved for take from the same months.
    private func others(than goal: SavingsPlan, in goals: [SavingsPlan]) -> Decimal {
        goals.filter { $0.id != goal.id && $0.saved < $0.target }.reduce(0) { $0 + max(0, $1.monthly) }
    }

    private func setMonthly(_ goal: SavingsPlan, to amount: Decimal) -> Bool {
        let kept = state.updatePreferences { preferences in
            if let index = preferences.goals.firstIndex(where: { $0.id == goal.id }) { preferences.goals[index].monthly = amount }
        }
        if kept, undo?.id != goal.id { undo = (goal.id, goal.monthly) }
        return kept
    }
}

/// Savings growing to the target one contribution at a time. Drag the finish to another month and the
/// contribution that reaches it is worked out, rounded up so the target is never missed.
private struct GoalProjectionChart: View {
    let state: AppState
    let goal: SavingsPlan, others: Decimal, asOf: Date, currency: String
    let save: (Decimal) -> Bool
    /// What past months saved, newest last, and how many of them to go by.
    @State private var past: [PastSaving]?
    @State private var going = GoalForecast.usualMonths
    @State private var forecast: (question: Question, answer: GoalForecast?)?
    /// The finish under the pointer, and the span it was picked up on, which must not move while dragging.
    @State private var draft: Int?
    @State private var held: Int?
    private let longest = 120

    private struct Question: Equatable, Sendable { let goal: SavingsGoal, others: Decimal, past: [Decimal], currency: String }
    private struct History: Equatable { let revision: UInt64, currency: String, through: Date }

    private func question(_ monthly: Decimal) -> Question? {
        guard let past, past.count >= GoalForecast.monthsNeeded, monthly > 0, goal.saved < goal.target else { return nil }
        return Question(goal: SavingsGoal(name: "", target: goal.target, saved: goal.saved, monthlyContribution: monthly), others: others,
                        past: past.suffix(going).map(\.saved), currency: currency)
    }

    private var plan: SavingsGoal { SavingsGoal(name: goal.name, target: goal.target, saved: goal.saved, monthlyContribution: goal.monthly) }
    private func amount(_ months: Int) -> Decimal? { plan.contribution(finishingIn: months, digits: currencyDigits(currency)) }

    var body: some View {
        let cal = Calendar.current, start = cal.startOfDay(for: asOf)
        let reached = goal.saved >= goal.target
        let monthly = draft.flatMap(amount) ?? goal.monthly
        let finish = draft ?? plan.months
        let span = held ?? min(longest, max(6, finish.map { $0 + max(3, $0 / 3) } ?? 12))
        let shown = finish.map { min($0, span) }
        func name(_ month: Int, long: Bool = false) -> String {
            let date = cal.date(byAdding: .month, value: month, to: start) ?? start
            return date.formatted(long ? .dateTime.month(.wide).year() : .dateTime.month(.abbreviated).year(.twoDigits))
        }
        let end = shown ?? span
        let points = (0...end).map { (month: $0, amount: amountValue(max(goal.saved, min(goal.target, goal.saved + Decimal($0) * monthly)))) }
        let top = max(1, amountValue(max(goal.target, goal.saved)))
        let asked = question(monthly), current = forecast?.question == asked, answer = forecast?.answer
        let band = (current ? answer?.path ?? [] : []).filter { $0.id <= span }
        return VStack(alignment: .leading, spacing: Space.x3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                Text(reached ? "Goal reached" : finish.map { "~" + name($0, long: true) } ?? "No finish date yet")
                    .font(PlanningType.title).accessibilityIdentifier("goal-finish")
                if !reached, monthly > 0 { Text(planningAmount(monthly, currency) + " a month").foregroundStyle(Color.textSecondary) }
            }
            if !reached { odds(answer, asked: asked, current: current, start: start) }
            Chart {
                ForEach(band) { point in
                    AreaMark(x: .value("Month", point.id), yStart: .value("Low", amountValue(point.low)), yEnd: .value("High", amountValue(point.high)), series: .value("Part", "Band"))
                        .interpolationMethod(.stepEnd).foregroundStyle(PS.sea.opacity(0.28))
                }
                RuleMark(y: .value("Target", amountValue(goal.target)))
                    .foregroundStyle(PS.bright.opacity(0.35)).lineStyle(.init(lineWidth: 1, dash: [2, 4]))
                ForEach(points, id: \.month) { point in
                    if band.isEmpty {
                        AreaMark(x: .value("Month", point.month), y: .value("Projected savings", point.amount))
                            .interpolationMethod(.stepEnd).foregroundStyle(Color.accent.fade)
                    }
                    LineMark(x: .value("Month", point.month), y: .value("Projected savings", point.amount))
                        .interpolationMethod(.stepEnd).lineStyle(.init(lineWidth: 2.5, lineJoin: .round)).foregroundStyle(Color.accent)
                }
            }
            .chartXScale(domain: 0...span).chartYScale(domain: 0...(top * 1.12))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { value in
                if let month = value.as(Int.self) { AxisValueLabel { Text(name(month)).foregroundStyle(Color.textSecondary) } }
            } }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(PS.leadRule)
                AxisValueLabel { if let n = value.as(Double.self) { Text(axisMoney(Decimal(n), currency)).foregroundStyle(Color.textSecondary) } }
            } }
            .chartPlotStyle { $0.wipesIn() }
            .chartOverlay { proxy in if !reached { knob(proxy, finish: shown, span: span) } }
            .motion(.value, value: goal)
            .frame(height: 220)
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
            .accessibilityLabel("Projected finish").accessibilityValue(finish.map { name($0, long: true) } ?? "No finish date")
            .accessibilityAdjustableAction { direction in
                let next = (plan.months ?? 12) + (direction == .increment ? 1 : -1)
                if !reached, (1...longest).contains(next), let monthly = amount(next) { _ = save(monthly) }
            }
            .accessibilityIdentifier("goal-projection")
            if !band.isEmpty {
                HStack(spacing: Space.x4) {
                    ChartKey("Your plan") { Rectangle().fill(Color.accent).frame(width: 18, height: 2.5) }
                    ChartKey("8 in 10 simulated futures") { RoundedRectangle(cornerRadius: Radius.inner).fill(PS.sea.opacity(0.28)).frame(width: 18, height: 10) }
                }.accessibilityHidden(true)
            }
            Caption(reached ? "You have saved the full target." : "Drag the dot to change the finish date. No interest assumed.")
        }
        .onChange(of: goal) { draft = nil; held = nil }
        .task(id: History(revision: state.ledgerRevision, currency: currency, through: state.throughToday)) {
            let analytics = state.analytics, through = state.throughToday
            guard let found = try? await AppState.background({ analytics.pastSaving(before: through) }), !Task.isCancelled else { return }
            past = found
        }
        .task(id: asked) {
            guard let asked else { return }
            guard let found = try? await AppState.background({
                try GoalForecast.simulate(asked.goal, otherGoals: asked.others, past: asked.past, currency: asked.currency)
            }), !Task.isCancelled else { return }
            forecast = (asked, found)
        }
    }

    /// The share of simulated futures that finish by the plan's date, and what it rests on.
    @ViewBuilder private func odds(_ answer: GoalForecast?, asked: Question?, current: Bool, start: Date) -> some View {
        if let past, asked != nil {
            let used = past.suffix(going).map(\.saved)
            if let answer {
                HStack(spacing: Space.half) {
                    Text(answer.odds.sentenceText).font(.role(.amountStrong))
                    Text("of simulated futures get there by then").foregroundStyle(Color.textSecondary)
                    InfoSign("Your plan played out \(GoalForecast.trials.formatted()) times. Each month saves what one of your past months saved, picked at random. Your goals take their monthly amounts from it, and catch up later when a month falls short. The future may not look like these months.", about: "simulated futures")
                    Spacer(minLength: Space.x2)
                    if past.count > GoalForecast.monthsNeeded {
                        Menu("Last \(used.count) months") {
                            ForEach([6, 12, 24].filter { $0 < past.count } + [past.count], id: \.self) { count in
                                Button("Last \(count) months") { going = count }
                            }
                        }.controlSize(.small).fixedSize().accessibilityLabel("Past months to go by").accessibilityIdentifier("goal-odds-months")
                    }
                }.opacity(current ? 1 : 0.5).accessibilityElement(children: .contain).accessibilityIdentifier("goal-odds")
                if let low = used.min(), let high = used.max() {
                    let later = answer.likely.flatMap { $0 > answer.planned ? Calendar.current.date(byAdding: .month, value: $0, to: start) : nil }
                    Caption("Those months saved from \(signedMoney(low, currency)) to \(signedMoney(high, currency))."
                            + (later.map { " 8 in 10 futures are there by ~" + $0.formatted(.dateTime.month(.wide).year()) + "." } ?? ""))
                }
            }
        } else if let past, past.count < GoalForecast.monthsNeeded, goal.monthly > 0 {
            Caption("Odds need \(GoalForecast.monthsNeeded) whole months with income and spending on record. You have \(past.count).").accessibilityIdentifier("goal-odds")
        }
    }

    private func knob(_ proxy: ChartProxy, finish: Int?, span: Int) -> some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame, let x = proxy.position(forX: finish ?? span), let y = proxy.position(forY: amountValue(goal.target)) {
                let plot = geometry[anchor]
                ChartKnob(active: draft != nil)
                    .position(x: plot.minX + x, y: plot.minY + y)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("goal")).onChanged { drag in
                        guard let month: Double = proxy.value(atX: min(max(drag.location.x, plot.minX), plot.maxX) - plot.minX), month.isFinite else { return }
                        held = span
                        draft = max(1, Int(month.rounded()))
                    }.onEnded { _ in
                        if let draft, draft != plan.months, let monthly = amount(draft), monthly != goal.monthly, save(monthly) { return }
                        draft = nil; held = nil
                    })
                    .pointerStyle(.columnResize)
            }
        }.coordinateSpace(.named("goal"))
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
            TextField("Amount (\(goal.currency))", text: $value).accessibilityLabel("Amount (\(goal.currency))").accessibilityIdentifier("goal-contribution-value")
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
                }.buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).accessibilityIdentifier("goal-contribution-save").disabled((parsedMoney(value, currency: goal.currency) ?? 0) <= 0)
            }
        }.padding(Space.x6).frame(width: 370).background(Color.canvas)
    }
}
