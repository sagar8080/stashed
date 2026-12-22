import SwiftUI
import FinanceCore
import Charts

extension PulseContent {
    @ViewBuilder var spending: some View {
        PulsePair(width:mainWidth) {
            VStack(alignment:.leading,spacing:PS.gap) {
                VStack(alignment:.leading,spacing:Space.x4) {
                    PulseHeading("Where your money went") { rows(report.now.expenses,"Spending, " + report.now.rangeLabel) }
                    HStack(spacing:Space.x6) {
                        if !mix.isEmpty {
                            PulseRing(slices:mix,center:value(report.now.flow.spent),caption:"Spent").frame(width:226,height:226)
                        }
                        VStack(alignment:.leading,spacing:Space.x3) {
                            if report.now.observed {
                                // The ring already prints this total unless refunds reduce it.
                                if mix.isEmpty || report.now.flow.netSpending != report.now.flow.spent {
                                    PulseFigure(value(report.now.flow.netSpending))
                                    PulseNote("Net spending, " + report.now.rangeLabel)
                                }
                                VStack(spacing:Space.x2) {
                                    ForEach(mix) { PulseLegend($0.name,$0.color,value($0.amount)) }
                                }
                                if report.now.flow.refunds>0 { PulseNote("Less "+value(report.now.flow.refunds)+" in refunds", info: "Refunds beyond purchases in the same category.") }
                                if let item = report.increases.first {
                                    Text(item.name+" rose "+value(item.delta)).font(PS.strong).padding(.top,Space.x1)
                                    PulseNote(compareDates)
                                }
                            } else { PulseNote("No income or spending recorded for this period.") }
                            Button("See what changed") { show(.charts,1) }.buttonStyle(.pressable).foregroundStyle(PS.accent)
                        }
                    }
                }.pulseCard()
                VStack(alignment:.leading,spacing:Space.x3) {
                    PulseHeading("By category") { show(.categories) }
                    PulseNote(report.comparable ? compareDates : "Current and previous activity, where available")
                    let largest = report.groups.map { max(abs($0.previous),abs($0.amount)) }.max() ?? 1
                    ForEach(report.groups) { item in
                        Button { session.selected = item.id } label: {
                            HStack(spacing:Space.x4) {
                                Image(systemName:CategoryStyle.symbol(for:item.name)).pulseSymbol(tone(item.name))
                                VStack(spacing:Space.x2) {
                                    HStack {
                                        Text(item.name).font(.role(.bodyStrong)); Spacer()
                                        Text(value(item.amount)).font(.role(.amountStrong))
                                    }
                                    PulseBar(fraction:largest>0 ? amountValue(abs(item.amount)/largest) : 0,tone:tone(item.name))
                                }
                                if report.comparable {
                                    Text(signedMoney(item.delta,cur)).foregroundStyle(item.delta>0 ? PS.loss:PS.gain).pulseMetric(PS.strong)
                                }
                                Image(systemName:"chevron.right")
                            }.padding(Space.x3).background(item.id==primaryCategory?.id ? PS.soft : Color.clear,in:RoundedRectangle(cornerRadius:12))
                        }.buttonStyle(.row)
                    }
                }.pulseCard()
            }
        } trailing: {
            VStack(alignment:.leading,spacing:Space.x4) {
                if let item = primaryCategory {
                    let symbol = CategoryStyle.symbol(for:item.name)
                    VStack(alignment:.leading,spacing:Space.x3) {
                        PulseHeading(item.name) { show(.charts,1) }
                        if symbol == "fork.knife" {
                            Image("PulseDining").resizable().scaledToFit().frame(maxHeight:145)
                        } else {
                            Image(systemName:symbol).font(PS.large).foregroundStyle(PS.accent).frame(maxWidth:.infinity,minHeight:120)
                        }
                        PulseFigure(value(item.amount))
                        if report.comparable { PulseNote(signedMoney(item.delta,cur)+" vs. "+report.prior.label) }
                    }.pulseTile(PS.tint)
                    let places = merchants(item).filter { $0.now > 0 }.sorted { $0.now == $1.now ? $0.name < $1.name : $0.now > $1.now }
                    if !places.isEmpty {
                        Text("Merchants").font(PS.heading)
                        RankBars(items: places.prefix(6).map { RankItem(name: $0.name, amount: $0.now, color: tone(item.name)) }, currency: cur, labelWidth: 130) { bar in
                            guard let place = places.first(where: { $0.name == bar.name }) else { return }
                            rows(place.rows.filter { $0.date >= report.now.id }, place.name + ", " + report.now.rangeLabel)
                        }.accessibilityElement(children: .contain).accessibilityIdentifier("spending-merchants")
                        if places.count > 6 { PulseNote("The 6 largest of \(places.count) merchants.") }
                    }
                    PulseHeading("Purchases and credits") { rows(item.rows+item.priorRows,item.name) }
                    ForEach(Array(item.rows.sorted { $0.date>$1.date }.prefix(8).enumerated()),id:\.offset) { _,entry in
                        Button { state.openLedger(transaction:entry) } label: {
                            HStack {
                                Image(systemName:symbol).pulseSymbol(tone(item.name))
                                VStack(alignment:.leading) {
                                    Text(MerchantName.display(entry.merchant)).lineLimit(1)
                                    Text(entry.date.formatted(.dateTime.month().day())).font(PS.small).foregroundStyle(PS.secondary)
                                }
                                Spacer()
                                PulseFigure(signedMoney(entry.amount,cur,cents:true), PS.strong)
                            }
                        }.buttonStyle(.row)
                    }
                    Spacer(minLength:0)
                    HStack {
                        Button("Compare merchants") { show(.charts,1) }.buttonStyle(.pressable).foregroundStyle(PS.accent)
                        Spacer()
                        Button("Try a plan") { show(.opportunities) }.buttonStyle(PulseAction(primary:true))
                    }
                } else { PulseNote("Select a category to see its purchases.") }
            }.pulseCard()
        }
    }
    @ViewBuilder func flowView(selection: Binding<CashFlowBranch?>) -> some View {
        let flow = report.now.flow
        let moves = report.transfers
        CashFlowView(flow:flow,width:mainWidth-2*PS.inset,previous:report.comparable ? report.prior.flow:nil,
                     previousLabel:"vs. "+report.prior.label+" 1–\(report.prior.days)",selection:selection,transfers:moves,
                     showTransfer:{ id in
                         if let route = (moves.linked+moves.unpaired).first(where: { $0.id == id }) { rows(route.rows,route.title) }
                     },onShowEntries:{ branch,merchant in
                         let entries = flow.transactions(for:branch).filter { t in
                             guard let merchant else { return true }
                             return MerchantName.key(t.merchant) == merchant.id
                         }
                         rows(entries,merchant?.name ?? "Cash flow")
                     }).pulseCard()
        PulsePair(width:mainWidth,fraction:0.5) {
            miniFlow
        } trailing: {
            VStack(alignment:.leading,spacing:Space.x4) {
                PulseHeading("Account movements") { rows(flow.transfers,"Account movements") }
                PulseLegend("Received",PS.sea,value(moves.received))
                PulseLegend("Sent",PS.peach,value(moves.sent))
                PulseNote(AppState.count(moves.linked.count,"route")+" matched, "+String(moves.unpaired.count)+" with one side missing", info: "Transfers between your accounts don’t count as spending.")
                Spacer()
                Button("Open all-time overview") { state.overviewMonthly=false; show(.overview) }.buttonStyle(PulseAction())
            }.pulseCard()
        }
    }
    private var miniFlow: some View {
        VStack(alignment:.leading,spacing:Space.x3) {
            PulseHeading("Last six months")
            PulseFigure(report.now.value(2).map { signedMoney($0,cur) } ?? "—")
            PulseNote(report.now.observed && !report.now.incomeRecorded ? "Income not recorded in " + report.now.label : "Income less spending, " + report.now.rangeLabel)
            Chart(report.calendarPeriods.suffix(6)) { p in
                if p.observed {
                    if p.incomeRecorded {
                        BarMark(x:.value("Period",p.label), y:.value("Income",amountValue(p.flow.netIncome)))
                            .position(by:.value("Measure","Income")).foregroundStyle(PS.sea).cornerRadius(4)
                    }
                    BarMark(x:.value("Period",p.label),y:.value("Spending",amountValue(p.flow.netSpending)))
                        .position(by:.value("Measure","Spending")).foregroundStyle(PS.accent).cornerRadius(4)
                }
            }.chartXScale(domain:report.calendarPeriods.suffix(6).map(\.label)).chartYAxis(.hidden)
                .chartPlotStyle { $0.risesIn(columns: 6) }
                .chartReadout(report.calendarPeriods.suffix(6).filter(\.observed).map { p in
                    ChartStop(x: p.label, title: p.label, lines: (p.incomeRecorded ? [.init(name: "Income", value: value(p.flow.netIncome), color: PS.sea)] : [])
                        + [.init(name: "Spending", value: value(p.flow.netSpending), color: PS.accent)])
                })
                .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Color.textSecondary) } }.frame(height:130)
                // Side-by-side bars are read as one rounded total, so each month is read out here instead.
                .accessibilityRepresentation {
                    VStack { ForEach(Array(report.calendarPeriods.suffix(6).filter(\.observed))) { p in
                        Text(p.label + (p.incomeRecorded ? ", income " + value(p.flow.netIncome) : "") + ", spending " + value(p.flow.netSpending))
                    } }
                }
            HStack { PulseLegend("Income",PS.sea); PulseLegend("Spending",PS.accent) }
        }.pulseCard()
    }
}
