import SwiftUI
import Charts
import FinanceCore

extension PulseContent {
    @ViewBuilder var timing: some View {
        PulsePair(width: mainWidth) {
            scatter.frame(minHeight: 457)
        } trailing: {
            calendarCard.frame(minHeight: 457)
        }
        PulsePair(width: mainWidth) {
            forecastChart.frame(minHeight: 369)
        } trailing: {
            dailyTrial.frame(minHeight: 369)
        }
    }
    var shownPeriod: PulsePeriod { session.month == 0 ? report.prior : report.now }
    func purchases(_ period: PulsePeriod, rent: Bool = false) -> [LedgerTransaction] {
        period.expenses.filter { $0.amount < 0 && (rent || !CategoryStyle.isHousing($0.category)) }
    }
    func amounts(_ period: PulsePeriod, rent: Bool = false) -> [Decimal] {
        var result = [Decimal](repeating: 0,count: period.days)
        for row in purchases(period,rent:rent) {
            let index = dayOf(row) - 1
            if result.indices.contains(index) { result[index] -= row.amount }
        }
        return result
    }
    func dayTile(_ day: Int, _ amount: Decimal, peak: Decimal, month: Int, big: Bool) -> some View {
        let ratio = peak > 0 ? amountValue(amount/peak) : 0
        let unusual = Calendar.current.date(byAdding: .day, value: day - 1, to: (month == 0 ? report.prior : report.now).id)
            .map { (big && session.rent ? report.signals.unusualWithHousing : report.signals.unusual).contains($0) } ?? false
        return Button {
            session.month = month
            session.day = day
            if !big { session.rent = false; show(.charts,2) }
        } label: {
            Text("\(day)").font(PS.small).frame(maxWidth: .infinity).frame(height: big ? 40 : 27)
                .foregroundStyle(ratio > 0.58 ? PS.panel : PS.ink)
                .background(amount > 0 ? PS.accent.opacity(0.15+ratio*0.85) : PS.soft, in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if unusual { Circle().fill(PS.peach).frame(width: 7, height: 7) }
                }
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(PS.accent,lineWidth: big && session.day == day ? 2 : 0).padding(-Space.half))
        }.buttonStyle(.pressable).help(value(amount) + (unusual ? " / Unusually high purchases for this filter over the last 90 days" : "")).accessibilityLabel("Day \(day), "+value(amount))
    }
    var heatStrip: some View {
        let sets = [amounts(report.prior),amounts(report.now)]
        let high = sets.flatMap { $0 }.max() ?? 0
        let columns = report.now.days > 16 ? 11 : 8
        return VStack(alignment: .leading,spacing: Space.x3) {
            PulseHeading("Daily spending", info: "Purchases excluding housing. A dot marks an unusually high day.") { show(.charts,2) }
            ForEach(0..<2,id:\.self) { k in
                let p = k == 0 ? report.prior : report.now
                HStack(spacing: Space.x2) {
                    Text(p.label).font(PS.small).frame(width: 28)
                    if !p.observed { PulseNote("No activity available") }
                    else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(),spacing: Space.x1),count: columns),spacing: Space.x1) {
                            ForEach(sets[k].indices,id:\.self) { i in dayTile(i+1,sets[k][i],peak: high,month:k,big:false) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            intensity(high)
        }.pulseCard()
    }
    func intensity(_ peak: Decimal) -> some View {
        HStack {
            Text(value(0))
            ForEach(1...7,id:\.self) { i in RoundedRectangle(cornerRadius: 3).fill(PS.accent.opacity(Double(i)/7)).frame(width: 15,height: 12) }
            Text(value(peak))
        }.font(PS.small).foregroundStyle(PS.secondary)
    }
    var calendarCard: some View {
        @Bindable var ui = session
        let period = shownPeriod
        let list = amounts(period,rent:ui.rent)
        let high = list.max() ?? 0
        let cal = Calendar.current
        let offset = (cal.component(.weekday,from:period.id)+7-cal.firstWeekday)%7
        return VStack(alignment:.leading,spacing:Space.x3) {
            HStack {
                Text("Daily spending").font(PS.heading)
                Spacer()
                PulseTabs(labels:[report.prior.label,report.now.label],value:$ui.month)
            }
            Toggle("Include housing",isOn:$ui.rent).font(PS.note)
            if period.observed {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:Space.x2),count:7),spacing:Space.x2) {
                    ForEach(-7..<0,id:\.self) { i in Text(cal.shortWeekdaySymbols[(cal.firstWeekday+6+i)%7]).font(PS.small) }
                    ForEach((-7-offset)..<(-7),id:\.self) { _ in Color.clear.frame(height: 1) }
                    ForEach(list.indices,id:\.self) { i in dayTile(i+1,list[i],peak:high,month:ui.month,big:true) }
                }
                Spacer(minLength: 0)
                intensity(high)
                if let i = list.firstIndex(of:high), high > 0 {
                    Button("Peak day: \(period.label) \(i+1), \(value(high))") { ui.day=i+1 }.buttonStyle(.pressable).foregroundStyle(PS.accent)
                }
            } else { PulseNote("No recorded activity for this period.") }
        }.pulseCard()
    }
    func dayOf(_ t: LedgerTransaction) -> Int { Calendar.current.component(.day,from:t.date) }
    var scatter: some View {
        let period = shownPeriod, list = purchases(period,rent:session.rent)
        let selected = list.filter { dayOf($0) == session.day }
        return VStack(alignment:.leading,spacing:Space.x4) {
            PulseHeading("Individual purchases", info: "One dot for each purchase" + (session.rent ? "." : ", excluding housing.")) { rows(list,period.label+" purchases") }
            PulseNote("\(period.label) 1–\(period.days)")
            Chart {
                RuleMark(x:.value("Day",session.day)).foregroundStyle(PS.tint).lineStyle(StrokeStyle(lineWidth: 15))
                ForEach(list.indices,id:\.self) { i in
                    let item = list[i]
                    PointMark(x:.value("Day",dayOf(item)),y:.value("Amount",amountValue(-item.amount)))
                        .symbolSize(110).foregroundStyle(tone(item.category))
                        .accessibilityLabel(MerchantName.display(item.merchant)).accessibilityValue(signedMoney(item.amount, cur, cents: true))
                }
            }.chartXScale(domain: 0.5...(Double(period.days)+0.5))
            .chartXSelection(value:Binding<Int?>(get:{ session.day },set:{ if let d = $0 { session.day = min(period.days,max(1,d)) } }))
            .chartPlotStyle { $0.risesIn(columns: 12) }.motion(.value, value: session.month).frame(height: 228)
            Spacer(minLength: 0)
            HStack {
                VStack(alignment:.leading) {
                    PulseNote("\(period.label) \(session.day)")
                    PulseFigure(period.observed ? value(selected.reduce(0) { $0-$1.amount }) : "—", PS.amount)
                }
                Spacer()
                if !period.observed { PulseNote("No activity available") }
                else if selected.isEmpty { PulseNote("No recorded purchases") }
                else {
                    Button {
                        rows(selected,"Purchases on \(period.label) \(session.day)")
                    } label: {
                        Label(selected.count == 1 ? MerchantName.display(selected[0].merchant) : "\(selected.count) purchases",systemImage:"list.bullet")
                    }.buttonStyle(PulseAction())
                }
            }.pulseTile()
        }.pulseCard().onChange(of:session.month) { session.day = min(session.day,shownPeriod.days) }
    }
    var dailyCost: Decimal { Decimal(Int(session.extra.rounded())) }
    var forecastChart: some View {
        VStack(alignment:.leading,spacing: Space.x3) {
            PulseHeading("Checking balance ahead", info: "Estimated range including everyday spending and scheduled items.") { show(.today) }
            if let forecast = report.forecast, !forecast.days.isEmpty {
                let points = forecast.days
                let name = report.accounts.first { $0.id == forecast.accountID }?.name ?? "Cash"
                PulseNote(name + ", estimated")
                Chart(points.indices,id:\.self) { i in
                    let day = points[i], test = dailyCost*Decimal(i)
                    AreaMark(x:.value("Date",day.date),yStart:.value("Lower",amountValue(day.balance.lowerBound-test)),yEnd:.value("Upper",amountValue(day.balance.upperBound-test)))
                        .interpolationMethod(.stepEnd).foregroundStyle(PS.sea.opacity(0.21)).accessibilityHidden(true)
                    LineMark(x:.value("Date",day.date),y:.value("Lower",amountValue(day.balance.lowerBound-test)))
                        .interpolationMethod(.stepEnd).foregroundStyle(PS.sea).lineStyle(StrokeStyle(lineWidth:3))
                        .accessibilityLabel(day.date.formatted(.dateTime.month(.wide).day()) + ", estimated")
                        .accessibilityValue(value(day.balance.lowerBound-test) + " to " + value(day.balance.upperBound-test))
                }.chartYScale(domain:.automatic(includesZero:false)).chartPlotStyle { $0.wipesIn() }
                    .chartReadout(points.indices.map { i in
                        let test = dailyCost*Decimal(i)
                        return ChartStop(x: points[i].date, title: points[i].date.formatted(.dateTime.month(.abbreviated).day()) + ", estimated", lines: [
                            .init(name: "High", value: "~" + value(points[i].balance.upperBound-test), color: PS.sea.opacity(0.5)),
                            .init(name: "Low", value: "~" + value(points[i].balance.lowerBound-test), color: PS.sea, y: amountValue(points[i].balance.lowerBound-test))])
                    })
                    .frame(height:197)
                if let low = points.indices.min(by:{ points[$0].balance.lowerBound-dailyCost*Decimal($0) < points[$1].balance.lowerBound-dailyCost*Decimal($1) }) {
                    PulseLegend("Low on "+points[low].date.formatted(.dateTime.month().day()),PS.peach,value(points[low].balance.lowerBound-dailyCost*Decimal(low)))
                }
            } else { PulseNote("Needs a cash account with balance history") }
        }.pulseCard()
    }
    var dailyTrial: some View {
        @Bindable var ui = session
        let days = max(0,(report.forecast?.days.count ?? 1)-1)
        let limit = max(100,ui.extra,amountValue(abs(report.now.flow.netIncome))/15)
        return VStack(alignment:.leading,spacing:Space.x4) {
            PulseHeading("Test a daily change", info: "Extra spending each day from tomorrow, on top of the forecast.") { show(.today) }
            PulseFigure(value(dailyCost))
            Slider(value:$ui.extra,in:0...limit,step:1).accessibilityLabel("Extra daily spending").disabled(days==0)
            Spacer()
            VStack(alignment:.leading,spacing:Space.x2) {
                PulseNote("Added cost over \(days) days")
                PulseFigure(value(Decimal(days)*dailyCost), PS.amount)
            }.pulseTile(PS.panel)
        }.pulseCard(PS.tint)
    }
}
