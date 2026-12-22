import Charts
import FinanceCore
import SwiftUI

/// Net worth on Home: the latest total, how far it moved, and its history with gaps left as gaps.
struct HomeWorth: View {
    let history: [HistoryMonth]
    let currency: String
    let open: () -> Void
    @State private var range = 3

    var body: some View {
        let shown = Array(history.suffix([3, 6, 12, history.count][range]))
        // Split the line at missing months.
        let runs = shown.reduce(into: [Int]()) { runs, month in runs.append((runs.last ?? 0) + (month.displayBalance == nil ? 1 : 0)) }
        let known = shown.filter { $0.displayBalance != nil }
        let latest = history.last?.displayBalance
        let totals = known.compactMap { $0.displayBalance.map(amountValue) }
        let low = totals.min() ?? 0, high = totals.max() ?? 1, room = max((high - low) * 0.2, abs(high) * 0.02, 1), base = low - room
        VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("Net worth") {
                HStack(spacing: Space.x3) {
                    if history.count > 3 {
                        PulseTabs(labels: ["3M", "6M", "1Y", "All"], value: $range, identifier: { "home-worth-\($0)" })
                    }
                    Button("Accounts", action: open).buttonStyle(TextLink()).accessibilityIdentifier("home-worth-open")
                }
            }
            Figure(label: history.last?.isEstimated == true ? "Estimated" : "Latest balances", value: latest.map { money($0, currency, cents: true) } ?? "—",
                   change: change(known), identifier: "today-worth")
            if latest == nil { CoverageNote("A current total needs a balance for every account in \(currency).", incomplete: true) }
            if known.count > 1 {
                Chart {
                    ForEach(shown.indices, id: \.self) { index in
                        if let amount = shown[index].displayBalance {
                            AreaMark(x: .value("Month", shown[index].date), yStart: .value("Base", base), yEnd: .value("Balance", amountValue(amount)), series: .value("Run", runs[index]))
                                .foregroundStyle(Color.accent.fade).accessibilityHidden(true)
                            LineMark(x: .value("Month", shown[index].date), y: .value("Balance", amountValue(amount)), series: .value("Run", runs[index]))
                                .foregroundStyle(Color.accent).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round)).accessibilityHidden(true)
                            PointMark(x: .value("Month", shown[index].date), y: .value("Balance", amountValue(amount)))
                                .symbol(shown[index].isEstimated ? .diamond : .circle).symbolSize(index == shown.count - 1 ? 60 : 20)
                                .foregroundStyle(shown[index].isEstimated ? Color.dataNeutral : Color.accent)
                                .accessibilityLabel(shown[index].date.formatted(.dateTime.month(.wide).year()))
                                .accessibilityValue((shown[index].isEstimated ? "Estimated " : "") + money(amount, currency, cents: true))
                        }
                    }
                }.chartYScale(domain: base...(high + room)).chartPlotStyle { $0.wipesIn() }
                    .chartReadout(shown.compactMap { month in
                        month.displayBalance.map { ChartStop(x: month.date, title: month.date.formatted(.dateTime.month(.wide).year()),
                            lines: [.init(name: month.isEstimated ? "Estimated" : "Net worth", value: money($0, currency, cents: true), color: .accent, y: amountValue($0))]) }
                    })
                    .frame(height: 190)
                    .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Color.textSecondary) } }
                    .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { tick in
                        AxisGridLine().foregroundStyle(Color.rule)
                        if let value = tick.as(Double.self) { AxisValueLabel { Text(axisMoney(Decimal(value), currency)).foregroundStyle(Color.textSecondary) } }
                    } }
                if known.contains(where: \.isEstimated) { Caption("Diamonds are estimates") }
            } else {
                Caption("The trend appears after another monthly balance.")
            }
        }
    }

    private func change(_ known: [HistoryMonth]) -> Change? {
        guard known.count > 1, let first = known.first, let start = first.displayBalance, let last = history.last?.displayBalance else { return nil }
        return Change(amount: last - start, fraction: start > 0 ? (last - start) / start : nil,
                      period: (first.isEstimated ? "since an estimate for " : "since ") + first.date.formatted(.dateTime.month(.abbreviated).year()), currency: currency)
    }
}
