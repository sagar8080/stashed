import SwiftUI
import Charts
import FinanceCore

extension PulseContent {
    @ViewBuilder var pulse: some View {
        PulsePair(width:mainWidth) {
            worth.frame(minHeight:382)
        } trailing: {
            vista.frame(minHeight:382)
        }
        if let first = report.signals.shortfalls.first {
            HStack {
                Label(first.0 + " could fall below its buffer on " + first.1.formatted(date: .abbreviated, time: .omitted), systemImage: "calendar.badge.exclamationmark")
                Spacer()
                Button("Review forecast") { show(.charts, 2) }.buttonStyle(PulseAction())
            }.pulseTile()
        } else if let problem = state.possibleProblems.first(where: { $0.kind == .trialEnded || $0.kind == .renewalDue || $0.kind == .refundOverdue || $0.kind == .unusualCharge }) {
            HStack {
                Label(problem.title, systemImage: "bell")
                Spacer()
                Button("Review") { show(.review) }.buttonStyle(PulseAction())
            }.pulseTile()
        } else if let change = report.signals.comparison, let before = change.before.saved, let now = change.now.saved, now < before {
            HStack {
                Text("You saved " + value(before - now) + " less than in the previous 90 days.").font(PS.strong)
                Spacer()
                Button("Explore changes") { show(.charts, 0) }.buttonStyle(PulseAction())
            }.pulseTile()
        }
        recap
        let layout = mainWidth > 940 ? AnyLayout(HStackLayout(spacing:PS.gap)) : AnyLayout(VStackLayout(spacing:PS.gap))
        layout {
            miniSpend.frame(minHeight:280)
            miniFlow.frame(minHeight:280)
            miniAccounts.frame(minHeight:280)
        }
        upcoming
        Button("Open daily forecast and review") { show(.today) }.buttonStyle(.pressable).foregroundStyle(PS.accent)
    }

    /// Last month in a few sentences, for the first week of a new one.
    @ViewBuilder private var recap: some View {
        let calendar = Calendar.current
        if calendar.component(.day, from: state.reference) <= 7,
           let last = calendar.date(byAdding: .month, value: -1, to: state.reference), let recap = state.recap(of: last) {
            VStack(alignment:.leading,spacing:Space.x3) {
                PulseHeading(last.formatted(.dateTime.month(.wide)) + " in review") { state.selectionDate=last; state.overviewMonthly=true; show(.overview) }
                ForEach(recap.lines.prefix(4),id:\.self) { Text($0).fixedSize(horizontal:false,vertical:true) }
            }.pulseCard().accessibilityIdentifier("pulse-recap")
        }
    }

    private var worth: some View {
        @Bindable var ui = session
        let count = [3,6,12,report.history.count][ui.worthRange]
        let history = Array(report.history.suffix(count))
        // Split line segments at missing months without rescanning every prefix.
        var run = 0
        let runs = history.map { month in
            if month.displayBalance == nil { run += 1 }
            return run
        }
        let first = history.compactMap(\.displayBalance).first
        let end = history.last?.displayBalance
        return VStack(alignment:.leading,spacing:Space.x3) {
            HStack {
                Text("Net worth").font(PS.heading)
                Spacer()
                PulseTabs(labels:["3M","6M","1Y","All"],value:$ui.worthRange)
            }
            Text(end.map { money($0,cur,cents:true) } ?? "—").pulseMetric(PS.large)
            let available = history.compactMap(\.displayBalance).count
            if let end, let first, available > 1 {
                let change = end-first
                HStack {
                    Text(signedMoney(change,cur)).font(PS.strong).foregroundStyle(change>=0 ? PS.gain : PS.loss)
                    if let start = history.first(where: { $0.displayBalance != nil }) {
                        PulseNote((start.isEstimated ? "Since estimated balance in " : "Since ") + start.date.formatted(.dateTime.month(.abbreviated).year()))
                    }
                }
            } else if end == nil {
                PulseNote("A current total needs a balance for every account in " + cur + ".")
            }
            if available > 1 {
                Chart {
                    ForEach(history.indices,id:\.self) { i in
                        if let amount = history[i].displayBalance {
                            let series = runs[i]
                            LineMark(x:.value("Month",history[i].date),y:.value("Balance",amountValue(amount)),series:.value("Run",series))
                                .foregroundStyle(PS.accent).lineStyle(StrokeStyle(lineWidth:3))
                            PointMark(x:.value("Month",history[i].date),y:.value("Balance",amountValue(amount)))
                                .foregroundStyle(history[i].isEstimated ? PS.slate : PS.accent).symbolSize(i==history.count-1 ? 65 : 20)
                        }
                    }
                }.chartYScale(domain:.automatic(includesZero:false)).frame(height:155)
            } else {
                Spacer()
                if let last = history.last(where: { $0.displayBalance != nil }), let balance = last.displayBalance {
                    if end == nil {
                        PulseNote((last.isEstimated ? "Last estimate " : "Last balance ") + last.date.formatted(.dateTime.month(.wide).year()))
                        Text(value(balance)).pulseMetric(PS.amount)
                    }
                    PulseNote("Your trend will appear after another monthly balance.")
                }
                Spacer()
            }
            HStack {
                PulseLegend(cur+" balance",PS.accent)
                if history.contains(where:\.isEstimated) { PulseLegend("Estimated",PS.slate) }
                Spacer()
                Button("See what changed") { state.selectionDate=state.reference; show(.netWorth) }.buttonStyle(.pressable).foregroundStyle(PS.accent)
            }
        }.pulseCard()
    }
    private var vista: some View {
        let slide = session.slide
        let plan = freed > 0
        let title = slide == 0 ? (plan ? "Find "+value(freed)+" a month" : "Make room for a goal") : slide == 1 ? "Your next 10 years" : "A closer look at spending"
        let text = slide == 0 ? (plan ? "See what could change if you repeat these spending cuts." : "Set a savings target and see how soon you could get there.") : slide == 1 ? "Compare what monthly deposits could become under different returns." : "Trace changes from categories to individual purchases."
        return VStack(alignment:.leading,spacing:Space.x3) {
            HStack {
                Label("Worth a look",systemImage:"bookmark").font(PS.strong)
                Spacer()
                ForEach([-1,1],id:\.self) { step in
                    Button { session.slide=(slide+step+3)%3 } label: {
                        Image(systemName:step<0 ? "chevron.left":"chevron.right").frame(width:30,height:30).background(PS.bright.opacity(0.18),in:Circle())
                    }.buttonStyle(.pressable).accessibilityLabel(step<0 ? "Previous" : "Next")
                }
            }
            Text(title).font(PS.title).lineLimit(2).minimumScaleFactor(0.7)
            Text(text).font(PS.text).frame(maxWidth:278,alignment:.leading)
            Button {
                show(slide==0 ? (plan ? .opportunities : .goalJourney) : slide==1 ? .portfolio : .spend)
            } label: {
                HStack {
                    Text(slide==0 ? "Explore the plan" : slide==1 ? "Compare returns" : "See purchases")
                    Image(systemName:"arrow.right")
                }.font(PS.strong).padding(.horizontal,Space.x4).frame(height:39).foregroundStyle(PS.ink).background(PS.panel,in:Capsule())
            }.buttonStyle(.pressable).environment(\.colorScheme,.light)
            Spacer(minLength: Space.x10)
        }.padding(PS.inset).foregroundStyle(PS.bright).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background { PS.night; Image("PulseVista").resizable().accessibilityHidden(true) }.clipShape(RoundedRectangle(cornerRadius:PS.radius))
    }

    private var miniSpend: some View {
        VStack(alignment:.leading,spacing:Space.x3) {
            PulseHeading("Spending") { show(.spend) }
            Text(report.now.observed ? value(report.now.flow.netSpending) : "—").pulseMetric()
            if report.comparable {
                PulseNote(signedMoney(report.now.flow.netSpending-report.prior.flow.netSpending,cur)+" vs. "+report.prior.label+" 1–\(report.prior.days)")
            } else { PulseNote("Month to date") }
            Chart {
                ForEach([report.prior,report.now]) { p in
                    if p.observed {
                        let daily = Dictionary(grouping:p.expenses,by:dayOf)
                        let running = (1...p.days).reduce(into:[Decimal.zero]) { list,d in
                            let net = daily[d,default:[]].reduce(Decimal.zero) { $0 - $1.amount }
                            list.append((list.last ?? 0)+net)
                        }
                        ForEach(running.indices,id:\.self) { i in
                            LineMark(x:.value("Day",i), y:.value("Spending",amountValue(running[i])),series:.value("Month",p.label))
                                .lineStyle(StrokeStyle(lineWidth:2.5,dash:p.id == report.now.id ? []:[5,4]))
                                .foregroundStyle(p.id == report.now.id ? PS.accent : PS.slate)
                        }
                    }
                }
            }.chartYAxis(.hidden).frame(height:96)
            HStack { PulseLegend(report.now.label,PS.accent); PulseLegend(report.prior.label,PS.slate) }
        }.pulseCard()
    }
    var miniFlow: some View {
        VStack(alignment:.leading,spacing:Space.x3) {
            PulseHeading("Cash flow") { show(.flow) }
            Text(report.now.value(2).map { signedMoney($0,cur) } ?? "—").pulseMetric()
            PulseNote(report.now.observed && !report.now.incomeRecorded ? "Income not recorded this month" : "Income less spending, month to date")
            Chart(report.calendarPeriods.suffix(6)) { p in
                if p.observed {
                    if p.incomeRecorded {
                        BarMark(x:.value("Period",p.label), y:.value("Income",amountValue(p.flow.netIncome)))
                            .position(by:.value("Measure","Income")).foregroundStyle(PS.sea).cornerRadius(4)
                    }
                    BarMark(x:.value("Period",p.label),y:.value("Spending",amountValue(p.flow.netSpending)))
                        .position(by:.value("Measure","Spending")).foregroundStyle(PS.peach).cornerRadius(4)
                }
            }.chartXScale(domain:report.calendarPeriods.suffix(6).map(\.label)).chartYAxis(.hidden).frame(height:96)
            HStack { PulseLegend("Income",PS.sea); PulseLegend("Spending",PS.peach); PulseNote("\(report.now.label) to date") }
        }.pulseCard()
    }
    private var miniAccounts: some View {
        VStack(alignment:.leading,spacing:Space.x3) {
            PulseHeading("Investments") { show(.portfolio) }
            if report.investments.isEmpty {
                PulseNote("No investment balances in \(cur). Explore the impact of monthly contributions.")
                Spacer()
                Button("Compare scenarios") { show(.charts,3) }.buttonStyle(PulseAction())
            } else {
                Text(value(report.investments.reduce(0) { $0+$1.balance })).pulseMetric()
                PulseNote("Reported accounts")
                accountChart
            }
        }.pulseCard()
    }
    var upcoming: some View {
        VStack(alignment:.leading,spacing:Space.x4) {
            PulseHeading("Coming up") { show(.charts,2) }
            if report.events.isEmpty { PulseNote("No upcoming bills or income projected for this account.") }
            else {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:180),spacing:Space.x3)],alignment:.leading,spacing:Space.x3) {
                    ForEach(Array(report.events.prefix(5).enumerated()),id:\.offset) { _,event in
                        Button { show(.recurring) } label: {
                            HStack {
                                Image(systemName:event.amount>0 ? "banknote" : "calendar").pulseSymbol(event.amount>0 ? PS.gain : PS.accent)
                                VStack(alignment:.leading) {
                                    Text(event.name).font(PS.strong).lineLimit(1)
                                    Text(event.date.formatted(.dateTime.month().day())+"  "+signedMoney(event.amount,cur)).font(PS.small).lineLimit(1)
                                }
                            }
                        }.buttonStyle(.row)
                    }
                }
            }
        }.pulseCard()
    }
}
