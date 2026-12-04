import FinanceCore
import SwiftUI

struct OverviewView: View {
    let state: AppState
    @Binding var section: OverviewSection
    @Binding var jump: OverviewJump?
    @State private var anchorMonth: Date?
    @State private var report: OverviewReport?
    @State private var loaded: Request?
    @State private var selection = "Housing"
    @State private var scope = OverviewLedgerScope.month
    @State private var ledgerExpanded = false
    @State private var mastheadWidth: CGFloat = 1000

    private struct Request: Equatable {
        var revision: UInt64
        var currency: String
        var windowEnd: Date
        var today: Date
    }

    private var calendar: Calendar { .current }
    private func month(_ date: Date) -> Date {
        calendar.dateInterval(of: .month, for: date)!.start
    }
    private var selectedMonth: Date { month(state.selectionDate) }
    private var request: Request {
        let anchor = anchorMonth ?? month(state.reference)
        let first = calendar.date(byAdding: .month, value: -5, to: anchor) ?? anchor
        let end = (first...anchor).contains(selectedMonth) ? anchor : selectedMonth
        return Request(revision: state.ledgerRevision, currency: state.currency, windowEnd: end,
                       today: calendar.startOfDay(for: state.reference))
    }

    var body: some View {
        let query = request
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if state.snapshot.accounts.isEmpty {
                        firstAccount
                    } else if let report, loaded?.currency == query.currency,
                       let period = report.months.first(where: { $0.date == selectedMonth }),
                       let flow = report.cashFlows[selectedMonth] {
                        masthead(period, flow: flow, report: report).id(OverviewSection.top)
                        // A forecast is about now, so it shows on the current month only.
                        let forecasts = selectedMonth == month(state.reference) ? state.paydayForecasts : []
                        if !forecasts.isEmpty { PaydayView(state: state, forecasts: forecasts) }
                        let partial = report.priorToDate.flatMap { $0.month == selectedMonth ? $0 : nil }
                        let prior = partial?.flow ?? calendar.date(byAdding: .month, value: -1, to: selectedMonth).flatMap { report.cashFlows[$0] }
                        CashFlowView(flow: flow, previous: prior?.transactions.isEmpty == false ? prior : nil,
                                     previousLabel: partial.map { "vs. " + $0.start.formatted(.dateTime.month(.abbreviated).day())
                                         + "\u{2013}" + $0.through.formatted(.dateTime.day()) } ?? "vs. prior month",
                                     accounts: report.accounts, selection: $selection) { key in
                            selection = key
                            openLedger(.flow, proxy: proxy)
                        }
                        .padding(.vertical, 22).id(OverviewSection.flow)
                        BalanceMovementView(months: report.months, selectedMonth: selectedMonth, currency: state.currency,
                                            onSelectMonth: { state.selectionDate = $0 },
                                            onShowDay: { openLedger(.day($0), proxy: proxy) },
                                            accountNames: report.accountNames,
                                            onDayChange: { if case .day = scope { scope = .day($0) } })
                        .id(OverviewSection.balance)
                        let rows = scope.entries(in: report, month: period, selectedFlow: selection)
                        OverviewLedgerView(state: state, rows: rows, accounts: report.accountNames,
                                           label: ledgerLabel, expanded: $ledgerExpanded, filtered: scope != .month,
                                           showFullMonth: { scope = .month })
                        .padding(.top, 13).id(OverviewSection.ledger)
                    } else {
                        ProgressView("Preparing monthly overview").frame(maxWidth: .infinity).padding(65)
                    }
                }
                .padding(.horizontal, 27).padding(.bottom, 22)
                .frame(maxWidth: 1600).frame(maxWidth: .infinity)
            }
            .task(id: query) {
                guard !state.snapshot.accounts.isEmpty else { report = nil; loaded = nil; return }
                let ledger = state.snapshot, cal = calendar
                let cutoff = min(state.reference, cal.dateInterval(of: .month, for: query.windowEnd)!.end.addingTimeInterval(-0.001))
                let worker = Task.detached(priority: .userInitiated) {
                    OverviewReport(snapshot: ledger, currency: query.currency, ending: cutoff, calendar: cal)
                }
                let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                anchorMonth = query.windowEnd
                report = result
                loaded = query
                if let jump { perform(jump, proxy: proxy) }
            }
            .onChange(of: jump) { _, next in if let next, report != nil { perform(next, proxy: proxy) } }
            .onChange(of: selectedMonth) { if case .day = scope { scope = .month } }
            .onChange(of: state.currency) { selection = "Housing"; scope = .month; ledgerExpanded = false }
        }
    }

    private var firstAccount: some View {
        VStack(alignment: .leading, spacing: 16) {
            Caption("Personal workspace")
            Text("Your first account").font(.role(.title)).foregroundStyle(Color.text)
            Text("Connect a bank or import a statement to see your cash flow. You can also record an account balance manually.")
                .font(.role(.body)).foregroundStyle(Color.textSecondary).frame(maxWidth: 440, alignment: .leading)
            HStack {
                Button("Connect SimpleFIN") { state.add(.bank) }.buttonStyle(.borderedProminent)
                Button("Import a statement") { state.add(.file) }
                Button("Add a balance") { state.add(.manual) }
            }
        }.padding(.vertical, 45).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func masthead(_ period: BalanceBridgeMonth, flow: MonthlyCashFlow, report: OverviewReport) -> some View {
        // Net worth leads, with how far it moved this month. The month's income, spending and
        // net cash flow sit beside it, each against last month and with its six-month trend,
        // the way most finance dashboards open.
        let cards = OverviewCards(period: period, flow: flow, report: report, state: state, calendar: calendar,
                                  current: !state.isSample && period.date == month(state.reference))
        return VStack(alignment: .leading, spacing: Space.x5) {
            HStack(alignment: .firstTextBaseline) {
                Text("Overview").font(.role(.title)).accessibilityAddTraits(.isHeader)
                Spacer()
                HStack(spacing: Space.x1) {
                    step(-1)
                    Menu {
                        ForEach(state.months.filter { $0 <= month(state.reference) }, id: \.self) { date in
                            Button(date.formatted(.dateTime.month(.wide).year())) { state.selectionDate = date }
                        }
                    } label: {
                        Label(selectedMonth.formatted(.dateTime.month(.wide).year()), systemImage: "calendar")
                            .font(.role(.body))
                    }.fixedSize()
                    .accessibilityLabel("Select month").accessibilityValue(selectedMonth.formatted(.dateTime.month(.wide).year()))
                    .accessibilityIdentifier("overview-month")
                    step(1)
                }
            }
            Group {
                if mastheadWidth >= 820 {
                    // Net worth takes about a third, the three flows share the rest.
                    HStack(alignment: .top, spacing: Space.x3) {
                        cards.worth.frame(width: min(380, max(250, mastheadWidth * 0.31)))
                        cards.income
                        cards.spending
                        cards.net
                    }
                } else {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        cards.worth
                        HStack(alignment: .top, spacing: Space.x3) { cards.income; cards.spending; cards.net }
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { mastheadWidth = $0 }
        .padding(.top, Space.x6).padding(.bottom, Space.x2)
    }

    private func step(_ offset: Int) -> some View {
        let next = calendar.date(byAdding: .month, value: offset, to: selectedMonth) ?? selectedMonth
        let earliest = state.months.last ?? selectedMonth
        return Button { state.selectionDate = next } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .font(.role(.body)).frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).foregroundStyle(Color.text)
        .disabled(next < earliest || next > month(state.reference))
        .accessibilityLabel(offset < 0 ? "Previous month" : "Next month")
        .accessibilityIdentifier(offset < 0 ? "month-previous" : "month-next")
    }

    private var ledgerLabel: String {
        let date = selectedMonth.formatted(.dateTime.month(.wide).year())
        switch scope {
        case .month: return date
        case .flow: return (["Saved","Drawdown"].contains(selection) ? "Cash flow" : selection) + ", " + date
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
         calendar: Calendar, current: Bool) {
        let currency = state.currency
        let history = report.months.filter { $0.date <= period.date }
        let flows = history.map { month in report.cashFlows[month.date].flatMap { $0.transactions.isEmpty ? nil : $0 } }
        let priorDate = calendar.date(byAdding: .month, value: -1, to: period.date) ?? period.date
        let prior: MonthlyCashFlow?
        let versus: String
        if let partial = report.priorToDate, partial.month == period.date {
            // A month still running is compared with the same days of the month before.
            prior = partial.flow.transactions.isEmpty ? nil : partial.flow
            versus = "vs " + partial.start.formatted(.dateTime.month(.abbreviated).day()) + "\u{2013}"
                + partial.through.formatted(.dateTime.day())
        } else {
            prior = report.cashFlows[priorDate].flatMap { $0.transactions.isEmpty ? nil : $0 }
            versus = "vs " + priorDate.formatted(.dateTime.month(.wide))
        }
        let noPrior = "No entries in " + priorDate.formatted(.dateTime.month(.wide))

        func against(_ now: Decimal, _ before: Decimal?, risingIsGood: Bool, percent: Bool = true) -> Change? {
            guard let before else { return nil }
            return Change(amount: now - before, fraction: percent && before > 0 ? (now - before) / before : nil,
                          period: versus, currency: currency, risingIsGood: risingIsGood)
        }

        let worthChange = period.change.flatMap { change in
            period.opening.flatMap { $0 > 0 ? Change(amount: change, fraction: change / $0, period: "this month", currency: currency) : nil }
        }
        worth = StatCard(label: "Net worth", value: period.closing.map { money($0, currency) } ?? "—",
                         change: worthChange, note: current ? "Latest balance" : "Month end",
                         explanation: "Assets less debts at the end of the month",
                         trend: history.map(\.closing),
                         trendTint: worthChange.map { Color.change($0.amount) } ?? .accent,
                         lead: true, identifier: "overview-worth")
        income = StatCard(label: "Income", value: money(flow.income, currency),
                          change: against(flow.income, prior?.income, risingIsGood: true), note: noPrior,
                          explanation: "Posted inflows, excluding transfers between your accounts",
                          trend: flows.map { $0?.income }, trendTint: .gain, identifier: "overview-income")
        spending = StatCard(label: "Spending", value: money(flow.spent, currency),
                            change: against(flow.spent, prior?.spent, risingIsGood: false), note: noPrior,
                            explanation: "Purchases after refunds, excluding transfers",
                            trend: flows.map { $0?.spent }, trendTint: .accent, identifier: "overview-spending")
        net = StatCard(label: "Net cash flow", value: signedMoney(flow.netSavings, currency),
                       tint: .change(flow.netSavings),
                       change: against(flow.netSavings, prior?.netSavings, risingIsGood: true, percent: false), note: noPrior,
                       explanation: "Income less spending",
                       trend: flows.map { $0?.netSavings }, trendTint: .change(flow.netSavings),
                       trendCrossesZero: true, identifier: "overview-net")
    }
}
