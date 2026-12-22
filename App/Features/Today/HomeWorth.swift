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
        VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("Net worth") {
                HStack(spacing: Space.x3) {
                    if history.count > 3 {
                        PulseTabs(labels: ["3M", "6M", "1Y", "All"], value: $range, identifier: { "home-worth-\($0)" })
                    }
                    Button("Accounts", action: open).buttonStyle(.link).accessibilityIdentifier("home-worth-open")
                }
            }
            Figure(label: history.last?.isEstimated == true ? "Estimated" : "Latest balances", value: latest.map { money($0, currency, cents: true) } ?? "—",
                   change: change(known), identifier: "today-worth")
            if latest == nil { CoverageNote("A current total needs a balance for every account in \(currency).", incomplete: true) }
            if known.count > 1 {
                Chart {
                    ForEach(shown.indices, id: \.self) { index in
                        if let amount = shown[index].displayBalance {
                            LineMark(x: .value("Month", shown[index].date), y: .value("Balance", amountValue(amount)), series: .value("Run", runs[index]))
                                .foregroundStyle(Color.accent).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            PointMark(x: .value("Month", shown[index].date), y: .value("Balance", amountValue(amount)))
                                .symbol(shown[index].isEstimated ? .diamond : .circle).symbolSize(index == shown.count - 1 ? 60 : 20)
                                .foregroundStyle(shown[index].isEstimated ? Color.dataNeutral : Color.accent)
                                .accessibilityLabel(shown[index].date.formatted(.dateTime.month(.wide).year()))
                                .accessibilityValue((shown[index].isEstimated ? "Estimated " : "") + money(amount, currency, cents: true))
                        }
                    }
                }.chartYScale(domain: .automatic(includesZero: false)).frame(height: 160)
                if known.contains(where: \.isEstimated) { Caption("Diamonds are estimates from a reported balance and posted transactions.") }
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
