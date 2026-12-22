import SwiftUI
import Charts
import FinanceCore

private struct PathValue: Identifiable {
    let id: Int
    let values: [Decimal]
}
extension PulseContent {
    var levers: [PulseCategory] {
        let increases = report.increases
        let extras = report.groups.filter { item in
            item.amount > 0 && !CategoryStyle.isHousing(item.name) && !increases.contains { $0.id == item.id }
        }
        return Array((increases + extras).prefix(3))
    }
    func limit(_ item: PulseCategory) -> Decimal {
        report.comparable && item.maxCut > 0 ? item.maxCut : max(0,item.amount)
    }
    func cut(_ item: PulseCategory) -> Decimal {
        min(limit(item),max(0, session.cuts[item.id] ?? (report.increases.prefix(2).contains(where: { $0.id == item.id }) ? item.maxCut : 0)))
    }
    var freed: Decimal { levers.reduce(0) { $0 + cut($1) } }
    var deposit: Decimal { session.deposit ?? freed }
    var rates: [Int] { [-3,0,5,8] }
    var tones: [Color] { [PS.peach,PS.slate,PS.accent,PS.sea] }
    func projection(_ years: Int, _ rate: Int) -> Decimal {
        PulseProjection.value(monthly:deposit,months:years*12,rate:rate)
    }

    @ViewBuilder var scenarios: some View {
        controls
        if deposit > 0 {
            growthPanel(full:true)
            PulsePair(width:mainWidth) {
                matrix.frame(minHeight:369)
            } trailing: {
                delay.frame(minHeight:369)
            }
        }
    }
    @ViewBuilder var portfolio: some View {
        allocation
        controls
        if deposit > 0 {
            growthPanel(full:false)
            matrix
        }
    }
    var allocation: some View {
        let accounts = report.investments
        return VStack(alignment:.leading,spacing:Space.x4) {
            PulseHeading("Current portfolio", info: "Reported investment accounts. Excluded from projections.") { show(.accounts) }
            if !accounts.isEmpty {
                PulseFigure(value(accounts.reduce(0) { $0+$1.balance }))
                accountChart
            } else {
                PulseNote("No investment account yet")
                Button("Add data") { state.add() }.buttonStyle(PulseAction(primary:true))
            }
        }.pulseCard()
    }
    var accountChart: some View {
        let list = report.investments
        let parts = list.enumerated().map { PulseSlice(name:$0.element.name,amount:$0.element.balance,color:PS.series($0.offset)) }
        return HStack(spacing:Space.x4) {
            if parts.allSatisfy({ $0.amount >= 0 }), parts.contains(where: { $0.amount > 0 }) {
                PulseRing(slices:parts).frame(width:120,height:120)
            }
            VStack(alignment:.leading,spacing:Space.x2) {
                ForEach(list.prefix(4)) { item in
                    let i = list.firstIndex { $0.id == item.id } ?? 0
                    PulseLegend(item.name,PS.series(i),value(item.balance))
                }
                if list.count > 4 { PulseNote("+\(list.count-4) more") }
            }
        }
    }
    private var controls: some View {
        let maximum = max(500.0,amountValue(max(freed,deposit)).rounded(.up))
        return VStack(alignment:.leading,spacing:Space.x4) {
            PulseHeading("Monthly investment", info: "Projections assume fixed annual rates of −3%, 0%, 5% and 8%, compounded monthly, with deposits at month end. Before taxes and fees. Losses are possible.") { show(state.destination == .portfolio ? .charts : .portfolio,3) }
            PulseFigure(value(deposit))
            Slider(value:Binding(get:{amountValue(deposit)},set:{session.deposit=Decimal($0.rounded())}),in:0...maximum,step:1)
                .accessibilityLabel("Monthly investment")
            HStack { Text(value(0)); Spacer(); Text(value(Decimal(maximum))) }.font(PS.small)
            VStack(alignment:.leading,spacing:Space.x3) {
                Label("Use your spending plan",systemImage:"lightbulb").foregroundStyle(PS.accent).font(PS.strong)
                PulseNote(freed == 0 ? "Set an amount, or choose a cut" : "The proposed cuts free \(value(freed)) a month")
                HStack {
                    if freed > 0 {
                        Button("Use " + value(freed)) { session.deposit = freed }.buttonStyle(PulseAction(primary: true))
                        Spacer()
                        Button("Adjust plan") { show(.opportunities) }.buttonStyle(.pressable)
                    } else {
                        Button("Explore spending cuts") { show(.opportunities) }.buttonStyle(PulseAction(primary: true))
                    }
                }
            }.pulseTile(PS.panel)
            PulseNote("Illustrative. Losses are possible.")
        }.pulseCard(PS.tint)
    }
    private func growthPanel(full: Bool) -> some View {
        @Bindable var ui = session
        let t = max(0, min(session.cursor ?? session.horizon,session.horizon))
        let r = full ? 5 : session.annual
        let v = projection(t,r)
        return VStack(alignment:.leading,spacing:Space.x3) {
            HStack {
                Text(full ? "One habit, four outcomes" : "What if you invested monthly?").font(PS.heading)
                Spacer()
                PulseTabs(labels:["5Y","10Y","20Y","30Y"],value:$ui.years)
            }
            HStack {
                PulseFigure(value(v))
                PulseNote("At \(r)% in year \(t)", info: "New contributions only. Move across the chart to inspect each year.")
                Spacer()
                if !full { PulseTabs(labels:rates.map { "\($0)%" },value:$ui.rate) }
            }
            fan(monthly: deposit,years:ui.horizon,full:full,small:false)
                .frame(height:225)
                .chartXSelection(value:$ui.cursor)
                .onChange(of:ui.years) { ui.cursor=nil }
            Divider()
            if full {
                HStack {
                    ForEach(rates.indices,id:\.self) { i in
                        VStack(alignment:.leading,spacing:Space.x1) {
                            PulseLegend(i == 1 ? "Deposits" : "\(rates[i])% return",tones[i])
                            PulseFigure(value(projection(t,rates[i])), PS.strong)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                }
            } else {
                HStack {
                    comparison("Deposits",projection(t,0),max(1,max(v,projection(t,0))),PS.slate)
                    comparison("Projected value",v,max(1,max(v,projection(t,0))),PS.accent)
                }
            }
        }.pulseCard()
    }

    func fan(monthly: Decimal, years: Int, full: Bool = true, small: Bool = true) -> some View {
        let series = rates.map { PulseProjection.annualValues(monthly: monthly, years: years, rate: $0) }
        let points = (0...years).map { year in
            PathValue(id: year, values: series.map { $0[year] })
        }
        let plotted = full ? [0,1,2,3] : Array(Set([1,session.rate])).sorted()
        return Chart {
            if full {
                ForEach(points) { point in
                    AreaMark(x:.value("Year",point.id),yStart:.value("Lower",amountValue(point.values[0])),yEnd:.value("Upper",amountValue(point.values[3])))
                        .foregroundStyle((small ? PS.bright : PS.accent).opacity(0.13)).accessibilityHidden(true)
                }
            }
            ForEach(plotted,id:\.self) { index in
                ForEach(points) { point in
                    LineMark(x:.value("Year",point.id),y:.value("Projected",amountValue(point.values[index])), series:.value("Rate",rates[index]))
                        .foregroundStyle(small && index==2 ? PS.bright : tones[index])
                        .lineStyle(StrokeStyle(lineWidth:index==2 ? 3 : 2,dash:index==1 ? [4,4] : []))
                        .accessibilityLabel("Year \(point.id) at \(rates[index])%").accessibilityValue("About " + money(point.values[index], cur))
                }
            }
            if !small, let cursor = session.cursor, cursor <= years {
                RuleMark(x:.value("Year",cursor)).foregroundStyle(PS.secondary).lineStyle(StrokeStyle(dash:[3,4]))
            }
        }.chartYAxis(small ? .hidden : .automatic).chartXAxis { AxisMarks(values:[0,years/2,years]) }
            .chartPlotStyle { $0.wipesIn() }
            .chartReadout(small ? [] : points.map { point in
                ChartStop(x: point.id, title: point.id == 1 ? "1 year" : "\(point.id) years", lines: plotted.reversed().map {
                    .init(name: $0 == 1 ? "Deposits" : "\(rates[$0])%", value: value(point.values[$0]), color: tones[$0], y: amountValue(point.values[$0]))
                })
            })
            .motion(.value, value: [amountValue(monthly), Double(years), Double(session.rate)])
    }
    private var matrix: some View {
        let amounts = Array(Set([Decimal(50),100,250,500,deposit].filter { $0 > 0 })).sorted()
        let scale = max(1,PulseProjection.value(monthly:amounts.last ?? 500,months:session.horizon*12,rate:8))
        return VStack(alignment:.leading,spacing:Space.x3) {
            PulseHeading("Deposit × annual return", info: "Projected value in \(session.horizon) years. Select a cell to see the breakdown.") { show(.portfolio) }
            PulseNote("Projected value in \(session.horizon) years")
            Grid(horizontalSpacing: Space.x1,verticalSpacing:Space.x1) {
                GridRow {
                    Text("Per month")
                    ForEach(rates,id:\.self) { r in Text("\(r)%") }
                }.font(PS.small).foregroundStyle(PS.secondary)
                ForEach(amounts,id:\.self) { input in
                    GridRow {
                        Text(value(input)).foregroundStyle(input==deposit ? PS.accent : PS.secondary)
                        ForEach(rates.indices,id:\.self) { i in
                            let v = PulseProjection.value(monthly:input,months:session.horizon*12,rate:rates[i])
                            let weight = sqrt(amountValue(v/scale))
                            Button {
                                session.deposit=input
                                session.rate=i
                                session.cursor=nil
                                show(.portfolio)
                            } label: {
                                PulseFigure(value(v), PS.small)
                                    .frame(maxWidth:.infinity).frame(height:38)
                                    .foregroundStyle(weight>0.65 ? PS.panel : PS.ink)
                                    .background(PS.accent.opacity(0.08+0.92*weight),in:RoundedRectangle(cornerRadius:8))
                            }.buttonStyle(.pressable)
                        }
                    }
                }
            }.font(PS.small)
        }.pulseCard()
    }
    private var delay: some View {
        let now = projection(session.horizon,5), later = projection(session.horizon-1,5)
        return VStack(alignment:.leading,spacing:Space.x4) {
            Text("Waiting one year").font(PS.heading)
            PulseFigure(value(now-later)+" less")
            PulseNote("After \(session.horizon) years at 5%", info: "Includes \(value(deposit*12)) in deposits and \(value(now-later-deposit*12)) in hypothetical growth, at the same finish date.")
            comparison("Start now",now,now,PS.accent)
            comparison("Start next year",later,now,PS.slate)
        }.pulseCard()
    }
}
