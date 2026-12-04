import SwiftUI
import Charts
import FinanceCore

struct HistoryPlot: View {
    let points: [HistoryMonth]
    let metric: HistoryMetric
    let category: String?
    let currency: String
    let selection: Int
    let peak: Int?
    let select: (Int) -> Void

    private struct PlotPoint: Identifiable {
        let id: Int, segment: Int, amount: Double
        let income: Double?, spending: Double?
    }

    private var series: [PlotPoint] {
        var segment = 0
        return points.enumerated().compactMap { index, point in
            guard let amount = metric.amount(point, category: category) else { segment += 1; return nil }
            return PlotPoint(id: index, segment: segment, amount: amountValue(amount),
                             income: point.income.map(amountValue), spending: point.spending.map(amountValue))
        }
    }

    var body: some View {
        let data = series
        let ticks = [0, points.count / 4, points.count / 2, points.count * 3 / 4, points.count - 1]
        return Chart {
            RuleMark(x: .value("Selected month", Double(selection)))
                .foregroundStyle(Color.ruleStrong).lineStyle(.init(lineWidth: Metrics.hairline, dash: [3, 4]))
            if !data.isEmpty {
                RuleMark(y: .value("Zero", 0)).foregroundStyle(Color.rule)
            }
            if metric == .cash {
                cashBands(data)
            }
            ForEach(data) { item in
                let x = Double(item.id)
                if metric == .cash, let income = item.income, let spending = item.spending {
                    // Income is money in, so it is green, solid, with round points. Spending is the
                    // accent, dashed, with diamonds: line style and point shape tell them apart
                    // without colour.
                    LineMark(x: .value("Month", x), y: .value("Income", income), series: .value("Series", "income-\(item.segment)"))
                        .lineStyle(.init(lineWidth: 2.2)).foregroundStyle(Color.gain)
                    LineMark(x: .value("Month", x), y: .value("Spending", spending), series: .value("Series", "spending-\(item.segment)"))
                        .lineStyle(.init(lineWidth: 1.9, dash: [5, 2])).foregroundStyle(Color.accent)
                    PointMark(x: .value("Month", x), y: .value("Income", income))
                        .symbol(.circle).symbolSize(item.id == selection ? 50 : 12).foregroundStyle(Color.gain)
                    PointMark(x: .value("Month", x), y: .value("Spending", spending))
                        .symbol(.diamond).symbolSize(item.id == selection || item.id == peak ? 43 : 11).foregroundStyle(Color.accent)
                } else if metric == .balance {
                    LineMark(x: .value("Month", x), y: .value("Reported balance", item.amount), series: .value("Reporting period", item.segment))
                        .lineStyle(.init(lineWidth: 2)).foregroundStyle(Color.accent)
                    PointMark(x: .value("Month", x), y: .value("Reported balance", item.amount))
                        .symbolSize(item.id == selection ? 46 : 13).foregroundStyle(Color.accent)
                } else if item.amount == 0 {
                    PointMark(x: .value("Month", x), y: .value("Recorded zero", 0))
                        .symbolSize(item.id == selection ? 35 : 14).foregroundStyle(Color.dataNeutral)
                } else {
                    // A chosen category's bars wear its colour; all spending wears the accent.
                    BarMark(x: .value("Month", x), yStart: .value("Zero", 0), yEnd: .value(metric.rawValue, item.amount), width: .ratio(0.67))
                        .foregroundStyle((category.map { Color.category($0) } ?? Color.accent).opacity(item.id == selection ? 1 : 0.6))
                }
            }
        }
        .chartXScale(domain: -0.55...(Double(points.count - 1) + 0.55))
        .chartYScale(domain: domain(data))
        .chartXAxis {
            AxisMarks(values: ticks.map(Double.init)) { value in
                if let position = value.as(Double.self), points.indices.contains(Int(position)) {
                    AxisValueLabel { Text(points[Int(position)].date.formatted(.dateTime.month(.abbreviated).year(.twoDigits))).font(.role(.caption)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Color.rule)
                AxisValueLabel { if let n = value.as(Double.self) { Text(n.formatted(.number.notation(.compactName))).font(.role(.caption)) } }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                    guard let plot = proxy.plotFrame else { return }
                    let frame = geometry[plot]
                    guard frame.contains(location),
                          let x: Double = proxy.value(atX: location.x - frame.minX) else { return }
                    select(min(points.count - 1, max(0, Int(x.rounded()))))
                }
            }
        }
        .frame(height: 205)
        .overlay {
            if data.isEmpty {
                Text(metric == .balance ? "No month has a report for every selected account." : "No posted transactions in this range.")
                    .font(.role(.body)).foregroundStyle(Color.textSecondary).padding(Space.x2).background(Color.canvas)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.rawValue + " by month in " + currency)
        .accessibilityValue(spokenSelection)
        .accessibilityAdjustableAction { direction in
            if direction == .increment { select(min(points.count - 1, selection + 1)) }
            if direction == .decrement { select(max(0, selection - 1)) }
        }
        .accessibilityIdentifier("history-chart")
    }

    private var spokenSelection: String {
        let month = points[selection]
        let title = month.date.formatted(.dateTime.month(.wide).year())
        if metric == .cash, let income = month.income, let spending = month.spending {
            return "\(title), income \(money(income, currency)), spending \(money(spending, currency))."
        }
        return title + ", " + (metric.amount(month, category: category).map { money($0, currency) } ?? "No recorded value")
    }

    // Each pair is shaded separately. Split at the exact intersection when the two
    // lines cross so the pale green and violet areas always follow the observed sign.
    private struct Band: Identifiable {
        let id: Int
        let x0: Double, low0: Double, high0: Double
        let x1: Double, low1: Double, high1: Double
        let surplus: Bool
    }

    private func bands(_ data: [PlotPoint]) -> [Band] {
        var result: [Band] = []
        for (a, b) in zip(data, data.dropFirst()) where a.id + 1 == b.id {
            guard let i0 = a.income, let s0 = a.spending, let i1 = b.income, let s1 = b.spending else { continue }
            let x0 = Double(a.id), x1 = Double(b.id)
            let d0 = i0 - s0, d1 = i1 - s1
            if (d0 < 0 && d1 > 0) || (d0 > 0 && d1 < 0) {
                let t = d0 / (d0 - d1), at = i0 + (i1 - i0) * t
                result.append(Band(id: a.id * 2, x0: x0, low0: min(i0, s0), high0: max(i0, s0),
                                   x1: x0 + t, low1: at, high1: at, surplus: d0 > 0))
                result.append(Band(id: a.id * 2 + 1, x0: x0 + t, low0: at, high0: at,
                                   x1: x1, low1: min(i1, s1), high1: max(i1, s1), surplus: d1 > 0))
            } else {
                result.append(Band(id: a.id * 2, x0: x0, low0: min(i0, s0), high0: max(i0, s0),
                                   x1: x1, low1: min(i1, s1), high1: max(i1, s1), surplus: d0 > 0 || d1 > 0))
            }
        }
        return result
    }

    @ChartContentBuilder
    private func cashBands(_ data: [PlotPoint]) -> some ChartContent {
        ForEach(bands(data)) { band in
            AreaMark(x: .value("Month", band.x0), yStart: .value("Lower", band.low0), yEnd: .value("Upper", band.high0),
                     series: .value("Interval", band.id))
                .foregroundStyle(band.surplus ? Color.gainWash : Color.lossWash)
            AreaMark(x: .value("Month", band.x1), yStart: .value("Lower", band.low1), yEnd: .value("Upper", band.high1),
                     series: .value("Interval", band.id))
                .foregroundStyle(band.surplus ? Color.gainWash : Color.lossWash)
        }
    }

    private func domain(_ data: [PlotPoint]) -> ClosedRange<Double> {
        let values = metric == .cash ? data.flatMap { [$0.income, $0.spending].compactMap { $0 } } : data.map(\.amount)
        guard let lowest = values.min(), let highest = values.max() else { return -1...1 }
        if metric == .balance {
            let pad = max((highest - lowest) * 0.12, max(abs(highest), 1) * 0.025)
            return (lowest - pad)...(highest + pad)
        }
        let pad = max((max(0, highest) - min(0, lowest)) * 0.08, 0.01)
        return (min(lowest, 0) - pad)...(max(highest, 0) + pad)
    }
}
