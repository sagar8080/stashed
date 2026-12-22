import SwiftUI
import FinanceCore
import Charts

private struct Step: Identifiable {
    let id: Int
    let name: String
    let start: Decimal
    let end: Decimal
    let group: PulseCategory?
    var delta: Decimal { end - start }
}

extension PulseContent {
    @ViewBuilder var drivers: some View {
        PulsePair(width: mainWidth) {
            waterfall.frame(minHeight: 457)
        } trailing: {
            merchantChange.frame(minHeight: 457)
        }
        PulsePair(width: mainWidth) {
            bubbles.frame(minHeight: 369)
        } trailing: {
            opportunity.frame(minHeight: 369)
        }
    }

    private var steps: [Step] {
        let movers = report.groups.filter { $0.delta != 0 }.sorted { abs($0.delta) > abs($1.delta) }
        var running: Decimal = 0, output: [Step] = []
        for category in movers.prefix(5) {
            output.append(Step(id: output.count, name: category.name, start: running, end: running + category.delta, group: category))
            running += category.delta
        }
        let change = report.now.flow.netSpending - report.prior.flow.netSpending
        if movers.count > 5 {
            output.append(Step(id: output.count, name: "\(movers.count - 5) more", start: running, end: change, group: nil))
        }
        output.append(Step(id: output.count, name: "Net change", start: 0, end: change, group: nil))
        return output
    }
    var compareDates: String {
        "\(report.now.label) 1–\(report.now.days) vs. \(report.prior.label) 1–\(report.prior.days)"
    }
    private var waterfall: some View {
        let data = steps
        return VStack(alignment: .leading,spacing: Space.x3) {
            PulseHeading("What moved spending?", info: "Changes in recorded spending by category over matching dates in both months. Select a bar to see its merchants.") { show(.spend) }
            if report.comparable {
                HStack {
                    PulseFigure(signedMoney(report.now.flow.netSpending-report.prior.flow.netSpending,cur))
                    PulseNote(compareDates)
                }
                HStack(spacing: Space.x5) {
                    PulseLegend("More spent",PS.peach)
                    PulseLegend("Less spent",PS.sea)
                    PulseLegend("Net change",PS.accent)
                }
                Chart(data) { item in
                    BarMark(x: .value("Category",item.id), yStart: .value("Before",amountValue(item.start)), yEnd: .value("After",amountValue(item.end)), width: .fixed(48))
                        .foregroundStyle(item.id == data.count-1 ? PS.accent : item.delta > 0 ? PS.peach : PS.sea)
                        .cornerRadius(4).annotation(position: .top) {
                            Text(signedMoney(item.delta,cur)).font(PS.small).lineLimit(1).minimumScaleFactor(0.5)
                        }
                        .accessibilityLabel(item.name).accessibilityValue(signedMoney(item.delta, cur, cents: true))
                    if item.id < data.count-1 {
                        RuleMark(xStart: .value("Start",Double(item.id)+0.3),xEnd: .value("End",Double(item.id)+0.7),y: .value("Running",amountValue(item.end)))
                            .lineStyle(StrokeStyle(lineWidth: 1,dash: [3,3])).foregroundStyle(PS.secondary).accessibilityHidden(true)
                    }
                }.chartXScale(domain: -0.5...(Double(data.count)-0.5))
                    .chartXAxis { AxisMarks(values: data.indices.map(Double.init)) { tick in
                        if let v = tick.as(Double.self), data.indices.contains(Int(v)) {
                            AxisValueLabel { Text(data[Int(v)].name).lineLimit(2).font(PS.small).frame(maxWidth: 90) }
                        }
                    } }
                    .chartOverlay { proxy in
                        GeometryReader { box in
                            Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { p in
                                guard let f = proxy.plotFrame, let x: Double = proxy.value(atX: p.x-box[f].minX), data.indices.contains(Int(x.rounded())) else { return }
                                if let item = data[Int(x.rounded())].group { session.selected = item.id }
                                else { show(.spend) }
                            }
                        }
                    }.chartPlotStyle { $0.risesIn(columns: data.count) }.motion(.value, value: data.map { amountValue($0.end) }).frame(height: 238).padding(.top, Space.x3)
                Divider()
                if let first = data.first?.group {
                    PulseNote("Largest change: \(first.name), \(signedMoney(first.delta,cur,cents:true))")
                } else { PulseNote("Net spending by category was unchanged.") }
            } else { PulseNote("Waiting for two comparable periods") }
        }.pulseCard()
    }

    struct Merchant: Identifiable {
        let id: String
        let name: String
        let now: Decimal
        let before: Decimal
        let rows: [LedgerTransaction]
        var change: Decimal { now-before }
    }
    func merchants(_ category: PulseCategory) -> [Merchant] {
        let groups = Dictionary(grouping: category.rows + category.priorRows) { MerchantName.key($0.merchant) }
        return groups.compactMap { pair -> Merchant? in
            guard let first = pair.value.first else { return nil }
            let current = pair.value.filter { $0.date >= report.now.id }.reduce(Decimal.zero) { $0-$1.amount }
            let past = pair.value.filter { $0.date < report.now.id }.reduce(Decimal.zero) { $0-$1.amount }
            return Merchant(id: pair.key, name: MerchantName.display(first.merchant), now: current, before: past, rows: pair.value)
        }.sorted { abs($0.change) == abs($1.change) ? $0.name < $1.name : abs($0.change) > abs($1.change) }
    }
    private var merchantChange: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if let group = primaryCategory {
                let list = merchants(group)
                let high = max(1,list.map { max($0.now,$0.before) }.max() ?? 0)
                let low = min(0,list.map { min($0.now,$0.before) }.min() ?? 0)
                PulseHeading(group.name) { rows(group.rows + group.priorRows, group.name) }
                HStack {
                    PulseLegend(report.prior.label,PS.slate)
                    PulseLegend(report.now.label,PS.accent)
                    Spacer()
                    if report.comparable { Text(signedMoney(group.delta,cur)).font(PS.strong) }
                }
                ForEach(list.prefix(5)) { entry in
                    Button { rows(entry.rows,entry.name) } label: {
                        VStack(spacing: Space.x1) {
                            HStack {
                                Text(entry.name).lineLimit(1)
                                Spacer()
                                if report.comparable { Text(signedMoney(entry.change,cur,cents:true)).foregroundStyle(entry.change > 0 ? PS.loss : PS.gain) }
                            }.font(PS.strong)
                            HStack {
                                GeometryReader { box in
                                    let a = amountValue((entry.before-low)/(high-low))*box.size.width
                                    let b = amountValue((entry.now-low)/(high-low))*box.size.width
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(PS.rule).frame(height: 3)
                                        if report.comparable {
                                            Capsule().fill(PS.slate).frame(width: abs(b-a),height: 4).offset(x: min(a,b))
                                            Circle().fill(PS.panel).stroke(PS.slate,lineWidth: 2).frame(width: 12,height: 12).offset(x:a-6)
                                        }
                                        Circle().fill(PS.accent).frame(width: 10,height: 10).offset(x:b-5)
                                    }.frame(height: 18)
                                }.frame(height: 18).padding(.horizontal,Space.x2)
                                Text(value(entry.now)).font(PS.small).frame(minWidth: 62,alignment:.trailing)
                            }
                        }.padding(.vertical,Space.half)
                    }.buttonStyle(.row).help(value(entry.before)+" / "+value(entry.now))
                }
                Spacer(minLength: 0)
                Divider()
                if !report.comparable { PulseNote("The prior period is not comparable") }
            } else { PulseNote("No spending recorded yet.") }
        }.pulseCard()
    }
    private var bubbles: some View {
        let items = report.groups.filter { !$0.purchases.isEmpty && !CategoryStyle.isHousing($0.name) }
        let maxSpend = items.map { $0.average * Decimal($0.purchases.count) }.max() ?? 1
        return VStack(alignment: .leading,spacing: Space.x3) {
            PulseHeading("Frequency vs. average purchase", info: "Purchase count along the bottom, average cost in \(cur) on the left. A larger circle is more spent. Gross purchases, excluding housing.") { show(.spend) }
            Chart(items) { item in
                let count = item.purchases.count
                PointMark(x: .value("Purchases",count),y: .value("Average",amountValue(item.average)))
                    .symbolSize(2100*amountValue(item.average*Decimal(count)/maxSpend))
                    .foregroundStyle(tone(item.name).opacity(item.id == primaryCategory?.id ? 1 : 0.71))
                    .annotation(position: .top) {
                        if items.count <= 5 || item.id == primaryCategory?.id {
                            Text(item.name).lineLimit(1).font(PS.small)
                        }
                    }
                    .accessibilityLabel(item.name).accessibilityValue(AppState.count(count, "purchase") + ", average " + value(item.average))
            }.chartXScale(range: .plotDimension(padding: 42)).chartYScale(domain: 0...max(1,amountValue(items.map(\.average).max() ?? 0)*1.25))
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { point in
                        guard let f = proxy.plotFrame else { return }
                        let origin = geo[f].origin
                        let hit = items.min { a,b in
                            func distance(_ item: PulseCategory) -> CGFloat {
                                guard let p = proxy.position(for: (x:item.purchases.count,y:amountValue(item.average))) else { return .infinity }
                                return hypot(p.x+origin.x-point.x,p.y+origin.y-point.y)
                            }
                            return distance(a)<distance(b)
                        }
                        if let hit { session.selected = hit.id }
                    }
                }
            }.chartPlotStyle { $0.risesIn(columns: 10) }.motion(.state, value: session.selected).frame(height: 193)
            if let group = primaryCategory {
                PulseLegend(group.name,tone(group.name),"\(group.purchases.count) purchases, \(value(group.average)) average")
            }
        }.pulseCard()
    }
    private var opportunity: some View {
        VStack(alignment:.leading,spacing:Space.x4) {
            PulseHeading("A smaller target") { show(.opportunities) }
            if let group = primaryCategory, report.comparable {
                if group.maxCut > 0 && !group.purchases.isEmpty {
                    PulseFigure(value(group.maxCut / Decimal(group.purchases.count))+" less")
                    PulseNote("Per purchase in \(group.name), at the same frequency.")
                } else { PulseNote("No increase in \(group.name) to trim.") }
                let maxValue = max(1,max(abs(group.previous),abs(group.amount)))
                comparison(report.prior.label,group.previous,maxValue,PS.slate)
                comparison(report.now.label,group.amount,maxValue,PS.accent)
                Spacer()
                Button("Try a plan") { show(.opportunities) }.buttonStyle(PulseAction(primary: true))
            } else { PulseNote("Waiting for two comparable periods.") }
        }.pulseCard(PS.tint)
    }
    func comparison(_ label: String, _ amount: Decimal, _ scale: Decimal, _ color: Color) -> some View {
        VStack(spacing: Space.x2) {
            PulseLegend(label,color,value(amount))
            PulseBar(fraction: scale > 0 ? amountValue(abs(amount)/scale) : 0,tone: color)
        }
    }
}
