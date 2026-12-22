import FinanceCore
import SwiftUI
import Charts

struct OverviewView: View {
    let state: AppState
    @Binding var section: OverviewSection
    @Binding var jump: OverviewJump?
    @State private var anchorMonth: Date?
    @State private var report: OverviewReport?
    @State private var loaded: Request?
    @State private var movement = false
    @State private var selection: CashFlowBranch?
    @State private var scope = OverviewLedgerScope.month
    @State private var ledgerExpanded = false
    @State private var contentWidth: CGFloat = 1000

    private struct Request: Hashable {
        var allTime: Bool
        var revision: UInt64
        var currency: String
        var windowEnd: Date
        var connectedSince: [String: Date]
        var today: Date
    }

    private var calendar: Calendar { .current }
    private func month(_ date: Date) -> Date {
        calendar.dateInterval(of: .month, for: date)!.start
    }
    private var allTime: Bool { !state.overviewMonthly }
    private var selectedMonth: Date { month(allTime ? state.reference : state.selectionDate) }
    private var request: Request {
        let anchor = allTime ? month(state.reference) : anchorMonth ?? month(state.reference)
        let first = calendar.date(byAdding: .month, value: -5, to: anchor) ?? anchor
        let end = (first...anchor).contains(selectedMonth) ? anchor : selectedMonth
        return Request(allTime: allTime, revision: state.ledgerRevision, currency: state.currency, windowEnd: end, connectedSince: state.bankHistoryStart,
                       today: calendar.startOfDay(for: state.reference))
    }

    var body: some View {
        let query = request
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Measure the proposed column independently of the cards and charts
                    // that change their own layout at different widths.
                    Color.clear.frame(height: 0)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: {
                            if $0 > 0 { contentWidth = $0 }
                        }
                    if state.snapshot.accounts.isEmpty {
                        firstAccount
                    } else if let report, loaded == query,
                       let period = report.months.first(where: { $0.date == selectedMonth }),
                       let flow = report.lifetime ?? report.cashFlows[selectedMonth],
                       let transfers = report.transferDetails[selectedMonth] {
                        if let warning = state.bankWarning(currency: state.currency, month: allTime ? nil : selectedMonth) {
                            AttentionRow("Bank", title: warning, brief: "Totals may be missing recent entries.", urgent: true) {
                                Button("Check bank activity") { state.add(.plaid) }
                            }.padding(.top, Space.x3)
                        }
                        if state.personalReady, state.plaid?.banks.contains(where: {
                            $0.connected && $0.lastSync != nil && $0.needsCategoryRefresh
                        }) == true {
                            HStack(spacing: Space.x3) {
                                Label(state.plaidCatchUpPending ? "Checking for earlier history and categories…" : "Earlier categories need a Plaid update.",
                                      systemImage: "arrow.triangle.2.circlepath")
                                    .foregroundStyle(Color.textSecondary)
                                Spacer()
                                Button("Manage Plaid") { state.add(.plaid) }
                                    .accessibilityIdentifier("overview-refresh-plaid")
                            }.font(.role(.body)).padding(.bottom, Space.x3)
                        }
                        masthead(period, flow: flow, report: report).id(OverviewSection.top)
                        if !allTime, let details = report.incomeDetails[selectedMonth], !details.lines.isEmpty {
                            incomeBreakdown(details, flow: flow).padding(.top, Space.x3)
                        }
                        LedgerHealthView(state: state).padding(.vertical, Space.x3)
                        if let financial = report.financial[selectedMonth] {
                            StatementCoverageView(report: financial, names: report.accountNames, coverage: state.plaidCoverage,
                                                  inspect: { openLedger($0, proxy: proxy) },
                                                  review: { state.destination = .review },
                                                  openPlaid: { state.add(.plaid) }, add: { state.add(.file) })
                            #if DEBUG
                            if ProcessInfo.processInfo.arguments.contains("-compareReports") {
                                ReportComparison(state: state, report: financial).id(financial.scope)
                            }
                            #endif
                        }
                        if allTime {
                            OverviewHighlights(trend: report.trend, flow: flow, wide: contentWidth >= 960,
                                               openMonth: { date in
                                state.showOverview(month: date)
                                proxy.scrollTo(OverviewSection.top, anchor: .top)
                            }, inspect: { branch in
                                openLedger(.flow(branch, nil), proxy: proxy)
                            }, openWorth: {
                                state.selectionDate = state.reference
                                state.destination = .accounts
                            })
                            .padding(.top, Space.x5).id(OverviewSection.balance)
                        }
                        let partial = report.priorToDate.flatMap { $0.month == selectedMonth ? $0 : nil }
                        let prior = partial?.flow ?? calendar.date(byAdding: .month, value: -1, to: selectedMonth).flatMap { report.cashFlows[$0] }
                        let financial = report.financial[selectedMonth]
                        VStack(alignment: .leading, spacing: Space.x3) {
                            if financial != nil {
                                Picker("Cash flow view", selection: $movement) {
                                    Text("Income & spending").tag(false)
                                    Text("Money movement").tag(true)
                                }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("flow-mode")
                            }
                            if movement, let financial {
                                MovementRoutes(report: financial, names: report.accountNames) { id in
                                    openLedger(.route(id), proxy: proxy)
                                }
                            } else {
                                CashFlowView(flow: flow, width: contentWidth, previous: prior?.postings.isEmpty == false ? prior : nil,
                                     previousLabel: partial.map { "vs. " + $0.start.formatted(.dateTime.month(.abbreviated).day())
                                         + "\u{2013}" + $0.through.formatted(.dateTime.day()) }
                                         ?? "vs. " + (calendar.date(byAdding: .month, value: -1, to: selectedMonth) ?? selectedMonth).formatted(.dateTime.month(.wide)),
                                     selection: $selection, transfers: transfers,
                                     showTransfer: { openLedger(.transfer($0), proxy: proxy) }) { branch, merchant in
                                    selection = branch
                                    openLedger(.flow(branch, merchant), proxy: proxy)
                                }
                                .id(query).id(selectedMonth)
                            }
                        }
                        .padding(.top, Space.x6).id(OverviewSection.flow)
                        if let comparison = report.comparisons[selectedMonth] {
                            BalanceCheckView(flow: flow, comparison: comparison, report: report.financial[selectedMonth], reviewTransfers: {
                                movement = false
                                selection = .netTransfers
                                section = .flow
                                proxy.scrollTo(OverviewSection.flow, anchor: .top)
                            }) { next in
                                openLedger(next, proxy: proxy)
                            }
                            .padding(.vertical, Space.x5)
                        }
                        // A forecast is about now, so it shows on the current month only.
                        if selectedMonth == month(query.today), state.reviewIsPrepared {
                            PaydayView(state: state)
                        }
                        if !allTime {
                            TodayInsights(state: state, wide: contentWidth >= 860, period: (month: state.selectionDate, end: state.periodEnd)).padding(.bottom, Space.x6)
                            BalanceMovementView(months: report.months, selectedMonth: selectedMonth, currency: state.currency,
                                                availableWidth: contentWidth,
                                                onSelectMonth: { state.selectionDate = $0 },
                                                onShowDay: { openLedger(.day($0), proxy: proxy) },
                                                accountNames: report.accountNames,
                                                onDayChange: { if case .day = scope { scope = .day($0) } })
                            .id(OverviewSection.balance)
                        }
                        let rows = scope.entries(in: report, month: period)
                        OverviewLedgerView(state: state, rows: rows, accounts: report.accountNames,
                                           label: ledgerLabel, expanded: $ledgerExpanded, filtered: scope != .month, allTime: allTime,
                                           showFullMonth: { scope = .month })
                        .reportSurface().padding(.top, Space.x3).id(OverviewSection.ledger)
                    } else {
                        ProgressView("Preparing overview").frame(maxWidth: .infinity).padding(Space.x12)
                    }
                }
                .padding(.horizontal, Metrics.screenInset).padding(.bottom, Space.x6)
                .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset).frame(maxWidth: .infinity)
            }
            .task(id: query) {
                guard !state.snapshot.accounts.isEmpty else { report = nil; loaded = nil; return }
                let ledger = state.snapshot, hidden = state.hiddenTransactions, cal = calendar, journal = state.journal
                let cutoff = min(state.throughToday, cal.dateInterval(of: .month, for: query.windowEnd)!.end.previousLedgerInstant)
                let covered = state.recordsThrough
                let raw = state.rawSnapshot
                guard let result = try? await state.screenReport(for: query, build: {
                    OverviewReport(snapshot: ledger, currency: query.currency, ending: cutoff, covered: covered, calendar: cal,
                                   allTime: query.allTime, hidden: hidden, journal: journal, revision: query.revision,
                                   raw: raw, connectedSince: query.connectedSince)
                }), !Task.isCancelled, state.isReady, !state.isLocked, query == request else { return }
                anchorMonth = query.windowEnd
                report = result
                loaded = query
                if let jump { perform(jump, proxy: proxy) }
            }
            .onChange(of: jump) { _, next in if let next, loaded == query { perform(next, proxy: proxy) } }
            .onChange(of: selection) { _, next in
                if case .flow(let old, _) = scope, let next, next != old { scope = .flow(next, nil) }
            }
            .onChange(of: allTime) { selection = nil; scope = .month; ledgerExpanded = false; section = .top }
            .onChange(of: selectedMonth) { selection = nil; scope = .month }
            .onChange(of: state.currency) { selection = nil; scope = .month; ledgerExpanded = false }
            .onChange(of: state.overlay.privateMerchants) { scope = .month; ledgerExpanded = false }
        }
    }

    private var firstAccount: some View {
        EmptyMessage(symbol: "building.columns", title: "Your first account",
                     detail: "Connect a bank or import a statement to see your cash flow. You can also record an account balance yourself.", scene: .harbour) {
            HStack {
                Button("Connect SimpleFIN") { state.add(.bank) }.buttonStyle(PulseAction(primary: true))
                Button("Import a statement") { state.add(.file) }
                Button("Add a balance") { state.add(.manual) }
            }
        }
    }

    private func masthead(_ period: BalanceBridgeMonth, flow: MonthlyCashFlow, report: OverviewReport) -> some View {
        let cards = OverviewCards(period: period, flow: flow, report: report, state: state, calendar: calendar)
        let worth = linked(cards.worth, flow: nil)
        let income = linked(cards.income, flow: .income)
        let spending = linked(cards.spending, flow: .spending)
        let net = linked(cards.net, flow: .all)
        return VStack(alignment: .leading, spacing: Space.x5) {
            ScreenHeader("Overview", subtitle: allTime ? "Everything recorded" : "One month at a time") {
                if !allTime, !flow.transactions.isEmpty, let end = calendar.dateInterval(of: .month, for: selectedMonth)?.end, end <= state.reference {
                    Button("Month in review") { state.monthReview = ReviewedMonth(date: selectedMonth) }.accessibilityIdentifier("overview-month-review")
                }
                PeriodControl(month: Binding(get: { state.selectionDate }, set: { state.selectionDate = $0 }), months: state.months, latest: state.reference,
                              allTime: Binding(get: { !state.overviewMonthly }, set: { state.overviewMonthly = !$0 }), identifier: "overview-month")
            }
            coverage(flow, report: report)
            Group {
                if contentWidth >= 820 {
                    // Net worth takes about a third, the three flows share the rest.
                    HStack(alignment: .top, spacing: Space.x3) {
                        worth.frame(width: min(380, max(250, contentWidth * 0.31)))
                        income
                        spending
                        net
                    }
                } else {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        worth
                        HStack(alignment: .top, spacing: Space.x3) { income; spending; net }
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Space.x6).padding(.bottom, Space.x2)
    }

    private func incomeBreakdown(_ details: OverviewReport.IncomeDetails, flow: MonthlyCashFlow) -> some View {
        let month = selectedMonth.formatted(.dateTime.month(.wide).year())
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: Space.x2) {
                ForEach([true, false], id: \.self) { included in
                    let lines = details.lines.filter { $0.id.included == included }
                    if !lines.isEmpty {
                        Rule()
                        Caption(included ? "Counted in income" : "Other credits excluded from income")
                        ForEach(lines) { line in
                            Button {
                                let selection = LedgerSelection(label: line.id.rawValue + ", " + month, rows: line.rows)
                                state.openLedger(month: selectedMonth, selection: selection)
                            } label: {
                                HStack(spacing: Space.x2) {
                                    Text(line.id.rawValue)
                                    Caption("(\(line.rows.count))")
                                    Spacer()
                                    Text(money(line.amount, state.currency, cents: true)).monospacedDigit()
                                    Image(systemName: "chevron.right").foregroundStyle(Color.textSecondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.pressable)
                        }
                    }
                }
            }.padding(.top, Space.x2)
        } label: {
            HStack(spacing: Space.x3) {
                Text("Income details").font(.role(.bodyStrong))
                Caption(details.deposits == 1 ? "1 deposit" : "\(details.deposits) deposits")
                Spacer()
                if details.lines.contains(where: { $0.id == .possiblePay }) {
                    Label("Check possible pay", systemImage: "questionmark.circle")
                        .font(.role(.caption)).foregroundStyle(Color.attention)
                }
                if details.lines.contains(where: { $0.id.included }) {
                    Text(money(flow.netIncome, state.currency, cents: true)).monospacedDigit()
                }
            }
        }.font(.role(.body)).accessibilityIdentifier("overview-income-details")
    }

    private func coverage(_ flow: MonthlyCashFlow, report: OverviewReport) -> CoverageNote {
        let active = Set(flow.postings.map(\.accountID))
        let dates = flow.postings.map(\.date)
        guard let first = dates.min(), let last = dates.max() else { return CoverageNote("No posted activity in this period", incomplete: true) }
        let quiet = report.accounts.filter { !active.contains($0.id) }
        return CoverageNote(accounts: report.accounts.count - quiet.count, of: report.accounts.count, from: first, through: last,
                            leftOut: quiet.isEmpty ? [] : ["no posted activity from " + ListFormatter.localizedString(byJoining: quiet.map(\.name))])
    }

    private func linked(_ card: StatCard, flow: CashFlowFilter?) -> some View {
        Button {
            if let flow { state.openLedger(month: selectedMonth, flow: flow, allTime: allTime) }
            else { state.selectionDate = selectedMonth; state.destination = .accounts }
        } label: { card }
        .buttonStyle(.row)
        .accessibilityIdentifier(card.identifier ?? "")
        .accessibilityHint(flow == nil ? "Open net worth details" : "Open the posted entries in this total")
    }

    private var ledgerLabel: String {
        let date = allTime ? "All Time" : selectedMonth.formatted(.dateTime.month(.wide).year())
        switch scope {
        case .excluded: return "Outside income and spending, " + date
        case .excludedIn: return "Excluded inflows, " + date
        case .excludedOut: return "Excluded outflows, " + date
        case .unmatched: return "Unmatched transfers, " + date
        case .route: return "Transfer details, including related posting dates"
        case .month: return date
        case .transfer(let id):
            let group = report?.transferDetails[selectedMonth]?.group(id)
            return [group?.title, group?.detail, date].compactMap { $0 }.joined(separator: ", ")
        case .earlier: return "After the prior balance, before " + date
        case .outside: return "Outside balance dates, " + date
        case .account(let id): return (report?.accountNames[id] ?? "Account") + ", " + date
        case .flow(let branch, let merchant):
            let title = branch == .saved || branch == .drawdown ? "Cash flow" : branch.title
            return [merchant?.name, title, date].compactMap { $0 }.joined(separator: ", ")
        case .day(let day): return day.formatted(.dateTime.month(.wide).day().year())
        }
    }

    private func openLedger(_ next: OverviewLedgerScope, proxy: ScrollViewProxy) {
        scope = next
        ledgerExpanded = true
        section = .ledger
        Task { @MainActor in await Task.yield(); proxy.scrollTo(OverviewSection.ledger, anchor: .top) }
    }

    private func perform(_ command: OverviewJump, proxy: ScrollViewProxy) {
        if command.section == .ledger { openLedger(.month, proxy: proxy) }
        else { Task { @MainActor in await Task.yield(); proxy.scrollTo(command.section, anchor: .top) } }
        jump = nil
    }
}

/// The four figures at the top of Overview, built once per month so both layouts share them.
@MainActor
private struct OverviewCards {
    let worth: StatCard
    let income: StatCard
    let spending: StatCard
    let net: StatCard

    init(period: BalanceBridgeMonth, flow: MonthlyCashFlow, report: OverviewReport, state: AppState,
         calendar: Calendar) {
        let currency = state.currency
        let oneAccount = report.accounts.count == 1
        let balanceLabel = oneAccount ? "Account balance" : "Net worth"
        let netLabel = "Net cash flow"
        if report.lifetime != nil {
            let latest = report.balanceHistory.last
            worth = StatCard(label: balanceLabel, value: latest.map { money($0.amount, currency) } ?? "—",
                             change: nil, note: latest == nil ? "Missing balances" : (oneAccount ? report.accounts.first?.name : "Latest balances"),
                             explanation: oneAccount ? "Only one account is included in this currency" : "Assets less debts at the latest available balances",
                             trend: report.balanceHistory.map { $0.amount }, trendTint: .accent, lead: true, identifier: "overview-worth")
            let observed = !flow.transactions.isEmpty || report.financial[period.date]?.partial == false
            let months = report.lifetimeMonths
            let knowsIncome = months?.used.isEmpty == false || report.cash.comparable == nil
            // Totals compare like with like, so say which months they add up.
            let since = months.flatMap { months -> String? in
                guard let first = months.used.first, months.leftOut > 0 else { return nil }
                return "Since " + first.formatted(.dateTime.month(.abbreviated).year()) + ", " + AppState.count(months.leftOut, "month") + " left out"
            }
            // The month under way would always dip at the end, so the line stops at the last whole month.
            let whole = report.trend.filter { calendar.dateInterval(of: .month, for: $0.date).map { $0.end <= state.throughToday.addingTimeInterval(1) } ?? false }
            func total(_ label: String, _ value: Decimal, _ explanation: String, _ id: String, signed: Bool = false,
                       needsIncome: Bool = true, trend: [Decimal?] = [], tint: Color = .accent) -> StatCard {
                let observed = observed && (knowsIncome || !needsIncome)
                return StatCard(label: label, value: observed ? (signed ? signedMoney(value, currency) : money(value, currency)) : "—",
                         tint: signed ? .change(value) : .text, change: nil, note: observed ? since : (flow.transactions.isEmpty ? "No posted activity" : "Income not recorded"),
                         explanation: explanation + (since == nil ? "" : ". Months without income records are left out"),
                         trend: trend, trendTint: tint, trendCrossesZero: true, identifier: id)
            }
            income = total("Income", flow.netIncome, "Posted income after reversals", "overview-income", trend: whole.map(\.income), tint: .gain)
            spending = total("Spending", flow.netSpending, "Purchases after refunds, excluding transfers", "overview-spending", needsIncome: false, trend: whole.map(\.spending))
            net = total(netLabel, flow.netSavings, "Income less spending before transfers", "overview-net", signed: true,
                        trend: whole.map { month in month.income.flatMap { income in month.spending.map { income - $0 } } }, tint: .gain)
            return
        }
        let history = report.months.filter { $0.date <= period.date }
        let flows = history.map { month in
            report.cashFlows[month.date].flatMap { $0.transactions.isEmpty && report.financial[month.date]?.partial != false ? nil : $0 }
        }
        let priorDate = calendar.date(byAdding: .month, value: -1, to: period.date) ?? period.date
        let prior: MonthlyCashFlow?
        let versus: String
        var noPrior = "No entries in " + priorDate.formatted(.dateTime.month(.wide))
        var running = false
        if let partial = report.priorToDate, partial.month == period.date {
            // A month still running is compared with the same days of the month before.
            running = true
            prior = partial.flow.transactions.isEmpty ? nil : partial.flow
            let days = partial.start.formatted(.dateTime.month(.abbreviated).day()) + "\u{2013}" + partial.through.formatted(.dateTime.day())
            versus = "vs " + days
            noPrior = "No entries " + days
        } else {
            prior = report.cashFlows[priorDate].flatMap { $0.transactions.isEmpty ? nil : $0 }
            versus = "vs " + priorDate.formatted(.dateTime.month(.wide))
        }
        // Records that begin part-way through the month before make it a part-month: no comparison, and why.
        var comparable = prior
        if let first = report.firstRecord, calendar.isDate(first, equalTo: priorDate, toGranularity: .month),
           calendar.component(.day, from: first) > 3 {
            comparable = nil
            noPrior = "Records start " + first.formatted(.dateTime.month(.abbreviated).day())
        }

        let hasActivity = !flow.transactions.isEmpty || report.financial[period.date]?.partial == false
        if !hasActivity {
            comparable = nil
            noPrior = "No posted cash flow"
        }
        // Spending without records from the account that receives pay is not a deficit.
        let incomeKnown = hasActivity && report.cash.recordsIncome(in: period.date)
        let priorIncome = report.cash.recordsIncome(in: priorDate)
        let incomeNote = incomeKnown ? (priorIncome ? noPrior : "Income not recorded in " + priorDate.formatted(.dateTime.month(.wide)))
            : (hasActivity ? "Income not recorded" : noPrior)
        func against(_ now: Decimal, _ before: Decimal?, risingIsGood: Bool, percent: Bool = true) -> Change? {
            guard let before else { return nil }
            return Change(amount: now - before, fraction: percent && before > 0 ? (now - before) / before : nil,
                          period: versus, currency: currency, risingIsGood: risingIsGood)
        }

        // With nothing or a debt to start from, a percentage means nothing; the amount still shows.
        let check = report.comparisons[period.date]
        let span: String
        if oneAccount, let first = check?.accounts.first?.first, first.date < period.date,
           let last = check?.accounts.first?.last {
            let format = Date.FormatStyle.dateTime.month(.abbreviated).day()
            span = first.date.formatted(format) + " – " + last.date.formatted(format)
        } else { span = "between reports" }
        let worthChange = period.change.flatMap { change in
            period.opening.map { Change(amount: change, fraction: $0 > 0 ? change / $0 : nil, period: span, currency: currency) }
        }
        // A trend line is of whole months: the month under way would always dip at the end.
        let trendFlows = running ? Array(flows.dropLast()) : flows
        func recorded(_ figure: KeyPath<MonthlyCashFlow, Decimal>) -> [Decimal?] {
            zip(history, trendFlows).map { month, flow in
                report.cash.recordsIncome(in: month.date) ? flow?[keyPath: figure] : nil
            }
        }
        worth = StatCard(label: balanceLabel, value: period.closing.map { money($0, currency) } ?? "—",
                         change: worthChange, note: period.closing == nil ? "Missing balance reports" : "Latest reported balance",
                         explanation: oneAccount ? "Only one account is included in this currency" : "Assets less debts at the end of the month",
                         trend: history.map(\.closing),
                         trendTint: worthChange.map { Color.change($0.amount) } ?? .accent,
                         lead: true, identifier: "overview-worth")
        income = StatCard(label: "Income", value: incomeKnown ? money(flow.netIncome, currency) : "—",
                          change: incomeKnown && priorIncome ? against(flow.netIncome, comparable?.netIncome, risingIsGood: true) : nil, note: incomeNote,
                          explanation: "Income after reversals, excluding transfers" + (running ? ". The trend line is of whole months" : ""),
                          trend: recorded(\.netIncome), trendTint: .gain, identifier: "overview-income")
        spending = StatCard(label: "Spending", value: hasActivity ? money(flow.netSpending, currency) : "—",
                            change: against(flow.netSpending, comparable?.netSpending, risingIsGood: false), note: noPrior,
                            explanation: "Purchases after refunds, excluding transfers",
                            trend: trendFlows.map { $0?.netSpending }, trendTint: .accent, identifier: "overview-spending")
        net = StatCard(label: netLabel, value: incomeKnown ? signedMoney(flow.netSavings, currency) : "—",
                       tint: incomeKnown ? .change(flow.netSavings) : .text,
                       change: incomeKnown && priorIncome ? against(flow.netSavings, comparable?.netSavings, risingIsGood: true, percent: false) : nil,
                       note: incomeNote,
                       explanation: "Income less spending before transfers",
                       trend: recorded(\.netSavings), trendTint: .change(flow.netSavings),
                       trendCrossesZero: true, identifier: "overview-net")
    }
}
