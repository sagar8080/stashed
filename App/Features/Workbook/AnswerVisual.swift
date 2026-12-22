import SwiftUI
import Charts
import FinanceCore
import FinanceIntelligence

/// The caption, bars, details and calculation all refer to the same saved tool result.
struct AnswerVisual: View {
    typealias Point = AssistantTable.Point
    let state: AppState
    let result: AssistantTable.Presentation
    let columns: [String]
    let currency: String
    let privacy: HistoricalMerchantPrivacy
    let snapshot: UUID?
    @State private var selected: Int?
    @State private var showTotal = false
    @State private var ring = false
    @State private var width: CGFloat = 0
    @State private var selectedMonth: String?
    private var context: AssistantTable.Context { result.context }
    private var comparison: Bool { context.kind == .comparison }
    private var categories: Bool { context.group == .category }
    private var trend: Bool { context.kind == .trend }
    private var change: Bool { comparison && !showTotal }
    private var points: [Point] {
        if comparison && showTotal { return result.points.sorted { $0.value > $1.value } }
        return result.points
    }
    private var chosen: Point? {
        if trend { return selectedMonth == nil ? points.last : points.first { $0.month == selectedMonth } }
        return points.first { $0.id == selected } ?? points.first
    }
    private func display(_ value: Decimal) -> String { money(value, currency, cents: true) }
    private func signed(_ value: Decimal) -> String { signedMoney(value, currency, cents: true) }
    private func figure(_ point: Point) -> Decimal { change ? point.delta ?? 0 : point.value }
    private func tint(_ point: Point) -> Color {
        categories ? Color.category(privacy.display(point.label)) : Color.series(point.id)
    }
    private var title: String {
        switch context.kind {
        case .trend: "Monthly totals"
        case .recurring: "Expected renewals"
        case .balance: "Reported balances"
        case .largest: context.measure == .income ? "Largest deposits" : "Largest purchases"
        case .total: "Transaction detail"
        default: "By " + context.group.rawValue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            if !context.complete {
                Label(context.missing.isEmpty ? "Recorded activity only. Some dates may be incomplete." :
                    "No activity verified for " + context.missing.joined(separator: ", ") + ". Those months are omitted.",
                      systemImage: "calendar.badge.exclamationmark")
                    .font(.role(.caption)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
            }
            headline
            if trend && selectedMonth != nil && chosen == nil { Caption("No verified activity for this month.") }
            if !points.isEmpty {
                if context.kind == .total {
                    if let chosen, !context.evidence.joined().isEmpty { examples(chosen, previous: false) }
                } else {
                    HStack(alignment: .top, spacing: Space.x5) {
                        VStack(alignment: .leading, spacing: Space.x2) {
                            controls
                            if trend { monthly }
                            else if ring && result.allowsRing { composition }
                            else { ranked }
                        }.frame(maxWidth: .infinity)
                        if width >= 800, let chosen { inspector(chosen).frame(width: min(320, width * 0.32)) }
                    }
                    if width < 800, let chosen { inspector(chosen) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityIdentifier("ask-visual")
    }

    @ViewBuilder private var headline: some View {
        if let value = result.value {
            VStack(alignment: .leading, spacing: Space.x1) {
                if comparison { Caption(columns[2]) }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.x3) { headlineValue(value); difference }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: Space.x1) { headlineValue(value); difference }
                }
                if let message = explanation {
                    Text(message).font(.role(.body)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }

    private func headlineValue(_ amount: Decimal) -> some View {
        Text(display(amount)).font(.role(.figureLead)).monospacedDigit().textSelection(.enabled)
            .accessibilityIdentifier("ask-result-value")
    }

    @ViewBuilder private var difference: some View {
        if let delta = result.delta, let before = result.before {
            let percent = context.complete && before > 0 && context.prior.count == context.months.count
                ? " (" + (delta / before).formatted(.percent.precision(.fractionLength(1))) + ")" : ""
            Text(signed(delta) + percent + " vs " + columns[1])
                .font(.role(.bodyStrong)).foregroundStyle(Color.change(delta, risingIsGood: context.measure == .income))
        }
    }

    private var explanation: String? {
        guard let delta = result.delta, comparison, delta != 0 else { return nil }
        let drivers = result.points.filter { (($0.delta ?? 0) > 0) == (delta > 0) && $0.delta != 0 }
        guard let main = drivers.max(by: { abs($0.delta ?? 0) < abs($1.delta ?? 0) }), let amount = main.delta else { return nil }
        var sentence = privacy.display(main.label) + (delta > 0 ? " rose by " : " fell by ") + display(abs(amount)) + "."
        if let offset = result.points.first(where: { ($0.delta ?? 0) * delta < 0 }), let cost = offset.delta {
            sentence += " " + privacy.display(offset.label) + " offset " + display(abs(cost)) + " of that change."
        }
        return sentence
    }

    private var controls: some View {
        HStack {
            Text(title).font(.role(.bodyStrong))
            Spacer(minLength: Space.x2)
            if comparison {
                Picker("Display", selection: $showTotal) {
                    Text("Change").tag(false)
                    Text(columns[2]).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 240)
            } else if result.allowsRing {
                Picker("Display", selection: $ring) {
                    Text("Bars").tag(false)
                    Text("Donut").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 150)
            }
        }
    }

    private var ranked: some View {
        let values = points.map(figure)
        let low = min(0, values.min() ?? 0)
        let high = max(0, values.max() ?? 0)
        let span = high > low ? high - low : 1
        let zero = fraction(-low / span)
        return VStack(spacing: 0) {
            if change || low < 0 {
                HStack(spacing: Space.x3) {
                    Caption("Group").frame(width: width < 600 ? 120 : 170, alignment: .leading)
                    GeometryReader { geometry in
                        Caption(display(0)).fixedSize().offset(x: max(0, (geometry.size.width - 40) * zero))
                    }.frame(height: Space.x5)
                    Caption(change ? "Change" : "Amount").frame(width: 112, alignment: .trailing)
                }.padding(.horizontal, Space.x2)
            }
            ForEach(points) { point in
                let amount = figure(point)
                let portion = fraction(abs(amount) / span)
                Button { selected = point.id } label: {
                    HStack(spacing: Space.x3) {
                        HStack(spacing: Space.x2) {
                            if categories { CategoryIcon(category: privacy.display(point.label)) }
                            VStack(alignment: .leading, spacing: Space.x1) {
                                Text(privacy.display(point.label)).font(.role(.bodyStrong)).lineLimit(1)
                                if !point.detail.isEmpty { Caption(privacy.display(point.detail)).lineLimit(1) }
                            }
                        }.frame(width: width < 600 ? 120 : 170, alignment: .leading)
                        GeometryReader { geometry in
                            let size = geometry.size.width
                            Rectangle().fill(Color.ruleStrong).frame(width: Metrics.hairline).offset(x: zero * size)
                            RoundedRectangle(cornerRadius: Space.x1).fill(tint(point))
                                .frame(width: portion * size, height: Space.x3)
                                .offset(x: (amount < 0 ? zero - portion : zero) * size, y: Space.x2)
                        }.frame(height: Space.x3 + Space.x4).accessibilityHidden(true)
                        Text(change ? signed(amount) : display(amount)).font(.role(.amountStrong))
                            .lineLimit(1).minimumScaleFactor(0.75).frame(width: 112, alignment: .trailing)
                    }
                    .padding(.horizontal, Space.x2).padding(.vertical, Space.x2)
                    .background(chosen?.id == point.id ? Color.well : Color.clear, in: RoundedRectangle(cornerRadius: Radius.element))
                    .overlay(alignment: .leading) {
                        if chosen?.id == point.id { Capsule().fill(.accent).frame(width: Space.x1) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.row).accessibilityAddTraits(chosen?.id == point.id ? .isSelected : [])
                .accessibilityIdentifier("ask-point-\(point.id)")
            }
        }
    }

    private func fraction(_ value: Decimal) -> CGFloat { CGFloat(NSDecimalNumber(decimal: value).doubleValue) }

    private var composition: some View {
        VStack {
            Chart(points) { point in
                SectorMark(angle: .value("Amount", point.value), innerRadius: .ratio(0.69), angularInset: 1)
                    .foregroundStyle(tint(point))
                    .accessibilityLabel(privacy.display(point.label)).accessibilityValue(display(point.value))
            }.sweepsIn().frame(height: 176)
            ForEach(points) { point in
                Button { selected = point.id } label: {
                    HStack {
                        Circle().fill(tint(point)).frame(width: Space.x2, height: Space.x2)
                        Text(privacy.display(point.label))
                        Spacer()
                        Text(display(point.value)).monospacedDigit()
                    }.contentShape(Rectangle())
                }.buttonStyle(.row).accessibilityAddTraits(chosen?.id == point.id ? .isSelected : [])
            }
        }
    }

    private var monthly: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Chart(points) { point in
                if let month = point.month {
                    BarMark(x: .value("Month", month), y: .value("Amount", point.value))
                        .foregroundStyle(chosen?.id == point.id ? Color.accent : Color.dataContext)
                        .accessibilityLabel(point.label).accessibilityValue(display(point.value))
                    if let average = point.average {
                        LineMark(x: .value("Month", month), y: .value("Average", average),
                                 series: .value("Run", run(point.id)))
                            .foregroundStyle(Color.gain).symbol(.circle)
                            .accessibilityLabel("Trailing average " + point.label).accessibilityValue(display(average))
                    }
                }
            }
            .chartXScale(domain: context.months)
            .chartXAxis {
                AxisMarks(values: context.months.enumerated().compactMap { $0.offset % max(1, (context.months.count + 4) / 5) == 0 ? $0.element : nil }) {
                    AxisValueLabel()
                }
            }
            .chartXSelection(value: $selectedMonth)
            .chartPlotStyle { $0.risesIn(columns: context.months.count) }
            .frame(height: 210)
            HStack {
                if points.contains(where: { $0.average != nil }) { Caption("Line shows the trailing 3-month average") }
                Spacer()
                Picker("Inspect month", selection: $selectedMonth) {
                    ForEach(points) { point in Text(point.label).tag(point.month) }
                }.labelsHidden().fixedSize()
            }
        }.onAppear { selectedMonth = points.last?.month }
    }

    private func run(_ index: Int) -> Int {
        result.points.prefix(index).last(where: { $0.average == nil })?.id ?? -1
    }

    private func inspector(_ point: Point) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                if categories { CategoryIcon(category: privacy.display(point.label)) }
                Text(privacy.display(point.label)).font(.role(.bodyStrong)).textSelection(.enabled)
            }
            Rule()
            if let before = point.before { amountRow(columns[1], display(before)) }
            amountRow(comparison ? columns[2] : (context.kind == .recurring ? "Last charge" : "Amount"), display(point.value))
            if let amount = point.delta { amountRow("Change", signed(amount)) }
            if let average = point.average { amountRow("3-month average", display(average)) }
            if !point.detail.isEmpty { Caption(privacy.display(point.detail)) }
            if context.kind == .recurring, context.lastDates.indices.contains(point.id) {
                Caption("Last charged " + context.lastDates[point.id].formatted(date: .abbreviated, time: .omitted))
            }
            examples(point, previous: false)
            if comparison, context.previousEvidence.indices.contains(point.id), !context.previousEvidence[point.id].isEmpty {
                DisclosureGroup(columns[1] + " entries") { examples(point, previous: true) }.font(.role(.caption))
            }
        }
        .padding(Space.x4).frame(maxWidth: .infinity, alignment: .leading)
        .background(.well, in: RoundedRectangle(cornerRadius: Radius.container))
        .accessibilityIdentifier("ask-inspector")
    }

    private func amountRow(_ name: String, _ amount: String) -> some View {
        HStack { Text(name).font(.role(.body)); Spacer(); Text(amount).font(.role(.amountStrong)).textSelection(.enabled) }
    }

    @ViewBuilder private func examples(_ point: Point, previous: Bool) -> some View {
        let groups = previous ? context.previousEvidence : context.evidence
        if groups.indices.contains(point.id), !groups[point.id].isEmpty {
            Rule()
            if !previous { Caption(context.kind == .largest ? "Recorded entry" : "Latest matching entries") }
            ForEach(groups[point.id], id: \.key) { item in
                Button {
                    guard snapshot == state.answerSnapshot, let row = state.snapshot.transactions.first(where: {
                        $0.ledgerKey == item.key && $0.date == item.date
                    }) else { return }
                    state.openLedger(transaction: row)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Text(privacy.display(item.label)).font(.role(.body)).lineLimit(2)
                            Caption(item.date.formatted(date: .abbreviated, time: .omitted))
                        }
                        Spacer()
                        Text(display(item.value)).font(.role(.amountStrong))
                    }.contentShape(Rectangle())
                }.buttonStyle(.row).disabled(snapshot != state.answerSnapshot)
            }
        }
    }
}
