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
                        TextField("Ticker or name", text: $symbol)
                        TextField("Units", text: $quantity)
                        TextField("Price per unit", text: $price)
                        TextField("Total cost (optional)", text: $cost)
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
                TextField("APR (%)", text: $apr)
                TextField("Minimum payment", text: $minimum)
                TextField("Limit (optional)", text: $limit)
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

private struct RetirementPanel: View {
    let state: AppState
    let report: PulseReport
    @State private var plan = RetirementPanel.blank
    /// The model's own amounts are placeholders, so a new plan starts without any.
    private static var blank: RetirementScenario {
        var plan = RetirementScenario()
        plan.contribution = 0
        plan.spending = 0
        return plan
    }
    private func amount(_ key: WritableKeyPath<RetirementScenario, Decimal?>) -> Binding<Decimal> {
        Binding(get: { plan[keyPath: key] ?? 0 }, set: { plan[keyPath: key] = $0 })
    }
    @State private var result: RetirementScenario.Result?
    @State private var invalid = false
    struct Input: Equatable, Sendable {
        let scenario: RetirementScenario
        let initial: Decimal
    }
    var body: some View {
        let invested = report.investments.reduce(Decimal.zero) { $0 + $1.balance }
        let input = Input(scenario: plan, initial: invested)
        // Without expenses there is nothing for the investments to cover.
        let ready = plan.spending > 0 && (invested > 0 || plan.contribution > 0)
        VStack(alignment: .leading, spacing: Space.x4) {
            PulseHeading("Will my investments last?", info: "Median and middle 80% of simulated paths by year. Monthly returns after fees with month-end deposits or withdrawals. Other income offsets expenses before calculating withdrawal tax. Illustrative only.")
            PulseNote("Starting with \(money(invested, report.currency, cents: true)), in today’s money")
            HStack(spacing: PS.gap) {
                Form {
                    Stepper("Retire in \(plan.years) years", value: $plan.years, in: 1...60)
                    Stepper("Fund \(plan.retirementYears) years", value: $plan.retirementYears, in: 1...50)
                    TextField("Save monthly", value: $plan.contribution, format: .number)
                    TextField("Monthly expenses", value: $plan.spending, format: .number)
                    TextField("Other monthly income after tax", value: amount(\.otherMonthlyIncome), format: .number)
                    TextField("Tax on withdrawals (%)", value: amount(\.withdrawalTaxPercent), format: .number)
                }
                Form {
                    Stepper("Real growth \(plan.growth)%", value: $plan.growth, in: -5...12)
                    Stepper("Volatility \(plan.volatility)%", value: $plan.volatility, in: 0...40)
                    TextField("Annual fees (%)", value: amount(\.feePercent), format: .number)
                    Button("Save scenario") { state.updateRecords { $0.scenarios[report.currency] = plan } }
                        .disabled(result == nil || state.records.scenarios[report.currency] == plan)
                }
            }
            if !ready {
                PulseNote(invested > 0 ? "Enter your monthly expenses to see the projection"
                          : "No investment balance recorded. Enter expenses and savings to start from zero.")
            } else if let result {
                PulseFigure("\(result.successes) of \(result.trials) paths covered all withdrawals", PS.amount)
                Chart {
                    ForEach(result.path) { point in
                        AreaMark(x: .value("Years", point.id), yStart: .value("10th percentile", point.low),
                                 yEnd: .value("90th percentile", point.high)).foregroundStyle(PS.accent.opacity(0.16))
                        LineMark(x: .value("Years", point.id), y: .value("Median", point.middle)).foregroundStyle(PS.accent)
                    }
                    RuleMark(x: .value("Retirement", plan.years)).foregroundStyle(PS.sea)
                        .annotation(position: .top) { Text("Retire").font(PS.small) }
                }.chartPlotStyle { $0.wipesIn() }
                    .chartReadout(result.path.map { point in
                        ChartStop(x: point.id, title: "Year \(point.id), simulated", lines: [
                            .init(name: "90th percentile", value: "~" + axisMoney(Decimal(point.high), report.currency), color: PS.accent.opacity(0.4)),
                            .init(name: "Median", value: "~" + axisMoney(Decimal(point.middle), report.currency), color: PS.accent, y: point.middle),
                            .init(name: "10th percentile", value: "~" + axisMoney(Decimal(point.low), report.currency), color: PS.accent.opacity(0.4))])
                    })
                    .frame(height: 240)
                let drawRate = plan.drawRate ?? 4
                Stepper("Illustrative annual withdrawal rate  \(drawRate)%", value: Binding(get: { drawRate }, set: { plan.drawRate = $0 }), in: 1...10)
                let target = plan.requiredMonthlyWithdrawal * 1200 / Decimal(drawRate)
                let crossing = result.path.first { $0.id <= plan.years && $0.middle >= amountValue(target) }
                let timing = crossing.map { $0.id == 0 ? "Reached at the start" : "Median reaches it in year \($0.id)" } ?? "Median stays below target before retirement"
                PulseNote("Financial independence target  \(money(target, report.currency, cents: true)). \(timing)", info: "Reaching the target does not guarantee the funds will last.")
            } else if invalid { PulseNote("Check your starting balance, savings and withdrawal amounts.") }
            else { ProgressView() }
        }.reportSurface().onAppear { plan = state.records.scenarios[report.currency] ?? Self.blank }
            .task(id: input) {
                result = nil
                invalid = false
                guard ready else { return }
                do {
                    try await Task.sleep(for: .milliseconds(120))
                    let next = try await AppState.background { try input.scenario.simulate(start: input.initial) }
                    try Task.checkCancellation()
                    result = next
                    invalid = next == nil
                } catch {}
            }
    }
}
