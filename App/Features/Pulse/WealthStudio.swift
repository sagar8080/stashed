import Charts
import FinanceCore
import FinanceIntegrations
import SwiftUI

struct WealthStudio<Growth: View>: View {
    let state: AppState
    let report: PulseReport
    @ViewBuilder let growth: () -> Growth
    @State private var tab = 0
    var body: some View {
        PulseTabs(labels: ["Holdings", "Growth", "Debt payoff", "Retirement"], value: $tab)
        switch tab {
        case 0: HoldingsPanel(state: state, report: report)
        case 1: growth()
        case 2: DebtPanel(state: state, report: report)
        default:
            RetirementPanel(state: state, report: report)
                .id(report.currency)
        }
    }
}

private struct HoldingsPanel: View {
    let state: AppState
    let report: PulseReport
    @State private var accountID = ""
    @State private var symbol = ""
    @State private var quantity = ""
    @State private var price = ""
    @State private var cost = ""
    @State private var date = Date.now
    @State private var issue = false
    @State private var editing: String?
    /// The form stays closed until it is wanted.
    @State private var adding = false
    func value(_ amount: Decimal) -> String { money(amount, report.currency, cents: true) }

    var body: some View {
        let accounts = report.investments
        if let account = accounts.first(where: { $0.id == accountID }) ?? accounts.first {
            let positions = state.records.positions.filter { $0.accountID == account.id && $0.currency == report.currency }
                .sorted { $0.value > $1.value }
            let total = positions.reduce(Decimal.zero) { $0 + $1.value }
            VStack(alignment: .leading, spacing: Space.x4) {
                Picker("Investment account", selection: Binding(get: { account.id }, set: { accountID = $0; clear() })) {
                    ForEach(accounts) { Text(state.label(for: $0)).tag($0.id) }
                }.frame(maxWidth: 430)
                HStack {
                    metric("Account balance", value(account.balance))
                    metric("Holdings", value(total))
                    let known = positions.compactMap(\.gain)
                    metric("Unrealized gain or loss", known.isEmpty ? "—" : value(known.reduce(0,+)))
                }
                if state.records.incompleteDetails.contains(account.id) {
                    PulseNote("Some prices are missing or old", info: "Check individual prices and dates before using these totals.")
                }
                if let checked = state.records.detailsAsOf[account.id] {
                    PulseNote("Last holdings update  " + checked.formatted(date: .abbreviated, time: .shortened))
                }
                if total > 0 { PositionMap(positions: positions, currency: report.currency) }
                if !positions.isEmpty {
                    PulseNote("Balance less holdings  \(value(account.balance - total))", info: "Gains cover positions with a known cost only.")
                }
                ForEach(positions) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Text(item.symbol).font(PS.strong)
                            PulseNote("\(item.units.formatted()) × \(item.price.formatted()) / \(item.date.formatted(date: .abbreviated, time: .omitted))")
                        }
                        Spacer()
                        if let gain = item.gain { Text(value(gain)).foregroundStyle(gain < 0 ? PS.loss : PS.gain) }
                        Text(value(item.value)).font(PS.strong)
                        if !item.linked {
                            Button("Edit") {
                                editing = item.id
                                symbol = item.symbol
                                quantity = item.units.formatted(.number.grouping(.never))
                                price = item.price.formatted(.number.grouping(.never))
                                cost = item.basis?.formatted(.number.grouping(.never)) ?? ""
                                date = item.date
                            }
                            Button("Remove") {
                                state.updateRecords { $0.positions.removeAll { $0.id == item.id } }
                                clear()
                            }
                        }
                    }
                }
            }.reportSurface()
            PerformancePanel(state: state, report: report, account: account, positions: positions).id(account.id)
            if let events = state.records.investmentActivity[account.id] {
                ActivityPanel(state: state, events: events, currency: report.currency).id(account.id)
            }
            if !positions.contains(where: \.linked) {
                VStack(alignment: .leading, spacing: Space.x3) {
                    HStack {
                        PulseHeading(editing == nil ? "Add a holding" : "Update holding")
                        if editing == nil {
                            Button(adding ? "Close" : "Add", systemImage: adding ? "xmark" : "plus") { adding.toggle() }
                                .accessibilityIdentifier("holding-add")
                        }
                    }
                    if adding || editing != nil {
                    PulseNote("Latest price in \(report.currency)", info: "Your account balance stays the same.")
                    HStack {
                        TextField("Ticker or name", text: $symbol).accessibilityLabel("Ticker or name")
                        TextField("Units", text: $quantity).accessibilityLabel("Units")
                        TextField("Price per unit", text: $price).accessibilityLabel("Price per unit")
                        TextField("Total cost (optional)", text: $cost).accessibilityLabel("Total cost (optional)")
                    }
                    HStack {
                        DatePicker("Price date", selection: $date, in: ...Date.now, displayedComponents: .date)
                        Spacer()
                        if editing != nil { Button("Cancel") { clear() } }
                        Button("Save holding") { save(account, positions) }.buttonStyle(PulseAction(primary: true))
                    }
                    if issue { PulseNote("Check the name, units, price and cost. Edit an existing holding to change it.") }
                    }
                }.reportSurface()
            }
        } else {
            VStack(alignment: .leading, spacing: Space.x3) {
                PulseHeading("See what you own")
                PulseNote("Add an investment account to track its holdings, market value and unrealized gains.")
                Button("Add data") { state.add() }.buttonStyle(PulseAction(primary: true))
            }.reportSurface()
            // Growth is still useful before the first account is linked.
            RetirementPanel(state: state, report: report).id(report.currency)
        }
    }

    func metric(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading) { PulseNote(label); PulseFigure(text, PS.amount) }.pulseTile()
    }
    func clear() {
        editing = nil
        symbol = ""; quantity = ""; price = ""; cost = ""; issue = false; date = .now
    }
    func save(_ account: FinancialAccount, _ positions: [Position]) {
        guard let units = decimalInput(quantity), let quote = decimalInput(price),
              cost.isEmpty || decimalInput(cost) != nil,
              let item = Position(id: editing ?? UUID().uuidString, accountID: account.id, symbol: symbol,
                                  currency: account.currency, units: units, price: quote, basis: decimalInput(cost), date: date),
              !positions.contains(where: { $0.id != editing && $0.symbol.lowercased() == item.symbol.lowercased() })
        else { issue = true; return }
        if state.updateRecords({ book in
            book.positions.removeAll { $0.id == item.id }
            book.positions.append(item)
        }) { clear() }
    }
}

func decimalInput(_ text: String) -> Decimal? {
    let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
    guard raw.range(of: #"^[0-9]{1,15}(\.[0-9]{1,12})?$"#, options: .regularExpression) != nil else { return nil }
    return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
}

/// Binary treemap. Split the longer axis at the nearest half of remaining value.
private struct PositionMap: View {
    let positions: [Position]
    @State private var selected: String?
    let currency: String
    func tiles(_ range: Range<Int>, _ rect: CGRect) -> [CGRect] {
        guard range.count > 1 else { return [rect] }
        let sum = range.reduce(0.0) { $0 + amountValue(positions[$1].value) }
        var part = 0.0, split = range.lowerBound
        while split < range.upperBound - 1 && part < sum / 2 {
            part += amountValue(positions[split].value)
            split += 1
        }
        let wide = rect.width > rect.height
        let cut = rect.divided(atDistance: (wide ? rect.width : rect.height) * part / sum, from: wide ? .minXEdge : .minYEdge)
        return tiles(range.lowerBound..<split, cut.slice) + tiles(split..<range.upperBound, cut.remainder)
    }
    var body: some View {
        if let item = positions.first(where: { $0.id == selected }) ?? positions.first {
            let total = positions.reduce(Decimal.zero) { $0 + $1.value }
            if total > 0 {
                PulseNote(item.symbol + "   " + (item.value / total).formatted(.percent.precision(.fractionLength(1))) + " of listed holdings   " + money(item.value, currency, cents: true))
            }
        }
        GeometryReader { geo in
            let range = 0..<positions.prefix(while: { $0.value > 0 }).count
            let frames = tiles(range, CGRect(origin: .zero, size: geo.size))
            ForEach(range, id: \.self) { i in
                let frame = frames[i], item = positions[i]
                let label = item.symbol + "  " + money(item.value, currency, cents: true)
                RoundedRectangle(cornerRadius: 10).fill(PS.series(i).opacity(0.25))
                    .overlay { if frame.width > 65 && frame.height > 28 { Text(item.symbol).font(PS.strong).lineLimit(1).padding(Space.x1) } }
                    .frame(width: max(0, frame.width - 3), height: max(0, frame.height - 3))
                    .opacity(selected == nil || selected == item.id ? 1 : 0.6)
                    .onTapGesture { selected = selected == item.id ? nil : item.id }
                    .position(x: frame.midX, y: frame.midY).help(label).accessibilityLabel(label)
                    .accessibilityAddTraits(.isButton).accessibilityAction { selected = item.id }
            }
        }.frame(height: 180)
    }
}

private struct ActivityPanel: View {
    let state: AppState
    @State private var count = 50
    let events: [InvestmentEvent]
    let currency: String
    @State private var expanded = false
    var body: some View {
        let list = events.filter { $0.currency == currency }.sorted { $0.date > $1.date }
        let dividends = list.filter { $0.name == "dividend" }.reduce(Decimal.zero) { $0 + $1.cash }
        VStack(alignment: .leading, spacing: Space.x3) {
            PulseHeading("Investment activity", info: "Last 365 days at the most recent activity sync. Cash movements are shown separately from your spending.")
            PulseFigure(money(dividends, currency, cents: true) + " in cash dividends", PS.amount)
            DisclosureGroup("Recent trades and distributions", isExpanded: $expanded) {
                let sales = list.filter { $0.kind == "sell" && $0.cash >= 0 }
                let gains = sales.compactMap { event in state.records.saleBasis[event.id].map { event.cash - $0 } }
                if !sales.isEmpty {
                    PulseNote("Realized gain on \(gains.count) of \(sales.count) sales with confirmed cost  " + (gains.isEmpty ? "—" : money(gains.reduce(0,+), currency, cents: true)))
                }
                ForEach(list.prefix(count)) { event in
                    HStack {
                        Text(event.date.formatted(date: .abbreviated, time: .omitted)).font(PS.small)
                        if let symbol = event.symbol { Text(symbol).font(PS.strong) }
                        Text(event.name.replacingOccurrences(of: "_", with: " ").capitalized)
                        Spacer()
                        if event.kind == "sell", event.cash >= 0 { SaleCost(state: state, event: event) }
                        Text(money(event.cash, currency, cents: true)).monospacedDigit()
                    }
                }
                if list.count > count { Button("Show more") { count += 50 } }
            }
        }.reportSurface()
    }
}

private struct DebtPanel: View {
    let state: AppState
    let report: PulseReport
    @State private var editing: FinancialAccount?
    @State private var extra = 0.0
    @State private var plans = [PayoffPlan]()
    struct Input: Equatable, Sendable {
        let debts: [Debt]
        let payment: Decimal
        let date: Date
    }
    func value(_ amount: Decimal) -> String { money(amount, report.currency, cents: true) }
    var body: some View {
        let accounts = report.accounts.filter { [.loan,.credit].contains($0.kind) && $0.balance < 0 }
        let debts = DebtPlanner.debts(in: LedgerSnapshot(accounts: accounts), terms: state.records.debts)
        let payment = debts.reduce(Decimal(extra)) { $0 + $1.minimumPayment }
        let input = Input(debts: debts, payment: payment, date: report.query.end)
        VStack(alignment: .leading, spacing: Space.x4) {
            PulseHeading("Outstanding balances")
            if accounts.isEmpty { PulseNote("No outstanding card or loan balance reported in \(report.currency).") }
            ForEach(accounts) { account in
                let debt = debts.first { $0.id == account.id }
                HStack {
                    VStack(alignment: .leading) {
                        Text(state.label(for: account)).font(PS.strong)
                        if let debt { PulseNote("\(debt.apr.formatted())% APR / \(value(debt.minimumPayment)) minimum") }
                    }
                    Spacer()
                    if let utilization = debt?.utilization {
                        Gauge(value: min(1, amountValue(utilization))) { Text("Credit used") }
                            currentValueLabel: { Text(utilization.formatted(.percent.precision(.fractionLength(0)))) }
                            .frame(width: 150)
                    }
                    PulseFigure(value(-account.balance), PS.amount)
                    Button(debt == nil ? "Add terms" : "Edit") { editing = account }
                }
            }
        }.reportSurface().sheet(item: $editing) { account in
            DebtEditor(state: state, account: account, terms: state.records.debts.first { $0.accountID == account.id })
        }
        if !debts.isEmpty {
            VStack(alignment: .leading, spacing: Space.x4) {
                PulseHeading("Compare repayment plans", info: "Assumes monthly interest, fixed minimums and no new charges. Extra payments apply to the two priority plans.")
                if debts.count < accounts.count { PulseNote("Only \(debts.count) of \(accounts.count) balances have payment terms.") }
                HStack {
                    Text("Extra each month")
                    Slider(value: $extra, in: 0...2000, step: 25)
                    Text(value(Decimal(extra))).font(PS.strong)
                }
                if !plans.isEmpty {
                    Chart {
                        ForEach(plans, id: \.strategy) { plan in
                            ForEach(plan.balances.indices, id: \.self) { i in
                                LineMark(x: .value("Month", i + 1), y: .value("Remaining", amountValue(plan.balances[i])))
                                    .foregroundStyle(by: .value("Strategy", label(plan)))
                            }
                        }
                    }.chartForegroundStyleScale(range: [PS.slate,PS.accent,PS.sea]).chartPlotStyle { $0.wipesIn() }
                        .chartReadout((plans.map(\.balances.count).max().map { Array(0..<$0) } ?? []).map { i in
                            ChartStop(x: i + 1, title: "Month \(i + 1)", lines: plans.indices.compactMap { k in
                                guard plans[k].balances.indices.contains(i) else { return nil }
                                return .init(name: label(plans[k]), value: value(plans[k].balances[i]), color: [PS.slate, PS.accent, PS.sea][k % 3], y: amountValue(plans[k].balances[i]))
                            })
                        })
                        .motion(.value, value: extra).frame(height: 210)
                    HStack {
                        ForEach(plans, id: \.strategy) { plan in
                            VStack(alignment: .leading, spacing: Space.x2) {
                                Text(label(plan)).font(PS.strong)
                                if let months = plan.months {
                                    PulseFigure("\(months) mo", PS.amount)
                                    PulseNote(value(plan.totalInterest) + " interest")
                                } else { PulseNote("Won’t clear within 50 years") }
                            }.pulseTile()
                        }
                    }
                }
            }.reportSurface()
        }
        Color.clear.frame(height: 0).task(id: input) {
            plans = []
            guard !input.debts.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = try await AppState.background {
                    DebtPlanner.compare(input.debts, monthlyPayment: input.payment, from: input.date)
                }
                try Task.checkCancellation()
                plans = result
            } catch {}
        }
    }
    func label(_ plan: PayoffPlan) -> String {
        switch plan.strategy {
        case .minimums: "Minimums"
        case .avalanche: "Highest rate first"
        case .snowball: "Smallest first"
        }
    }
}

private struct DebtEditor: View {
    let state: AppState
    let account: FinancialAccount
    let terms: DebtTerms?
    @Environment(\.dismiss) private var dismiss
    @State private var apr = ""
    @State private var minimum = ""
    @State private var limit = ""
    @State private var invalid = false
    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            PulseHeading(account.name)
            Form {
                TextField("APR (%)", text: $apr).accessibilityLabel("APR (%)")
                TextField("Minimum payment", text: $minimum).accessibilityLabel("Minimum payment")
                TextField("Limit (optional)", text: $limit).accessibilityLabel("Limit (optional)")
            }
            if invalid { PulseNote("Enter an APR from 0 to 100 and valid amounts in \(account.currency).") }
            HStack {
                if terms != nil { Button("Remove terms") { state.removeDebtTerms(accountID: account.id); dismiss() } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let rate = decimalInput(apr), let payment = decimalInput(minimum),
                          CurrencyPrecision.isExact(payment, currency: account.currency),
                          limit.isEmpty || decimalInput(limit).map({ CurrencyPrecision.isExact($0, currency: account.currency) }) == true,
                          state.setDebtTerms(DebtTerms(accountID: account.id, apr: rate, minimumPayment: payment,
                                                       creditLimit: decimalInput(limit), dueDay: terms?.dueDay))
                    else { invalid = true; return }
                    dismiss()
                }.buttonStyle(PulseAction(primary: true))
            }
        }.padding(PS.inset).frame(width: 440).onAppear {
            apr = terms?.apr.formatted(.number.grouping(.never)) ?? ""
            minimum = terms?.minimumPayment.formatted(.number.grouping(.never)) ?? ""
            limit = terms?.creditLimit?.formatted(.number.grouping(.never)) ?? ""
        }
    }
}

struct RetirementPanel: View {
    let state: AppState
    let report: PulseReport
    @State private var plan = RetirementPanel.blank
    /// The last answer and what it answers, so the picture stays up while a slider moves.
    @State private var shown: (input: Input, result: RetirementScenario.Result?)?

    /// A new plan starts from long-run averages and without any amounts, which only the person knows.
    private static var blank: RetirementScenario {
        var plan = RetirementScenario.standard
        plan.contribution = 0
        plan.spending = 0
        return plan
    }
    struct Input: Equatable, Sendable {
        let scenario: RetirementScenario
        let initial: Decimal
    }

    private var currency: String { report.currency }

    var body: some View {
        let invested = report.investments.reduce(Decimal.zero) { $0 + $1.balance }
        // The withdrawal rate only sets a target, so it isn't part of the question.
        var asked = plan
        let _ = asked.drawRate = nil
        let input = Input(scenario: asked, initial: invested)
        // Without expenses there is nothing for the investments to cover.
        let ready = plan.spending > 0
        VStack(alignment: .leading, spacing: Space.x5) {
            HStack(alignment: .firstTextBaseline) {
                PulseHeading("Will my investments last?", info: "Your plan played out 1,000 times. Each month’s return is drawn at random around the average you set. Amounts are in today’s money, after fees. Other income pays for expenses first. Real markets can do worse than any of these, and this is not advice.")
                Spacer()
                Button("Save scenario") { state.updateRecords { $0.scenarios[currency] = plan } }
                    .disabled(shown?.result == nil || state.records.scenarios[currency] == plan).accessibilityIdentifier("retirement-save")
            }
            if invested > 0 { PulseNote("Starting with \(money(invested, currency)) invested today") }
            if !ready {
                PulseNote(invested > 0 ? "Set your monthly expenses to see the odds." : "No investment balance on record. Set your expenses and savings to start from zero.")
            } else if let shown {
                if let result = shown.result {
                    outcome(result, plan: shown.input.scenario, invested: shown.input.initial).opacity(shown.input == input ? 1 : 0.6)
                } else { PulseNote("These amounts can’t be simulated. Check savings, expenses and tax.") }
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 240) }
            Rule()
            controls
        }.reportSurface()
            .onAppear { plan = state.records.scenarios[currency] ?? Self.blank }
            .task(id: input) {
                guard ready else { shown = nil; return }
                do {
                    try await Task.sleep(for: .milliseconds(40))
                    let next = try await AppState.background { try input.scenario.simulate(start: input.initial) }
                    try Task.checkCancellation()
                    shown = (input, next)
                } catch {}
            }
    }

    // MARK: The answer

    @ViewBuilder private func outcome(_ result: RetirementScenario.Result, plan shownPlan: RetirementScenario, invested: Decimal) -> some View {
        let end = shownPlan.years + shownPlan.retirementYears
        VStack(alignment: .leading, spacing: Space.x1) {
            HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                Text(result.odds.sentenceText).font(.role(.display))
                Text("of simulated futures cover all \(shownPlan.retirementYears) years").foregroundStyle(Color.textSecondary)
            }.accessibilityElement(children: .combine).accessibilityIdentifier("retirement-odds")
            Text(result.steadyRunsOut.map { "If every year were average, the money would run out in year \($0)." }
                 ?? "If every year were average, ~\(axisMoney(Decimal(result.path[end].steady), currency)) would be left.")
                .foregroundStyle(Color.textSecondary).accessibilityIdentifier("retirement-steady")
        }
        Chart {
            ForEach(result.path) { point in
                AreaMark(x: .value("Years", point.id), yStart: .value("Low", point.low), yEnd: .value("High", point.high))
                    .foregroundStyle(PS.accent.opacity(0.16))
            }
            ForEach(result.path) { point in
                LineMark(x: .value("Years", point.id), y: .value("Amount", point.middle), series: .value("Line", "Middle"))
                    .foregroundStyle(PS.accent).lineStyle(.init(lineWidth: 2.5))
            }
            ForEach(result.path) { point in
                LineMark(x: .value("Years", point.id), y: .value("Amount", point.steady), series: .value("Line", "Average"))
                    .foregroundStyle(Color.textSecondary).lineStyle(.init(lineWidth: 1.5, dash: [5, 4]))
            }
            RuleMark(x: .value("Retirement", shownPlan.years)).foregroundStyle(PS.sea)
                .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { Text("Retire").font(.role(.caption)) }
        }
        .chartXScale(domain: 0...end)
        .chartYAxis { AxisMarks(position: .leading) { value in
            AxisGridLine().foregroundStyle(Color.rule)
            AxisValueLabel { if let amount = value.as(Double.self) { Text(axisMoney(Decimal(amount), currency)) } }
        } }
        .chartXAxis { AxisMarks { value in AxisValueLabel { if let year = value.as(Int.self) { Text(year == 0 ? "Today" : "Year \(year)") } } } }
        .chartPlotStyle { $0.wipesIn() }
        .chartReadout(result.path.map { point in
            ChartStop(x: point.id, title: point.id == 0 ? "Today" : "Year \(point.id), simulated", lines: [
                .init(name: "1 in 10 above", value: "~" + axisMoney(Decimal(point.high), currency), color: PS.accent.opacity(0.4)),
                .init(name: "Middle", value: "~" + axisMoney(Decimal(point.middle), currency), color: PS.accent, y: point.middle),
                .init(name: "1 in 10 below", value: "~" + axisMoney(Decimal(point.low), currency), color: PS.accent.opacity(0.4)),
                .init(name: "Every year average", value: "~" + axisMoney(Decimal(point.steady), currency), color: .textSecondary)])
        })
        .frame(height: 240)
        .accessibilityLabel("Simulated balance by year")
        .accessibilityValue("At retirement, 8 in 10 futures hold ~\(axisMoney(Decimal(result.path[shownPlan.years].low), currency)) to ~\(axisMoney(Decimal(result.path[shownPlan.years].high), currency))")
        HStack(spacing: Space.x4) {
            ChartKey("8 in 10 futures") { RoundedRectangle(cornerRadius: Radius.inner).fill(PS.accent.opacity(0.16)).frame(width: 18, height: 10) }
            ChartKey("Middle future") { Rectangle().fill(PS.accent).frame(width: 18, height: 2.5) }
            ChartKey("Every year average") { HStack(spacing: Space.half) { ForEach(0..<3) { _ in Rectangle().fill(Color.textSecondary).frame(width: 4, height: 1.5) } } }
        }.accessibilityHidden(true)
        independence(result, plan: shownPlan)
    }

    private func independence(_ result: RetirementScenario.Result, plan shownPlan: RetirementScenario) -> some View {
        let drawRate = plan.drawRate ?? 4
        let target = shownPlan.requiredMonthlyWithdrawal * 1200 / Decimal(drawRate)
        let crossing = result.path.first { $0.id <= shownPlan.years && $0.middle >= amountValue(target) }
        let timing = crossing.map { $0.id == 0 ? "You are there today." : "The middle future gets there in ~\($0.id) years." } ?? "The middle future doesn’t get there before you retire."
        return HStack {
            PulseNote("\(money(target, currency)) pays for this at \(drawRate)% a year. \(timing)", info: "What you would need invested if you took this share out each year. Reaching it does not guarantee the money lasts.")
            Spacer(minLength: Space.x2)
            Stepper("Yearly withdrawal rate", value: Binding(get: { drawRate }, set: { plan.drawRate = $0 }), in: 1...10).labelsHidden()
                .accessibilityValue("\(drawRate)%")
        }
    }

    // MARK: What it rests on

    private var controls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: Space.x8, alignment: .topLeading)], alignment: .leading, spacing: Space.x4) {
            stepper("Save each month", \.contribution, step: 50, id: "retirement-saving")
            stepper("Spend each month once retired", \.spending, step: 100, id: "retirement-spending")
            stepper("Other monthly income after tax", \.otherIncome, step: 100, id: "retirement-income")
            percent("Tax on withdrawals", \.withdrawalTax, 0...50, 1, id: "retirement-tax")
            years("Retire in", \.years, 1...60, id: "retirement-years")
            years("Make it last", \.retirementYears, 1...50, id: "retirement-length")
            percent("Average return a year", \.averageReturn, -5...15, 0.5, id: "retirement-return")
            percent("How much it varies", \.variation, 0...40, 1, id: "retirement-variation")
            percent("Inflation", \.inflation, 0...10, 0.1, id: "retirement-inflation")
            percent("Yearly fees", \.fees, 0...3, 0.05, id: "retirement-fees")
            basis
        }
    }

    @ViewBuilder private var basis: some View {
        let standard = RetirementScenario.standard
        let usual = plan.averageReturn == standard.averageReturn && plan.variation == standard.variation && plan.inflation == standard.inflation
        VStack(alignment: .leading, spacing: Space.x1) {
            HStack(spacing: Space.half) {
                Text(usual ? "Return, variation and inflation are long-run US averages." : "Return, variation and inflation are your own.").foregroundStyle(Color.textSecondary)
                InfoSign("60% US shares and 40% ten-year Treasury bonds returned 9.0% a year on average from 1928 to 2025, give or take 12.1% in a typical year, with 3.1% inflation. Worked out from Aswath Damodaran, NYU Stern, Historical Returns on Stocks, Bonds and Bills, read December 22, 2026. Your own mix may behave differently.", about: "these averages")
            }
            if !usual {
                Button("Use long-run averages") {
                    plan.averageReturn = standard.averageReturn
                    plan.variation = standard.variation
                    plan.inflation = standard.inflation
                }.buttonStyle(TextLink()).accessibilityIdentifier("retirement-averages")
            }
        }
    }

    private func stepper(_ label: String, _ key: WritableKeyPath<RetirementScenario, Decimal>, step: Decimal, id: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Color.textSecondary)
            Spacer(minLength: Space.x2)
            AmountStepper(label: label, value: plan[keyPath: key], currency: currency, step: step, allowsZero: true, identifier: id) { plan[keyPath: key] = $0; return true }
        }
    }
    private func years(_ label: String, _ key: WritableKeyPath<RetirementScenario, Int>, _ range: ClosedRange<Double>, id: String) -> some View {
        AssumptionSlider(label: label, value: Decimal(plan[keyPath: key]), range: range, step: 1, identifier: id,
                         words: { AppState.count(NSDecimalNumber(decimal: $0).intValue, "year") }) { plan[keyPath: key] = NSDecimalNumber(decimal: $0).intValue }
    }
    private func percent(_ label: String, _ key: WritableKeyPath<RetirementScenario, Decimal>, _ range: ClosedRange<Double>, _ step: Double, id: String) -> some View {
        AssumptionSlider(label: label, value: plan[keyPath: key], range: range, step: step, identifier: id, words: { $0.formatted() + "%" }) { plan[keyPath: key] = $0 }
    }
}

private extension RetirementScenario {
    var otherIncome: Decimal { get { otherMonthlyIncome ?? 0 } set { otherMonthlyIncome = newValue } }
    var fees: Decimal { get { feePercent ?? 0 } set { feePercent = newValue } }
    var withdrawalTax: Decimal { get { withdrawalTaxPercent ?? 0 } set { withdrawalTaxPercent = newValue } }
}
