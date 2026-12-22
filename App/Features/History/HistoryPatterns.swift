import Charts
import FinanceCore
import SwiftUI

/// A single reported month has a composition, but no trend. A signed bar per
/// account preserves the contribution of cards, loans and overdrawn accounts.
struct HistorySnapshot: View {
    let month: HistoryMonth
    let balances: [AccountBalance]
    let estimated: Set<String>
    let names: [String: String]
    let currency: String
    let open: (String) -> Void
    @State private var expanded = false

    var body: some View {
        let rows = balances.sorted { lhs, rhs in
            abs(lhs.amount) == abs(rhs.amount) ? lhs.accountID < rhs.accountID : abs(lhs.amount) > abs(rhs.amount)
        }
        let missing = names.keys.filter { id in !balances.contains { $0.accountID == id } }.compactMap { names[$0] }.sorted()
        let left = min(0, rows.map(\.amount).min() ?? 0)
        let right = max(0, rows.map(\.amount).max() ?? 0)
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                Text(month.date.formatted(.dateTime.month(.wide).year())).font(.role(.heading))
                Spacer()
                Caption(month.accountCount == 1
                        ? (month.balanceAccountCount == 1 ? "Reported" : (estimated.isEmpty ? "Missing report" : "Estimated"))
                        : "\(month.balanceAccountCount) of \(month.accountCount) accounts reported")
            }
            ForEach(rows.prefix(expanded ? rows.count : 5), id: \.accountID) { item in
                let inferred = estimated.contains(item.accountID)
                let amount = (inferred ? "~" : "") + money(item.amount, currency, cents: true)
                Button { open(item.accountID) } label: {
                    VStack(alignment: .leading, spacing: Space.x2) {
                        HStack(spacing: Space.x2) {
                            Text(names[item.accountID] ?? "Account").font(.role(.bodyStrong)).lineLimit(1)
                            Caption((inferred ? "Estimated " : "") + item.date.formatted(.dateTime.month(.abbreviated).day()))
                            Spacer(minLength: 0)
                            Text(amount).font(.role(.amountStrong)).fixedSize()
                            RowDisclosure()
                        }
                        GeometryReader { geometry in
                            let scale = right > left ? geometry.size.width / CGFloat(amountValue(right - left)) : 0
                            let zero = CGFloat(amountValue(-left)) * scale
                            let length = CGFloat(amountValue(abs(item.amount))) * scale
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.well)
                                Capsule().fill(item.amount < 0 ? Color.dataNeutral : Color.accent)
                                    .frame(width: length).offset(x: item.amount < 0 ? zero - length : zero)
                                Rectangle().fill(Color.ruleStrong).frame(width: Metrics.hairline).offset(x: zero)
                            }
                        }.frame(height: Space.x2).accessibilityHidden(true)
                    }
                    .padding(.vertical, Space.x1).contentShape(Rectangle())
                }.buttonStyle(.row).accessibilityHint("Open this account’s entries in the selected month")
            }
            if rows.count > 5 {
                Button(expanded ? "Show fewer" : "Show all \(rows.count) accounts") { expanded.toggle() }
                    .buttonStyle(.pressable).foregroundStyle(Color.accent)
            }
            if !missing.isEmpty {
                Caption("Missing balances for " + missing.formatted(.list(type: .and)) + ".")
            }
            if !estimated.isEmpty {
                PulseNote("Some balances are estimated", info: "Estimated month-end balances work back from bank reports using posted transactions.")
            }
        }.accessibilityIdentifier("history-snapshot")
    }
}

/// The month plot compares signed totals on the same scale. The category plot
/// separates how often a category was charged from how large those charges were.
struct HistoryPatterns: View {
    enum Mode: String, CaseIterable { case months = "Months", categories = "Categories" }

    let months: [HistoryMonth]
    let selected: HistoryMonth
    let analysis: HistoryAnalysis
    let currency: String
    let initialMode: Mode
    let select: (Date) -> Void
    let open: (String?, Date) -> Void
    @State private var chosenMode: Mode?
    @State private var chosenCategory: String?
    @State private var wide = false

    private var mode: Mode { chosenMode ?? initialMode }

    private struct Mark: Identifiable {
        let id: String
        let label: String
        let date: Date
        let x: Double
        let y: Double
        let charge: HistoryAnalysis.Purchases?
        var color: Color {
            if let charge { return .category(charge.category) }
            return y > x ? .loss : .gain
        }
    }

    private var marks: [Mark] {
        if mode == .categories {
            return (analysis.purchases[selected.date] ?? []).map {
                Mark(id: $0.id, label: $0.category, date: selected.date, x: Double($0.count), y: amountValue($0.average), charge: $0)
            }
        }
        return months.enumerated().compactMap { index, item in
            guard let income = item.income, let spending = item.spending else { return nil }
            return Mark(id: String(index), label: item.date.formatted(.dateTime.month(.abbreviated).year()),
                        date: item.date, x: amountValue(income), y: amountValue(spending), charge: nil)
        }
    }

    var body: some View {
        let data = marks
        let active = data.first { mode == .months ? $0.date == selected.date : $0.id == chosenCategory }
            ?? (mode == .categories ? data.first : nil)
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: Space.x6))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x3))
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader(mode == .months ? "Income vs. spending" : "Purchase patterns") {
                Picker("Compare spending by", selection: Binding(get: { mode }, set: { chosenMode = $0 })) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityIdentifier("history-pattern")
            }
            if data.isEmpty {
                Caption(mode == .months ? "No recorded income or spending in this period."
                        : "No posted purchases in " + selected.date.formatted(.dateTime.month(.wide).year()) + ".")
            } else {
                layout {
                    VStack(alignment: .leading, spacing: Space.x2) {
                        key
                        plot(data, active: active)
                    }.frame(maxWidth: .infinity)
                    inspector(data, active: active).frame(width: wide ? 244 : nil, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 756 } action: { wide = $0 }
    }

    private var key: some View {
        HStack(spacing: Space.x3) {
            if mode == .months {
                Label("Income covers spending", systemImage: "circle.fill").foregroundStyle(Color.gain)
                Label("Shortfall", systemImage: "diamond.fill").foregroundStyle(Color.loss)
                Label("Break-even", systemImage: "line.diagonal").foregroundStyle(Color.textSecondary)
            } else {
                Text(selected.date.formatted(.dateTime.month(.wide).year())).foregroundStyle(Color.text)
                Caption("Larger bubbles show higher total charges.")
            }
        }.font(.role(.caption))
    }

    private func plot(_ data: [Mark], active: Mark?) -> some View {
        let categories = mode == .categories
        let values = data.flatMap { [$0.x, $0.y] }
        let axis = HistoryMoneyAxis(values: categories ? data.map(\.y) : values,
                                    currency: currency, includeZero: true, padding: categories ? 0.16 : 0.08)
        let maxCount = max(1, data.map(\.x).max() ?? 1)
        let countTicks = Set((0...4).map { (maxCount * Double($0) / 4).rounded() }).sorted()
        let largest = data.compactMap { $0.charge?.charged }.max() ?? 1
        let xRange = categories ? (-0.08 * maxCount)...(maxCount * 1.08) : axis.domain
        return Chart {
            if !categories {
                LineMark(x: .value("Income", axis.domain.lowerBound), y: .value("Spending", axis.domain.lowerBound))
                    .foregroundStyle(Color.ruleStrong).lineStyle(.init(lineWidth: 1.5, dash: [4, 3]))
                LineMark(x: .value("Income", axis.domain.upperBound), y: .value("Spending", axis.domain.upperBound))
                    .foregroundStyle(Color.ruleStrong).lineStyle(.init(lineWidth: 1.5, dash: [4, 3]))
            }
            if let active {
                RuleMark(x: .value("Selected", active.x)).foregroundStyle(Color.ruleStrong)
                RuleMark(y: .value("Selected", active.y)).foregroundStyle(Color.ruleStrong)
            }
            ForEach(data) { point in
                if let charge = point.charge {
                    let diameter = CGFloat(sqrt(amountValue(charge.charged / largest))) * 46
                    PointMark(x: .value("Purchases", point.x), y: .value("Average charge", point.y))
                        .symbol {
                            Circle().fill(point.color.opacity(0.4))
                                .overlay { Circle().strokeBorder(point.color, lineWidth: 1.5) }
                                .frame(width: max(5, diameter), height: max(5, diameter))
                        }
                } else {
                    PointMark(x: .value("Income", point.x), y: .value("Spending", point.y))
                        .foregroundStyle(point.color)
                        .symbol(point.y > point.x ? .diamond : .circle).symbolSize(65)
                }
            }
            if let active {
                PointMark(x: .value("Selected", active.x), y: .value("Selected", active.y))
                    .symbol { Circle().strokeBorder(Color.text, lineWidth: 1.5).frame(width: 16, height: 16) }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: xRange)
        .chartYScale(domain: axis.domain)
        .chartPlotStyle { $0.risesIn(columns: 12) }
        .chartXAxisLabel(categories ? "Number of purchases" : "Net income", alignment: .center)
        .chartYAxisLabel(categories ? "Average charge" : "Net spending", position: .leading, alignment: .center)
        .chartXAxis {
            AxisMarks(values: categories ? countTicks : axis.ticks) { value in
                AxisGridLine().foregroundStyle(Color.rule)
                if let x = value.as(Double.self) {
                    AxisValueLabel { Text(categories ? String(Int(x)) : axis.label(x)).font(.role(.caption)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: axis.ticks) { value in
                AxisGridLine().foregroundStyle(Color.rule)
                if let y = value.as(Double.self) { AxisValueLabel { Text(axis.label(y)).font(.role(.caption)) } }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                    guard let plot = proxy.plotFrame else { return }
                    let frame = geometry[plot]
                    guard frame.contains(location) else { return }
                    var closest: Mark?
                    var distance = CGFloat.infinity
                    for mark in data {
                        guard let x = proxy.position(forX: mark.x), let y = proxy.position(forY: mark.y) else { continue }
                        let gap = hypot(location.x - frame.minX - x, location.y - frame.minY - y)
                        if gap < distance { closest = mark; distance = gap }
                    }
                    if let closest, distance <= Metrics.minimumTarget { choose(closest) }
                }
            }
        }
        .frame(height: 212)
        .accessibilityRepresentation {
            ForEach(data) { point in
                Button(description(point)) { choose(point) }.accessibilityAddTraits(point.id == active?.id ? .isSelected : [])
            }
        }
        .accessibilityIdentifier("history-pattern-chart")
    }

    private func description(_ mark: Mark) -> String {
        if let charge = mark.charge {
            return charge.category + ", \(charge.count) purchases, average " + money(charge.average, currency)
                + ", total charged " + money(charge.charged, currency)
        }
        guard let item = months.first(where: { $0.date == mark.date }), let income = item.income, let spending = item.spending else { return mark.label }
        return mark.label + ", income " + money(income, currency) + ", spending " + money(spending, currency)
    }

    private func choose(_ mark: Mark) {
        if let charge = mark.charge { chosenCategory = charge.id } else { select(mark.date) }
    }

    private func inspector(_ data: [Mark], active: Mark?) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: Space.x3) {
                Menu {
                    ForEach(data) { item in Button(item.label) { choose(item) } }
                } label: {
                    if let charge = active?.charge { CategoryLabel(category: charge.category) }
                    else { Text(active?.label ?? "Choose a month") }
                }
                if let charge = active?.charge {
                    line("Purchases", charge.count.formatted())
                    line("Average charge", money(charge.average, currency))
                    line("Charged", money(charge.charged, currency))
                    if charge.credited > 0 { line("Credits", money(charge.credited, currency)) }
                    line("Net spending", money(charge.net, currency))
                    Button("View purchases and credits") { open(charge.category, selected.date) }
                        .buttonStyle(.pressable).foregroundStyle(Color.accent)
                } else if active != nil, let income = selected.income, let spending = selected.spending, let net = selected.netCashFlow {
                    line("Income", money(income, currency))
                    line("Spending", money(spending, currency))
                    line(net == 0 ? "Break-even" : (net < 0 ? "Shortfall" : "Surplus"), signedMoney(net, currency))
                    Button("View cash flow entries") { open(nil, selected.date) }
                        .buttonStyle(.pressable).foregroundStyle(Color.accent)
                } else {
                    Caption("Choose a month with recorded activity.")
                }
            }
        }
    }

    private func line(_ label: String, _ amount: String) -> some View {
        HStack(spacing: Space.x2) {
            Caption(label)
            Spacer(minLength: Space.x1)
            Text(amount).font(.role(.amountStrong)).lineLimit(1).minimumScaleFactor(0.75)
        }
    }
}
