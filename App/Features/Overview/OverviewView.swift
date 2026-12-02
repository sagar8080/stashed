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
                        let prior = calendar.date(byAdding: .month, value: -1, to: selectedMonth).flatMap { report.cashFlows[$0] }
                        CashFlowView(flow: flow, previous: prior?.transactions.isEmpty == false ? prior : nil,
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
            OverviewCaption(title: "Personal workspace")
            Text("Your first account").font(.system(size: 30, weight: .semibold)).foregroundStyle(OverviewStyle.ink)
            Text("Connect a bank or import a statement to see your cash flow. You can also record an account balance manually.")
                .font(.body).foregroundStyle(OverviewStyle.muted).frame(maxWidth: 440, alignment: .leading)
            HStack {
                Button("Connect SimpleFIN") { state.add(.bank) }.buttonStyle(.borderedProminent)
                Button("Import a statement") { state.add(.file) }
                Button("Add a balance") { state.add(.manual) }
            }
        }.padding(.vertical, 45).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func masthead(_ period: BalanceBridgeMonth, flow: MonthlyCashFlow, report: OverviewReport) -> some View {
        let current = !state.isSample && period.date == month(state.reference)
        let history = report.months.filter { $0.date <= period.date }
        let worthChange: String
        if let change = period.change, let opening = period.opening, opening > 0 {
            let percent = (change / opening).formatted(.percent.precision(.fractionLength(1)))
            worthChange = (change > 0 ? "+" : "") + percent + " this month"
        } else {
            worthChange = current ? "Latest balance" : "Month end"
        }
        return VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Overview").font(.system(size: 28, weight: .semibold)).tracking(-0.9)
                Spacer()
                HStack(spacing: 4) {
                    step(-1)
                    Menu {
                        ForEach(state.months.filter { $0 <= month(state.reference) }, id: \.self) { date in
                            Button(date.formatted(.dateTime.month(.wide).year())) { state.selectionDate = date }
                        }
                    } label: {
                        Label(selectedMonth.formatted(.dateTime.month(.wide).year()), systemImage: "calendar")
                            .font(.system(size: 12, weight: .medium))
                    }.fixedSize()
                    .accessibilityLabel("Select month").accessibilityValue(selectedMonth.formatted(.dateTime.month(.wide).year()))
                    .accessibilityIdentifier("overview-month")
                    step(1)
                }
            }
            HStack(alignment: .top, spacing: 0) {
                metric("Net worth", value: period.closing, subtitle: worthChange,
                       history: history.map(\.closing), id: "overview-worth",
                       detailColor: (period.opening ?? 0) > 0 ? changeColor(period.change ?? 0) : OverviewStyle.muted)
                Divider()
                metric("Income", value: flow.income, subtitle: "Posted inflows",
                       history: history.map { report.cashFlows[$0.date].flatMap { $0.transactions.isEmpty ? nil : $0.income } }, id: "overview-income")
                Divider()
                metric("Spending", value: flow.spent, subtitle: "After refunds",
                       history: history.map { report.cashFlows[$0.date].flatMap { $0.transactions.isEmpty ? nil : $0.spent } }, id: "overview-spending")
                Divider()
                metric("Net cash flow", value: flow.netSavings, subtitle: "After spending",
                       history: history.map { report.cashFlows[$0.date].flatMap { $0.transactions.isEmpty ? nil : $0.netSavings } }, id: "overview-net")
            }.padding(.vertical, 14)
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(OverviewStyle.rule, lineWidth: 1) }
        }.padding(.top, 23).padding(.bottom, 5)
    }

    private func metric(_ title: String, value: Decimal?, subtitle: String, history: [Decimal?], id: String, detailColor: Color = OverviewStyle.muted) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(OverviewStyle.muted)
            Text(value.map { money($0, state.currency, cents: true) } ?? "—")
                .font(.system(size: 23, weight: .semibold)).tracking(-0.7).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65).accessibilityIdentifier(id)
            HStack(spacing: 5) {
                Text(subtitle).font(.system(size: 10)).foregroundStyle(detailColor).lineLimit(1)
                Spacer(minLength: 0)
                if history.compactMap({ $0 }).count > 1 {
                    BalanceTrace(points: history).frame(width: 35, height: 12)
                        .help("Monthly trend through " + selectedMonth.formatted(.dateTime.month(.wide).year()))
                        .accessibilityHidden(true)
                }
            }
        }.padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func changeColor(_ value: Decimal) -> Color {
        if value < 0 { return Ink.rust }
        return value > 0 ? OverviewStyle.green : OverviewStyle.muted
    }

    private func step(_ offset: Int) -> some View {
        let next = calendar.date(byAdding: .month, value: offset, to: selectedMonth) ?? selectedMonth
        let earliest = state.months.last ?? selectedMonth
        return Button { state.selectionDate = next } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 13, weight: .medium)).frame(width: 25, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).foregroundStyle(OverviewStyle.ink)
        .disabled(next < earliest || next > month(state.reference))
        .accessibilityLabel(offset < 0 ? "Previous month" : "Next month")
        .accessibilityIdentifier(offset < 0 ? "month-previous" : "month-next")
    }

    private var ledgerLabel: String {
        let date = selectedMonth.formatted(.dateTime.month(.wide).year())
        switch scope {
        case .month: return date
        case .flow: return (["Saved","Drawdown"].contains(selection) ? "Cash flow" : selection) + " · " + date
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

private struct BalanceTrace: View {
    let points: [Decimal?]

    var body: some View {
        Canvas { context, size in
            let values = points.compactMap { $0 }.map(amountValue)
            guard points.count > 1, let low = values.min(), let high = values.max() else { return }
            var trace = Path()
            var connected = false
            for (index, value) in points.enumerated() {
                guard let value else { connected = false; continue }
                let fraction = high > low ? (amountValue(value) - low) / (high - low) : 0.5
                let point = CGPoint(x: CGFloat(index) / CGFloat(points.count - 1) * size.width,
                                    y: 1 + (1 - fraction) * (size.height - 2))
                if connected { trace.addLine(to: point) } else { trace.move(to: point) }
                connected = true
            }
            context.stroke(trace, with: .color(OverviewStyle.muted.opacity(0.78)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
    }
}
