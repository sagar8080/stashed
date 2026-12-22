import SwiftUI
import Charts
import FinanceCore

struct PulseSlice: Identifiable {
    var id: String { name }
    let name: String
    let amount: Decimal
    let color: Color
}

struct PulseRing: View {
    let slices: [PulseSlice]
    var gauge = false
    var center: String = ""
    var caption = ""
    var body: some View {
        let total = slices.reduce(Decimal.zero) { $0 + max(0,$1.amount) }
        GeometryReader { box in
            let size = min(box.size.width, box.size.height * (gauge ? 1.9 : 1))
            let radius = size * 0.405
            let middle = CGPoint(x: box.size.width/2, y: gauge ? size/2 : box.size.height/2)
            ZStack {
                Canvas { ctx, _ in
                    var start = gauge ? 180.0 : 270.0
                    for slice in slices where slice.amount > 0 {
                        let end = start + (gauge ? 180 : 360) * amountValue(slice.amount / total)
                        let gap = min(0.9, (end-start)/4)
                        var path = Path()
                        path.addArc(center: middle, radius: radius, startAngle: .degrees(start+gap), endAngle: .degrees(end-gap), clockwise: false)
                        ctx.stroke(path, with: .color(slice.color), lineWidth: size * 0.105)
                        start = end
                    }
                    if gauge {
                        for i in 0...50 {
                            let t = Double(i) * .pi / 50
                            var p = Path()
                            let a = size * 0.47, b = size * (i%5 == 0 ? 0.5 : 0.487)
                            p.move(to: CGPoint(x: middle.x + cos(t)*a, y: middle.y - sin(t)*a))
                            p.addLine(to: CGPoint(x: middle.x + cos(t)*b, y: middle.y - sin(t)*b))
                            ctx.stroke(p, with: .color(PS.secondary.opacity(0.65)), lineWidth: 1)
                        }
                    }
                }
                VStack(spacing: Space.x1) {
                    if !center.isEmpty { Text(center).pulseMetric(gauge ? PS.large : PS.amount) }
                    if !caption.isEmpty { PulseNote(caption) }
                }.frame(width: size*0.63).position(x: middle.x, y: middle.y - (gauge ? size*0.105 : 0))
            }
        }.accessibilityElement(children: .combine)
            .accessibilityValue(slices.map { $0.name + " " + $0.amount.formatted() }.joined(separator: ", "))
    }
}

extension PulseContent {
    var primaryCategory: PulseCategory? {
        report.groups.first { $0.id == session.selected } ?? report.increases.first ?? report.groups.max { abs($0.delta) < abs($1.delta) }
    }
    func tone(_ name: String) -> Color {
        Color.category(name)
    }
    var mix: [PulseSlice] {
        let positive = report.groups.filter { $0.amount > 0 }
        var list = positive.prefix(5).map { PulseSlice(name: $0.name, amount: $0.amount, color: tone($0.name)) }
        if positive.count > 5 {
            list.append(PulseSlice(name: "\(positive.count - 5) more", amount: positive.dropFirst(5).reduce(0) { $0 + $1.amount }, color: PS.slate))
        }
        return list
    }
    func select(_ name: String) {
        session.selected = report.groups.first { $0.name == name }?.id
        show(.charts, 1)
    }
    @ViewBuilder var momentum: some View {
        PulsePair(width: mainWidth) {
            combo.frame(minHeight: 457)
        } trailing: {
            gauge.frame(minHeight: 457)
        }
        LazyVStack { chartTrio { spendingMap } second: { heatStrip } third: { growthPreview } }
    }
    func chartTrio<A: View,B: View,C: View>(@ViewBuilder first: () -> A, @ViewBuilder second: () -> B, @ViewBuilder third: () -> C) -> some View {
        let layout = mainWidth > 940 ? AnyLayout(HStackLayout(spacing: PS.gap)) : AnyLayout(VStackLayout(spacing: PS.gap))
        return layout {
            first().frame(minHeight: 369)
            second().frame(minHeight: 369)
            third().frame(minHeight: 369)
        }
    }
    var combo: some View {
        @Bindable var ui = session
        let periods = report.trends(sameDays: ui.sameDays)
        let metric = ui.metric, index = ui.period, current = periods[index]
        let entries = current.entries(metric)
        let name = ["Income","Spending","Left over"][metric]
        let color = metric == 1 ? PS.accent : PS.sea
        let averages = periods.indices.map {
            PulseReport.rolling(periods, index: $0, metric: metric, calendarMonths: !ui.sameDays)
        }
        let prior = index > 0 && current.comparable(to: periods[index-1], calendarMonths: !ui.sameDays)
            ? averages[index-1] : nil
        return VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                Text(name + " over time").font(PS.heading)
                Spacer()
                PulseTabs(labels: ["Income","Spending","Left over"], value: $ui.metric)
            }
            HStack {
                Text(current.value(metric).map(value) ?? "—").pulseMetric()
                PulseNote(current.rangeLabel)
                if let prior, let v = current.value(metric) {
                    Text(signedMoney(v-prior,cur) + " vs. 3-month average").font(PS.small)
                        .foregroundStyle(v == prior ? PS.secondary : (v > prior) == (metric == 1) ? PS.loss : PS.gain)
                }
            }
            HStack {
                Picker("Comparison period", selection: $ui.sameDays) {
                    Text("Calendar months").tag(false)
                    Text("Same days").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                PulseLegend(ui.sameDays ? "Through day \(report.now.days)" : "\(report.now.label) to date", color)
                if averages.contains(where: { $0 != nil }) {
                    PulseLegend("3-month average", PS.peach)
                }
            }
            Chart {
                ForEach(periods.indices,id: \.self) { i in
                    let point = periods[i]
                    if let amount = point.value(metric) {
                        // Numeric month indices form a continuous scale. Give every bar
                        // explicit edges on that scale, including when the line is absent.
                        let x = Double(i)
                        let y = amountValue(amount)
                        if amount == 0 {
                            RuleMark(xStart: .value("Start", x - 0.29), xEnd: .value("End", x + 0.29),
                                     y: .value(name, 0.0))
                                .lineStyle(StrokeStyle(lineWidth: 2)).foregroundStyle(color)
                                .accessibilityLabel(point.rangeLabel).accessibilityValue(value(amount))
                        } else {
                            RectangleMark(xStart: .value("Start", x - 0.29), xEnd: .value("End", x + 0.29),
                                          yStart: .value("Lower", min(0, y)), yEnd: .value("Upper", max(0, y)))
                                .foregroundStyle(color.opacity(i == index ? 1 : 0.50)).cornerRadius(4)
                                .accessibilityLabel(point.rangeLabel).accessibilityValue(value(amount))
                        }
                    }
                    if let roll = averages[i] {
                        let segment = averages.prefix(i).filter { $0 == nil }.count
                        LineMark(x: .value("Month", Double(i)), y: .value("Rolling",amountValue(roll)), series: .value("Run", segment))
                            .foregroundStyle(PS.peach).lineStyle(StrokeStyle(lineWidth: 3)).symbol(.circle)
                    }
                }
            }.chartXScale(domain: -0.5...(Double(periods.count) - 0.5))
                .chartXAxis { AxisMarks(values: periods.indices.map { Double($0) }) { tick in
                    if let x = tick.as(Double.self), periods.indices.contains(Int(x)) {
                        AxisValueLabel { Text(periods[Int(x)].label) }
                    }
                } }
                .chartOverlay { proxy in
                    GeometryReader { box in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { p in
                            if let frame = proxy.plotFrame, box[frame].contains(p),
                               let i: Double = proxy.value(atX: p.x - box[frame].minX) {
                                ui.period = max(0, min(periods.count - 1, Int(i.rounded())))
                            }
                        }
                    }
                }.frame(height: 223)
            Spacer(minLength: 0)
            Divider()
            HStack {
                PulseNote(!current.observed ? "No income or spending recorded for these dates." :
                          current.covered ? "Select a month to explore it." : "Some days may be missing from your records.")
                Spacer()
                Button("See entries (\(entries.count))") { rows(entries, name + ", " + current.rangeLabel) }
                    .disabled(entries.isEmpty)
                    .buttonStyle(.pressable).foregroundStyle(PS.accent)
            }
        }.pulseCard()
    }
    var gauge: some View {
        let budget = report.budget, used = report.used
        let periods = report.trends(sameDays: session.sameDays)
        let current = periods[session.period]
        let hasBudget = budget > 0 && session.period == periods.count - 1 && session.metric == 1
        let income = current.flow.netIncome, spend = current.flow.netSpending
        let deposits = current.entries(0)
        let base = hasBudget ? budget : income
        let spent = hasBudget ? used : spend
        let over = spent > base
        let parts = [PulseSlice(name: "Spent", amount: max(0,spent), color: over ? PS.loss : PS.accent),
                     PulseSlice(name: "Remaining", amount: max(0,base-max(0,spent)), color: PS.sea)]
        return VStack(alignment: .leading, spacing: Space.x3) {
            if hasBudget {
                PulseHeading("Monthly budget") { show(.budgets) }
            } else {
                PulseHeading("Share of income")
            }
            PulseNote(current.rangeLabel)
            if base > 0 {
                if spent < 0 {
                    Text(value(-spent)).pulseMetric(PS.large).foregroundStyle(PS.gain)
                    PulseNote("Refunds exceeded purchases by this amount.")
                } else {
                    PulseRing(slices: parts, gauge: true, center: amountValue(spent/base).formatted(.percent.precision(.fractionLength(0))), caption: "spent")
                        .frame(height: 182)
                }
                PulseLegend(hasBudget ? "Budgeted spending" : "Net spending",over ? PS.loss : PS.accent,value(spent))
                PulseLegend(hasBudget ? "Monthly limits" : "Net income",PS.slate,value(base))
                PulseLegend(over ? "Over" : "Remaining",over ? PS.loss : PS.sea,value(abs(base - spent)))
            } else if current.observed {
                Spacer()
                Text(value(income)).pulseMetric(PS.large)
                PulseNote(income < 0 ? "Income reversals exceeded deposits." : "No net income for these dates.")
                PulseLegend("Net spending", PS.accent, value(spend))
            } else {
                Spacer()
                PulseNote("No income or spending recorded for these dates.")
            }
            Spacer()
            if hasBudget {
                Divider()
                PulseNote("Includes only categories with limits.")
            } else if !deposits.isEmpty {
                Divider()
                Button("See income entries (\(deposits.count))") { rows(deposits, "Income, " + current.rangeLabel) }
                    .buttonStyle(.pressable).foregroundStyle(PS.accent)
            }
        }.pulseCard()
    }
    var spendingMap: some View {
        let items = mix
        return VStack(alignment: .leading, spacing: Space.x3) {
            PulseHeading("Spending mix") { show(.spend) }
            if let first = items.first {
                PulseNote("\(first.name) takes \(amountValue(first.amount/report.now.flow.spent).formatted(.percent.precision(.fractionLength(0)))) of spending before refunds beyond purchases.")
                GeometryReader { geo in
                    let frames = Self.frames(items, in: CGRect(origin: .zero,size: geo.size))
                    ForEach(items.indices,id: \.self) { i in
                        let item = items[i], rect = frames[i]
                        Button {
                            if i == 5 { show(.spend) } else { select(item.name) }
                        } label: {
                            VStack(alignment: .leading, spacing: Space.x1) {
                                if rect.height > 35 { Text(item.name).font(PS.strong).lineLimit(1) }
                                if rect.height > 62 { Text(value(item.amount)).pulseMetric(PS.strong) }
                            }.padding(Space.x2).frame(width: max(0,rect.width-4),height: max(0,rect.height-4), alignment: .bottomLeading)
                                .background(item.color.opacity(0.32),in: RoundedRectangle(cornerRadius: 12)).clipped()
                        }.buttonStyle(.pressable).help(item.name+" "+value(item.amount)).position(x: rect.midX,y: rect.midY)
                    }
                }.frame(height: 199)
                Spacer(minLength: 0)
                PulseNote("Select a category to explore")
            } else { PulseNote("No positive category totals this month.") }
        }.pulseCard()
    }

    static func frames(_ items: [PulseSlice], in bounds: CGRect) -> [CGRect] {
        var area = bounds, remaining = items.reduce(Decimal.zero) { $0 + $1.amount }
        return items.map { item in
            let horizontal = area.width >= area.height
            let length = horizontal ? area.width : area.height
            let ratio = remaining > 0 ? amountValue(item.amount/remaining) : 0
            let pair = area.divided(atDistance: length * ratio, from: horizontal ? .minXEdge : .minYEdge)
            remaining -= item.amount
            area = pair.remainder
            return pair.slice
        }
    }
}
