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
        chartTrio { spendingMap } second: { heatStrip } third: { growthPreview }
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
        let metric = ui.metric, index = ui.period, current = report.periods[index]
        let name = ["Income","Spending","Left over"][metric]
        let color = metric == 1 ? PS.iris : PS.sea
        let previous = report.rolling(index - 1, metric: metric)
        let prior = index > 0 && current.days == report.periods[index-1].days ? previous : nil
        return VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                Text(name + " over time").font(PS.heading)
                Spacer()
                PulseTabs(labels: ["Income","Spending","Left over"], value: $ui.metric)
            }
            HStack {
                Text(current.value(metric).map(value) ?? "—").pulseMetric()
                PulseNote("\(current.label) 1–\(current.days)")
                if let prior, let v = current.value(metric) {
                    Text(signedMoney(v-prior,cur) + " vs. 3-month average").font(PS.small)
                        .foregroundStyle(v == prior ? PS.secondary : (v > prior) == (metric == 1) ? PS.loss : PS.gain)
                }
            }
            HStack {
                PulseLegend("Days 1–\(report.now.days), where available",color)
                PulseLegend("3-month rolling average",PS.peach)
                Spacer()
                if let rolling = report.rolling(index, metric: metric) { Text(value(rolling)).font(PS.strong) }
            }
            Chart {
                ForEach(report.periods.indices,id: \.self) { i in
                    let point = report.periods[i]
                    if let amount = point.value(metric) {
                        BarMark(x: .value("Month",i), y: .value(name,amountValue(amount)), width: .fixed(48))
                            .foregroundStyle(color.opacity(i == index ? 1 : 0.36)).cornerRadius(7)
                    }
                    if let roll = report.rolling(i,metric: metric) {
                        LineMark(x: .value("Month",i), y: .value("Rolling",amountValue(roll)))
                            .foregroundStyle(PS.peach).lineStyle(StrokeStyle(lineWidth: 3)).symbol(.circle)
                    }
                }
            }.chartXScale(domain: -0.5...5.5)
                .chartXAxis { AxisMarks(values: Array(0..<6)) { tick in
                    if let i = tick.as(Int.self), report.periods.indices.contains(i) {
                        AxisValueLabel { Text(report.periods[i].label) }
                    }
                } }
                .chartOverlay { proxy in
                    GeometryReader { box in
                        Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { p in
                            if let frame = proxy.plotFrame, let i: Double = proxy.value(atX: p.x - box[frame].minX) {
                                ui.period = max(0,min(5,Int(i.rounded())))
                            }
                        }
                    }
                }.frame(height: 223)
            Spacer(minLength: 0)
            Divider()
            HStack {
                PulseNote("Months without recorded income or spending appear as gaps.")
                Spacer()
                Button("See entries") { rows(current.flow.postings,current.label) }.disabled(current.flow.postings.isEmpty)
                    .buttonStyle(.pressable).foregroundStyle(PS.accent)
            }
        }.pulseCard()
    }
    var gauge: some View {
        let budget = report.budget, used = report.used
        let hasBudget = budget > 0
        let income = report.now.flow.netIncome, spend = report.now.flow.netSpending
        let base = hasBudget ? budget : income
        let spent = hasBudget ? used : spend
        let over = spent > base
        let parts = [PulseSlice(name: "Spent", amount: max(0,spent), color: over ? PS.loss : PS.iris),
                     PulseSlice(name: "Remaining", amount: max(0,base-max(0,spent)), color: PS.sea)]
        return VStack(alignment: .leading, spacing: Space.x3) {
            PulseHeading(hasBudget ? "Monthly budget" : "Share of income") { show(.budgets) }
            if base > 0 && (hasBudget || report.now.observed) {
                if spent < 0 {
                    Text(value(-spent)).pulseMetric(PS.large).foregroundStyle(PS.gain)
                    PulseNote("Refunds exceeded purchases by this amount.")
                } else {
                    PulseRing(slices: parts, gauge: true, center: amountValue(spent/base).formatted(.percent.precision(.fractionLength(0))), caption: "spent")
                        .frame(height: 182)
                }
                PulseLegend(hasBudget ? "Budgeted spending" : "Net spending",over ? PS.loss : PS.iris,value(spent))
                PulseLegend(hasBudget ? "Monthly limits" : "Net income",PS.slate,value(base))
                PulseLegend(over ? "Over" : "Remaining",over ? PS.loss : PS.sea,value(abs(base - spent)))
                Spacer()
                Divider()
                PulseNote(hasBudget ? "Includes only categories with limits." : "Set monthly limits in Budgets to track your plan.")
            } else {
                Spacer()
                Image(systemName: "gauge.with.dots.needle.33percent").font(PS.large).foregroundStyle(PS.iris)
                PulseNote("Create a spending limit to see how much of your monthly budget remains.")
                Spacer()
                Button("Set a budget") { show(.budgets) }.buttonStyle(PulseAction(primary: true))
            }
        }.pulseCard()
    }
    var spendingMap: some View {
        let items = mix
        return VStack(alignment: .leading, spacing: Space.x3) {
            PulseHeading("Spending mix") { show(.spend) }
            if let first = items.first {
                PulseNote("\(first.name) takes \(amountValue(first.amount/report.now.flow.spent).formatted(.percent.precision(.fractionLength(0)))) of spending before excess refunds.")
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
