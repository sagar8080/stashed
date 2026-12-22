import Charts
import FinanceCore
import SwiftUI

/// The two high-level questions before inspecting the detailed flow.
struct OverviewHighlights: View {
    let trend: [HistoryMonth]
    let flow: MonthlyCashFlow
    let wide: Bool
    let openMonth: (Date) -> Void
    let inspect: (CashFlowBranch) -> Void
    let openWorth: () -> Void
    @State private var balance = false

    var body: some View {
        let months = Array(trend.suffix(12))
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: Space.x4))
                          : AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x4))
        layout {
            if months.contains(where: { $0.hasCashActivity || $0.displayBalance != nil }) {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        HStack {
                            Text("Monthly trends").font(.role(.heading))
                            if months.count > 1, let start = months.first?.date, let end = months.last?.date {
                                Caption(start.formatted(.dateTime.month(.abbreviated).year(.twoDigits)) + " – " +
                                        end.formatted(.dateTime.month(.abbreviated).year(.twoDigits)))
                                    .lineLimit(1).layoutPriority(-1)
                            }
                            Spacer(minLength: Space.x2)
                            Picker("Trend", selection: $balance) {
                                Text("Cash flow").tag(false)
                                Text("Balances").tag(true)
                            }.pickerStyle(.segmented).labelsHidden().fixedSize()
                            .accessibilityIdentifier("overview-trend-mode")
                        }
                        let values = months.compactMap(\.displayBalance)
                        if balance && values.count < 2 {
                            VStack(alignment: .leading, spacing: Space.x2) {
                                Caption("Latest balance across all accounts")
                                if let value = values.last { Text(money(value, flow.currency)).font(.role(.figure)) }
                                Button("View assets and debts", action: openWorth).buttonStyle(TextLink())
                            }.frame(maxWidth: .infinity, minHeight: 200, alignment: .leading)
                        } else if !balance && !months.contains(where: \.hasCashActivity) {
                            Caption("No posted income or spending in this period.").frame(minHeight: 200)
                        } else {
                            MonthTrend(values: months, currency: flow.currency, balance: balance, open: openMonth)
                        }
                    }.pulseCard()
            }
            if !flow.categories.isEmpty {
                SpendingMix(flow: flow, inspect: inspect).pulseCard()
            }
        }
    }
}

private struct MonthTrend: View {
    let values: [HistoryMonth]
    let currency: String
    let balance: Bool
    let open: (Date) -> Void

    var body: some View {
        let amounts = values.flatMap { item -> [Double] in
            let figures = balance ? [item.displayBalance] : [item.income, item.spending]
            return figures.compactMap { $0.map(amountValue) }
        }
        let axis = HistoryMoneyAxis(values: amounts, currency: currency, includeZero: !balance)
        let indices = Array(values.indices)
        let segments = indices.map { index in
            values.prefix(index).count { $0.displayBalance == nil }
        }
        let ticks = indices.filter { (values.count - 1 - $0) % (values.count > 8 ? 2 : 1) == 0 }
        HStack(spacing: Space.x4) {
            if balance {
                key("Reported", tint: .accent, icon: "circle.fill")
                if values.contains(where: \.isEstimated) { key("Estimated", tint: .accent, icon: "diamond.fill") }
            } else {
                key("Income", tint: .gain, icon: "square.fill")
                key("Spending", tint: .accent, icon: "square.fill")
            }
            Spacer(minLength: Space.x1)
            Menu("Month") {
                ForEach(values.reversed()) { item in
                    Button(item.date.formatted(.dateTime.month(.wide).year())) { open(item.date) }
                }
            }.fixedSize().controlSize(.small).accessibilityLabel("Explore a month")
        }
        Chart {
            ForEach(indices, id: \.self) { index in
                let point = values[index]
                let month = point.date.formatted(.dateTime.month(.wide).year())
                if balance, let total = point.displayBalance {
                    AreaMark(x: .value("Month", index), yStart: .value("Base", axis.domain.lowerBound),
                             yEnd: .value("Balance", amountValue(total)), series: .value("Segment", segments[index]))
                        .foregroundStyle(Color.accent.fade).accessibilityHidden(true)
                    LineMark(x: .value("Month", index), y: .value("Balance", amountValue(total)),
                             series: .value("Segment", segments[index]))
                        .foregroundStyle(Color.accent).lineStyle(.init(lineWidth: 2.5, lineCap: .round, lineJoin: .round)).accessibilityHidden(true)
                    PointMark(x: .value("Month", index), y: .value("Balance", amountValue(total)))
                        .symbol(point.isEstimated ? .diamond : .circle)
                        .foregroundStyle(Color.accent).symbolSize(32)
                        .accessibilityLabel(month + (point.isEstimated ? ", estimated" : ", reported"))
                        .accessibilityValue(money(total, currency))
                } else if !balance, let spending = point.spending {
                    if let income = point.income { RectangleMark(xStart: .value("Start", Double(index) - 0.35), xEnd: .value("End", Double(index) - 0.03),
                                  yStart: .value("Lower", min(0, amountValue(income))),
                                  yEnd: .value("Upper", max(0, amountValue(income))))
                        .foregroundStyle(Color.gain).cornerRadius(4)
                        .accessibilityLabel("Income, " + month).accessibilityValue(money(income, currency)) }
                    RectangleMark(xStart: .value("Start", Double(index) + 0.03), xEnd: .value("End", Double(index) + 0.35),
                                  yStart: .value("Lower", min(0, amountValue(spending))),
                                  yEnd: .value("Upper", max(0, amountValue(spending))))
                        .foregroundStyle(Color.accent).cornerRadius(4)
                        .accessibilityLabel("Spending, " + month).accessibilityValue(money(spending, currency))
                }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { plot in
            if balance { plot.wipesIn() } else { plot.risesIn(columns: values.count) }
        }
        .chartReadout(indices.compactMap { index -> ChartStop<Double>? in
            let point = values[index], title = point.date.formatted(.dateTime.month(.wide).year())
            if balance {
                return point.displayBalance.map { ChartStop(x: Double(index), title: title, lines: [
                    .init(name: point.isEstimated ? "Estimated" : "Net worth", value: money($0, currency, cents: true), color: .accent, y: amountValue($0))]) }
            }
            return point.spending.map { spending in
                ChartStop(x: Double(index), title: title, lines: (point.income.map { [.init(name: "Income", value: money($0, currency, cents: true), color: .gain)] } ?? [])
                    + [.init(name: "Spending", value: money(spending, currency, cents: true), color: .accent)])
            }
        })
        .motion(.value, value: amounts)
        .chartXScale(domain: -0.5...(Double(values.count) - 0.5))
        .chartYScale(domain: axis.domain)
        .chartXAxis {
            AxisMarks(values: ticks) { mark in
                if let index = mark.as(Int.self), values.indices.contains(index) {
                    AxisValueLabel { Text(values[index].date.formatted(.dateTime.month(.abbreviated))) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: axis.ticks) { mark in
                AxisGridLine().foregroundStyle(Color.rule)
                if let value = mark.as(Double.self) { AxisValueLabel { Text(axis.label(value)) } }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                    guard let plot = proxy.plotFrame, geometry[plot].contains(location),
                          let x: Double = proxy.value(atX: location.x - geometry[plot].minX) else { return }
                    let index = Int(x.rounded())
                    guard values.indices.contains(index) else { return }
                    open(values[index].date)
                }
            }
        }
        .frame(height: 220)
        .accessibilityIdentifier("overview-monthly-chart")
    }

    private func key(_ name: String, tint: Color, icon: String) -> some View {
        HStack(spacing: Space.x1) {
            Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
            Text(name).foregroundStyle(Color.textSecondary)
        }.font(.role(.caption))
    }
}

private struct SpendingMix: View {
    let flow: MonthlyCashFlow
    let inspect: (CashFlowBranch) -> Void
    @State private var pie = false

    private struct Slice: Identifiable {
        let id: CashFlowBranch
        let name: String
        let amount: Decimal
        let tint: Color
    }

    private var slices: [Slice] {
        let groups = flow.categories
        let count = groups.count > 6 ? 5 : groups.count
        var result = groups.prefix(count).map {
            Slice(id: .category($0.category), name: $0.category, amount: $0.amount, tint: .category($0.category))
        }
        if count < groups.count {
            result.append(Slice(id: .remainder(after: count), name: "\(groups.count - count) more",
                                amount: groups.dropFirst(count).reduce(0) { $0 + $1.amount }, tint: .dataNeutral))
        }
        return result
    }

    var body: some View {
        let parts = slices
        let percentages = Shares.wholePercents(parts.map(\.amount))
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                Text("Spending mix").font(.role(.heading))
                Spacer(minLength: Space.x2)
                Picker("Composition chart", selection: $pie) {
                    Image(systemName: "circle.dashed.inset.filled").accessibilityLabel("Donut").tag(false)
                    Image(systemName: "chart.pie.fill").accessibilityLabel("Pie").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityIdentifier("overview-composition-mode")
            }
            HStack(spacing: Space.x4) {
                Chart(parts) { part in
                    SectorMark(angle: .value("Spent", amountValue(part.amount)), innerRadius: .ratio(pie ? 0 : 0.74),
                               angularInset: parts.count > 1 ? 1.5 : 0)
                        .cornerRadius(4).foregroundStyle(part.tint)
                }
                .chartLegend(.hidden).sweepsIn().motion(.disclosure, value: pie)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Color.clear.contentShape(Rectangle()).onTapGesture { location in
                            guard let plot = proxy.plotFrame else { return }
                            let frame = geometry[plot]
                            let x = location.x - frame.midX, y = location.y - frame.midY
                            let radius = min(frame.width, frame.height) / 2
                            let distance = hypot(x, y)
                            guard distance <= radius, pie || distance >= radius * 0.74 else { return }
                            let turn = atan2(x, -y) / (2 * Double.pi)
                            let target = (turn < 0 ? 1 + turn : turn) * amountValue(flow.spent)
                            var total = 0.0
                            for part in parts {
                                total += amountValue(part.amount)
                                if target <= total { inspect(part.id); break }
                            }
                        }
                    }
                }
                .overlay {
                    if !pie {
                        VStack(spacing: Space.x1) {
                            Caption("Spent")
                            Text(money(flow.spent, flow.currency)).font(.role(.amountStrong))
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }.frame(maxWidth: 100).allowsHitTesting(false)
                    }
                }
                .frame(minWidth: 118, idealWidth: 170, maxWidth: 186, maxHeight: 186)
                .aspectRatio(1, contentMode: .fit)
                .accessibilityHidden(true)
                VStack(spacing: Space.x1) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                        Button { inspect(part.id) } label: {
                            HStack(spacing: Space.x2) {
                                Circle().fill(part.tint).frame(width: 9, height: 9)
                                Text(part.name).lineLimit(1)
                                Spacer(minLength: Space.x1)
                                Text(money(part.amount, flow.currency)).font(.role(.amountStrong)).monospacedDigit()
                                Text(percentages[index] == 0 ? "<1%" : "\(percentages[index])%").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                                    .frame(width: 36, alignment: .trailing)
                            }.frame(minHeight: Metrics.minimumTarget).contentShape(Rectangle())
                        }.buttonStyle(.row).help("See transactions for " + part.name)
                    }
                }.font(.role(.body)).frame(maxWidth: .infinity)
            }.frame(minHeight: 200)
            if flow.refunds > 0 { Caption(money(flow.refunds, flow.currency) + " in refunds beyond purchases, counted separately") }
            else if pie { Caption(money(flow.spent, flow.currency) + " spent") }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
