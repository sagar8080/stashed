import Charts
import FinanceCore
import SwiftUI

/// For small changes around a large balance, compact notation can round every
/// tick to the same label. Pick a shared precision for the entire axis.
struct HistoryMoneyAxis {
    let domain: ClosedRange<Double>
    let ticks: [Double]
    private let currency: String
    private let compact: Bool

    init(values: [Double], currency: String, includeZero: Bool, padding: Double = 0.08) {
        self.currency = currency
        let dataLow = values.min() ?? 0, dataHigh = values.max() ?? 0
        let low = includeZero ? min(0, dataLow) : dataLow
        let high = includeZero ? max(0, dataHigh) : dataHigh
        let unit = pow(10.0, -Double(currencyDigits(currency)))
        let width = high > low ? high - low : max(abs(high) * 0.04, 1)
        let rough = max(unit, width / 4)
        let base = pow(10.0, floor(log10(rough)))
        let step = ([1.0, 2, 5, 10].first { $0 * base >= rough } ?? 10) * base
        let pad = max(unit, width * padding)
        let start = low == high ? low - width / 2 : low - pad
        let end = low == high ? high + width / 2 : high + pad
        domain = start...end
        let first = ceil(start / step)
        let labels = (0..<12).map { (first + Double($0)) * step }.filter { $0 <= end }
        ticks = labels
        compact = Set(labels.map { axisMoney(Decimal($0), currency) }).count == labels.count
    }

    func label(_ value: Double) -> String {
        let amount = CurrencyPrecision.rounded(Decimal(value), currency: currency)
        return compact ? axisMoney(amount, currency) : money(amount, currency)
    }
}

struct HistoryPlot: View {
    let points: [HistoryMonth]
    let metric: HistoryMetric
    let category: String?
    let currency: String
    let analysis: HistoryAnalysis
    let selection: Int
    let select: (Int) -> Void

    private struct Point: Identifiable {
        let id: Int
        let amount: Double?
        let average: Double?
        let segment: Int
        let estimated: Bool
        var x: Double { Double(id) }
    }

    private var series: [Point] {
        var segment = 0
        return points.enumerated().map { index, month in
            let value = metric.amount(month, category: category)
            let average = metric.average(analysis.averages[month.date], category: category)
            if metric == .balance ? value == nil : average == nil { segment += 1 }
            return Point(id: index, amount: value.map(amountValue), average: average.map(amountValue),
                         segment: segment, estimated: month.isEstimated)
        }
    }

    var body: some View {
        let data = series
        let axis = HistoryMoneyAxis(values: data.compactMap(\.amount) + data.compactMap(\.average),
                                    currency: currency, includeZero: metric != .balance)
        let last = max(points.count - 1, 0)
        let ticks = Set((0...4).map { (Double(last * $0) / 4).rounded() }).sorted()
        Chart {
            RectangleMark(xStart: .value("Start", Double(selection) - 0.46), xEnd: .value("End", Double(selection) + 0.46),
                          yStart: .value("Bottom", axis.domain.lowerBound), yEnd: .value("Top", axis.domain.upperBound))
                .foregroundStyle(Color.accentWash)
            if axis.domain.contains(0) {
                RuleMark(y: .value("Zero", 0.0)).foregroundStyle(Color.ruleStrong)
            }
            if metric == .balance {
                balances(data, floor: axis.domain.lowerBound)
            } else {
                bars(data)
            }
            if let selected = data.first(where: { $0.id == selection }), let amount = selected.amount {
                PointMark(x: .value("Month", selected.x), y: .value("Selected", amount))
                    .symbolSize(78).foregroundStyle(Color.canvas)
                PointMark(x: .value("Month", selected.x), y: .value("Selected", amount))
                    .symbol(selected.estimated && metric == .balance ? .diamond : .circle)
                    .symbolSize(42).foregroundStyle(Color.text)
            }
        }
        .chartXScale(domain: -0.55...(Double(last) + 0.55))
        .chartYScale(domain: axis.domain)
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                if let x = value.as(Double.self), points.indices.contains(Int(x)) {
                    AxisValueLabel {
                        Text(points[Int(x)].date.formatted(.dateTime.month(.abbreviated).year(.twoDigits)))
                            .font(.role(.caption))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: axis.ticks) { value in
                AxisGridLine().foregroundStyle(Color.rule)
                if let y = value.as(Double.self) {
                    AxisValueLabel { Text(axis.label(y)).font(.role(.caption)).monospacedDigit() }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                    guard let plot = proxy.plotFrame else { return }
                    let frame = geometry[plot]
                    guard frame.contains(location), let x: Double = proxy.value(atX: location.x - frame.minX) else { return }
                    select(min(last, max(0, Int(x.rounded()))))
                }
            }
        }
        .chartPlotStyle { plot in
            if metric == .balance { plot.wipesIn() } else { plot.risesIn(columns: points.count) }
        }
        .chartReadout(data.compactMap { point -> ChartStop<Double>? in
            guard let amount = metric.amount(points[point.id], category: category) else { return nil }
            let average = metric == .balance ? nil : metric.average(analysis.averages[points[point.id].date], category: category)
            return ChartStop(x: point.x, title: points[point.id].date.formatted(.dateTime.month(.wide).year()), lines: [
                .init(name: metric == .balance && point.estimated ? "Estimated" : metric == .balance ? "Balance" : metric.rawValue, value: money(amount, currency, cents: true),
                      color: metric == .balance ? .accent : barColor(amountValue(amount)), y: metric == .balance ? amountValue(amount) : nil)
            ] + (average.map { [.init(name: "3-month average", value: money($0, currency, cents: true), color: .text, y: amountValue($0))] } ?? []))
        })
        .motion(.value, value: data.map(\.amount))
        .frame(height: 236)
        .accessibilityRepresentation {
            ForEach(points.indices, id: \.self) { index in
                Button(spoken(index)) { select(index) }
                    .accessibilityAddTraits(index == selection ? .isSelected : [])
            }
        }
        .accessibilityIdentifier("history-chart")
    }

    @ChartContentBuilder private func bars(_ data: [Point]) -> some ChartContent {
        ForEach(data) { item in
            if let amount = item.amount {
                if amount == 0 {
                    PointMark(x: .value("Month", item.x), y: .value("Recorded zero", 0.0))
                        .foregroundStyle(Color.dataNeutral).symbolSize(22)
                } else {
                    // The horizontal scale is numeric. A proportional BarMark then
                    // measures a placeholder width instead of one calendar interval.
                    RectangleMark(xStart: .value("Start", item.x - 0.33), xEnd: .value("End", item.x + 0.33),
                                  yStart: .value("Lower", min(0, amount)), yEnd: .value("Upper", max(0, amount)))
                        .foregroundStyle(barColor(amount)).cornerRadius(2)
                }
            }
        }
        ForEach(data) { item in
            if let average = item.average {
                LineMark(x: .value("Month", item.x), y: .value("Three-month average", average),
                         series: .value("Continuous months", item.segment))
                    .foregroundStyle(Color.text).lineStyle(.init(lineWidth: 2))
                PointMark(x: .value("Month", item.x), y: .value("Three-month average", average))
                    .symbol(.diamond).symbolSize(item.id == selection ? 46 : 14).foregroundStyle(Color.text)
            }
        }
    }

    private func barColor(_ amount: Double) -> Color {
        if metric == .cash { return amount < 0 ? .loss : .gain }
        return category.map { Color.category($0) } ?? .accent
    }

    @ChartContentBuilder private func balances(_ data: [Point], floor: Double) -> some ChartContent {
        ForEach(data) { item in
            if let amount = item.amount {
                AreaMark(x: .value("Month", item.x), yStart: .value("Floor", floor),
                         yEnd: .value("Balance", amount), series: .value("Interval", item.segment))
                    .foregroundStyle(Color.accent.opacity(0.12))
            }
        }
        // Each segment that touches an estimate is dashed. Never connect a missing month.
        ForEach(data) { item in
            if let amount = item.amount {
                if item.id > 0, let previous = data[item.id - 1].amount {
                    let dashed = item.estimated || data[item.id - 1].estimated
                    LineMark(x: .value("Month", item.x - 1), y: .value("Balance", previous), series: .value("Pair", item.id))
                        .lineStyle(.init(lineWidth: 2, dash: dashed ? [5, 3] : [])).foregroundStyle(Color.accent)
                    LineMark(x: .value("Month", item.x), y: .value("Balance", amount), series: .value("Pair", item.id))
                        .lineStyle(.init(lineWidth: 2, dash: dashed ? [5, 3] : [])).foregroundStyle(Color.accent)
                }
                PointMark(x: .value("Month", item.x), y: .value("Balance", amount))
                    .symbol(item.estimated ? .diamond : .circle)
                    .symbolSize(item.estimated ? 26 : 32).foregroundStyle(Color.accent)
            }
        }
    }

    private func spoken(_ index: Int) -> String {
        let month = points[index]
        let date = month.date.formatted(.dateTime.month(.wide).year())
        guard let value = metric.amount(month, category: category) else { return date + ", no value" }
        let estimate = month.isEstimated && metric == .balance ? ", estimated " : ", "
        let average = metric.average(analysis.averages[month.date], category: category)
        return date + estimate + money(value, currency) + (average.map { ", three-month average " + money($0, currency) } ?? "")
    }
}
