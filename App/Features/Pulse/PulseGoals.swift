import SwiftUI
import FinanceCore
import Charts

extension PulseContent {
    var selectedGoal: SavingsPlan? {
        report.query.goals.first { $0.id == session.goalID } ?? report.query.goals.first
    }
    private func dateFor(_ months: Int?) -> String {
        guard let months, let date = Calendar.current.date(byAdding:.month,value:months,to:report.now.id) else { return "Open-ended" }
        return months == 0 ? "Reached" : date.formatted(.dateTime.month(.abbreviated).year())
    }
    @ViewBuilder private var postcard: some View {
        if NSImage(named: "PulseJourney") != nil {
            Color.clear.frame(height: 150)
                .overlay { Image("PulseJourney").resizable().scaledToFill() }
                .clipShape(RoundedRectangle(cornerRadius:18)).accessibilityHidden(true)
        }
    }
    private func goalPicker(_ goal: SavingsPlan) -> some View {
        Picker("Goal",selection:Binding(get:{goal.id},set:{session.goalID=$0})) {
            ForEach(report.query.goals) { item in Text(item.name).tag(item.id) }
        }.labelsHidden().accessibilityLabel("Goal")
    }
    private func goalDates(_ goal: SavingsPlan) -> some View {
        let base = PulseProjection.months(goal,extra:0)
        let revised = PulseProjection.months(goal,extra:freed)
        let total = max(1,base ?? revised ?? 1)
        return VStack(alignment:.leading,spacing:Space.x4) {
            Text(dateFor(revised)).pulseMetric()
            PulseLegend("Current plan",PS.slate,dateFor(base))
            PulseBar(fraction:Double(base ?? 0)/Double(total),tone:PS.slate)
            PulseLegend("With spending changes",PS.accent,dateFor(revised))
            PulseBar(fraction:Double(revised ?? 0)/Double(total))
            PulseNote("From next month, \(value(goal.monthly)) plus \(value(freed)) each month until the target. No interest assumed.")
        }
    }
    @ViewBuilder var goals: some View {
        if let goal=selectedGoal {
            PulsePair(width:mainWidth) {
                VStack(alignment:.leading,spacing:Space.x5) {
                    HStack {
                        Text(goal.name).font(PS.title)
                        Spacer()
                        goalPicker(goal)
                    }
                    Text(value(goal.saved)+" of "+value(goal.target)).pulseMetric(PS.amount)
                    PulseBar(fraction:goal.target>0 ? amountValue(goal.saved/goal.target) : 0)
                    postcard
                    PulseHeading("Next five months") { show(.opportunities) }
                    HStack { PulseLegend("Current plan",PS.slate); PulseLegend("With changes",PS.accent) }
                    Chart(1...5,id:\.self) { i in
                        let date = Calendar.current.date(byAdding:.month,value:i,to:report.now.id) ?? report.now.id
                        let label = date.formatted(.dateTime.month(.abbreviated))
                        let current = goal.saved+Decimal(i)*goal.monthly
                        BarMark(x:.value("Month",label),y:.value("Current",amountValue(min(goal.target,current))))
                            .position(by:.value("Plan","Current")).foregroundStyle(PS.slate).cornerRadius(6)
                        BarMark(x:.value("Month",label),y:.value("Adjusted",amountValue(min(goal.target,current+Decimal(i)*freed))))
                            .position(by:.value("Plan","Adjusted")).foregroundStyle(PS.accent).cornerRadius(6)
                    }.frame(height:174)
                }.pulseCard()
            } trailing: {
                VStack(spacing:PS.gap) {
                    VStack(alignment:.leading,spacing:Space.x4) {
                        PulseHeading("Savings goals") { show(.savings) }
                        ForEach(report.query.goals) { item in
                            Button { session.goalID=item.id } label: {
                                PulseLegend(item.name,item.id==goal.id ? PS.accent:PS.slate,value(item.saved))
                            }.buttonStyle(.row)
                        }
                        Button("Manage goals and contributions") { show(.savings) }.buttonStyle(PulseAction())
                    }.pulseCard()
                    VStack(alignment:.leading,spacing:Space.x5) {
                        Label(goal.name,systemImage:"target").foregroundStyle(PS.accent)
                        goalDates(goal)
                        Button("Compare with investing") { session.choice=1; show(.opportunities) }.buttonStyle(PulseAction(primary:true))
                    }.pulseCard()
                }
            }
        } else {
            VStack(alignment:.leading,spacing:Space.x5) {
                Text("What are you saving for?").font(PS.title)
                PulseNote("Add a goal in \(cur) to see your timeline and compare monthly contributions.")
                Button("Add a goal") { addingGoal=true }.buttonStyle(PulseAction(primary:true)).accessibilityIdentifier("goal-add")
                postcard
            }.pulseCard().sheet(isPresented:$addingGoal) { PlanEditorView(state:state,editor:.goal(nil)) }
        }
    }
    var opportunities: some View {
        @Bindable var ui = session
        return PulsePair(width:mainWidth) {
            VStack(alignment:.leading,spacing:Space.x5) {
                // Both states keep one height, so a slider stays under the pointer after the first change.
                HStack {
                    if freed>0 {
                        VStack(alignment:.leading) {
                            PulseNote("Potential monthly savings")
                            Text(value(freed)).pulseMetric(PS.large)
                        }
                        Spacer()
                        VStack(alignment:.trailing) {
                            PulseNote("Over 12 months")
                            Text(value(freed*12)).pulseMetric().foregroundStyle(PS.gain)
                        }
                    } else {
                        VStack(alignment:.leading,spacing:Space.x1) {
                            Text("Where could you spend less?").font(PS.title)
                            PulseNote("Trim a category to see what you could save each month and over a year.")
                        }
                        Spacer(minLength:0)
                    }
                }.frame(minHeight:72)
                Label("Try trimming a category. The projection assumes you can repeat each cut once per month.",systemImage:"lightbulb")
                    .pulseTile(PS.tint)
                HStack {
                    Text("Choose what to trim").font(PS.heading)
                    Spacer()
                    Button("Reset") { session.cuts.removeAll() }.buttonStyle(.pressable).foregroundStyle(PS.accent)
                }
                if levers.isEmpty {
                    PulseNote(report.comparable ? "No positive spending increases to trim." : "Two comparable months of activity are needed to suggest cuts.")
                    Button("Try an investment amount") { show(.charts,3) }.buttonStyle(PulseAction())
                }
                ForEach(levers) { item in
                    let v = cut(item)
                    VStack(alignment:.leading,spacing:Space.x3) {
                        HStack {
                            Toggle(item.name,isOn:Binding(get:{cut(item)>0},set:{ enabled in updateCut(enabled ? amountValue(limit(item))/10 : 0, item) })).labelsHidden()
                            Image(systemName:CategoryStyle.symbol(for:item.name)).pulseSymbol(tone(item.name))
                            VStack(alignment:.leading) {
                                Text(item.name).font(PS.strong)
                                PulseNote(report.comparable ? signedMoney(item.delta,cur)+" vs. "+report.prior.label : "Recorded purchases")
                            }
                            Spacer()
                            Text(value(v)).pulseMetric(PS.amount).foregroundStyle(PS.accent)
                        }
                        Slider(value:Binding(get:{amountValue(cut(item))},set:{ updateCut($0,item) }),in:0...amountValue(limit(item)))
                            .accessibilityLabel("Trim "+item.name)
                        HStack {
                            PulseNote("Recorded "+value(item.amount))
                            Spacer()
                            PulseNote("After cut "+value(item.amount-v))
                        }
                    }
                    Divider()
                }
                Spacer()
                Button("Review spending") { show(.spend) }.buttonStyle(.pressable).foregroundStyle(PS.accent)
            }.pulseCard()
        } trailing: {
            VStack(alignment:.leading,spacing:Space.x5) {
                Text("Pick a direction").font(PS.heading)
                PulseTabs(labels:["Goal","Invest","Do both"],value:$ui.choice)
                if ui.choice==1 {
                    fan(monthly:freed,years:10,full:true,small:false).frame(height:206)
                    Text(value(PulseProjection.value(monthly:freed,months:120,rate:5))).pulseMetric()
                    PulseNote("Illustrative 10-year value at 5%, monthly deposits, before taxes and fees. Losses possible.")
                    Button("Explore returns") { ui.deposit=freed; ui.years=1; ui.cursor=nil; show(.charts,3) }.buttonStyle(PulseAction(primary:true))
                } else if let goal=selectedGoal {
                    goalPicker(goal)
                    if ui.choice==2 { split(goal) }
                    else {
                        postcard
                        goalDates(goal)
                        Button("See timeline") { show(.goalJourney) }.buttonStyle(PulseAction(primary:true))
                    }
                } else {
                    postcard
                    Button("Set a goal") { show(.savings) }.buttonStyle(PulseAction(primary:true))
                }
                Spacer()
                PulseNote("Preview only. No money moves.")
            }.pulseCard()
        }
    }
    func updateCut(_ number: Double,_ item: PulseCategory) {
        var input = Decimal(number),rounded = Decimal.zero
        NSDecimalRound(&rounded,&input,currencyDigits(cur),.plain)
        session.cuts[item.id] = min(rounded,limit(item))
    }
    @ViewBuilder private func split(_ goal: SavingsPlan) -> some View {
        let n = PulseProjection.months(goal,extra:freed)
        if let n {
            let part = goalShare(goal,months:n)
            let end = PulseProjection.value(monthly:freed,months:120,rate:5,initiallyDiverted:part,diversionMonths:n)
            Text(dateFor(n)).pulseMetric()
            PulseNote("Minimum extra monthly contribution to keep this goal date, with the rest invested.")
            PulseBar(fraction:freed>0 ? amountValue(part/freed):0)
            PulseLegend("Extra toward "+goal.name,PS.accent,value(part))
            PulseLegend("Monthly investment",PS.sea,value(freed-part))
            PulseNote("Once the goal is funded, invest the full \(value(freed)) monthly.")
            VStack(alignment:.leading,spacing:Space.x2) {
                PulseNote("Investments after 10 years at 5%")
                Text(value(end)).pulseMetric()
                PulseNote("Illustrative, before taxes and fees. Losses possible.")
            }.pulseTile(PS.tint)
        } else { PulseNote("Increase your contribution to calculate a goal date.") }
    }
    private func goalShare(_ goal:SavingsPlan,months:Int) -> Decimal {
        guard months>0 else { return 0 }
        var needed = max(0,(goal.target-goal.saved)/Decimal(months)-goal.monthly),rounded = Decimal.zero
        NSDecimalRound(&rounded,&needed,currencyDigits(cur),.up)
        return min(rounded,freed)
    }
}
