import Charts
import FinanceCore
import SwiftUI

/// Whether a budget carries over, since when, and what each month since then passed on.
struct BudgetRolloverRow: View {
    let state: AppState
    let standing: BudgetStanding
    /// Months it can start from, newest first.
    let starts: [Date]

    private var rollover: BudgetRollover? { state.budgetBook[standing.id] }
    private var currency: String { state.currency }
    private func name(_ month: Date) -> String { month.formatted(.dateTime.month(.wide).year()) }

    var body: some View {
        let start = rollover?.start.flatMap { $0.start() }
        VStack(alignment: .leading, spacing: Space.x3) {
            Rule()
            HStack(spacing: Space.x3) {
                Toggle("Carry over", isOn: Binding(get: { start != nil }, set: { on in state.setRollover(standing.budget, from: on ? starts.first : nil) }))
                    .toggleStyle(.switch).controlSize(.small).font(.role(.bodyStrong)).accessibilityIdentifier("budget-rollover")
                    .disabled(starts.isEmpty)
                InfoSign("What a month leaves, or overspends, goes into the next one. It is worked out from your records each time, so a corrected purchase flows through. A month your records don’t cover whole changes nothing. A limit you change applies from this month on; earlier months keep theirs.", about: "carrying over")
                Spacer(minLength: 0)
                if let start {
                    Menu("Since " + name(start)) {
                        ForEach(starts, id: \.self) { month in Button(name(month)) { state.setRollover(standing.budget, from: month) } }
                    }.fixedSize().accessibilityIdentifier("budget-rollover-start")
                }
            }
            if let start {
                if standing.trail.isEmpty {
                    let next = Calendar.current.date(byAdding: .month, value: 1, to: start) ?? start
                    if Calendar.current.isDate(start, equalTo: state.selectionDate, toGranularity: .month) {
                        Caption("What \(start.formatted(.dateTime.month(.wide))) leaves goes into \(next.formatted(.dateTime.month(.wide))).")
                    }
                } else {
                    CarryChart(trail: standing.trail, currency: currency)
                    PlanningDatum(label: "Monthly limit", value: planningAmount(standing.limit, currency))
                    PlanningDatum(label: "Carried in", value: signedMoney(standing.carried, currency))
                    PlanningDatum(label: "To spend in " + state.selectionDate.formatted(.dateTime.month(.wide)), value: planningAmount(standing.room, currency))
                        .accessibilityIdentifier("budget-room")
                    let missing = standing.trail.filter { !$0.covered }
                    if !missing.isEmpty {
                        Caption("No whole record of " + ListFormatter.localizedString(byJoining: missing.map { $0.month.formatted(.dateTime.month(.abbreviated).year()) }) + ", so nothing is counted for it.")
                    }
                }
            }
        }
    }
}

/// What each month left for the next, above the line, or took from it, below. The columns add up to what was carried in.
private struct CarryChart: View {
    let trail: [CarriedMonth]
    let currency: String

    private struct Column: Identifiable { let id: Int; let label: String, title: String, amount: Decimal, covered: Bool }

    /// The last eleven months one by one, and everything before them together, so the columns always add up.
    private var columns: [Column] {
        let recent = trail.suffix(trail.count > 12 ? 11 : 12), earlier = trail.dropLast(recent.count)
        let together = earlier.isEmpty ? [] : [Column(id: 0, label: "Before", title: "Before " + (recent.first?.month.formatted(.dateTime.month(.wide).year()) ?? ""),
                                                      amount: earlier.reduce(0) { $0 + $1.left }, covered: true)]
        return together + recent.enumerated().map {
            Column(id: $0.offset + 1, label: $0.element.month.formatted(.dateTime.month(.abbreviated)), title: $0.element.month.formatted(.dateTime.month(.wide).year()),
                   amount: $0.element.left, covered: $0.element.covered)
        }
    }

    var body: some View {
        let columns = columns, few = columns.count <= 6
        VStack(alignment: .leading, spacing: Space.x2) {
            Chart(columns) { column in
                BarMark(x: .value("Month", column.id), y: .value("Carried", amountValue(column.amount)), width: .fixed(few ? 34 : 18))
                    .foregroundStyle(column.amount < 0 ? Color.attention : Color.gain).cornerRadius(Radius.inner)
                    .annotation(position: column.amount < 0 ? .bottom : .top, spacing: Space.half) {
                        if few || !column.covered { Text(column.covered ? signedMoney(column.amount, currency) : "–").font(.role(.caption)).foregroundStyle(Color.textSecondary) }
                    }
                RuleMark(y: .value("Nothing", 0)).foregroundStyle(Color.ruleStrong).lineStyle(.init(lineWidth: 1))
            }
            .chartXScale(domain: Double(columns.first?.id ?? 0) - 0.6...Double(columns.last?.id ?? 1) + 0.6)
            .chartXAxis {
                AxisMarks(values: columns.map(\.id)) { value in
                    AxisValueLabel(anchor: .top, horizontalSpacing: 0) {
                        if let id = value.as(Int.self), let column = columns.first(where: { $0.id == id }) { Text(column.label).foregroundStyle(Color.textSecondary) }
                    }
                }
            }
            .chartYAxis(.hidden)
            .chartPlotStyle { $0.risesIn(columns: columns.count) }
            .chartReadout(columns.map { ChartStop(x: $0.id, title: $0.title, lines: [.init(name: $0.amount < 0 ? "Overspent" : "Left over",
                value: $0.covered ? money(abs($0.amount), currency, cents: true) : "Not on record", color: $0.amount < 0 ? .attention : .gain, y: amountValue($0.amount))]) })
            .motion(.value, value: trail)
            .frame(height: 112).accessibilityHidden(true)
            HStack(spacing: Space.x4) {
                ChartKey("Left over") { Image(systemName: "arrowtriangle.up.fill").imageScale(.small).foregroundStyle(Color.gain) }
                ChartKey("Overspent") { Image(systemName: "arrowtriangle.down.fill").imageScale(.small).foregroundStyle(Color.attention) }
            }.accessibilityHidden(true)
        }
        // VoiceOver reads the months, not the picture.
        .accessibilityRepresentation {
            VStack { ForEach(columns) { column in
                Text(column.title + ", " + (column.covered ? money(abs(column.amount), currency) + (column.amount < 0 ? " overspent" : " left over") : "not on record"))
            } }
        }
        .accessibilityIdentifier("budget-carried")
    }
}
