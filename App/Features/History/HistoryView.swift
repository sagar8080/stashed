import FinanceCore
import SwiftUI

enum HistoryMetric: String, CaseIterable {
    case cash = "Cash flow", spending = "Spending", balance = "Balances"
    func amount(_ month: HistoryMonth, category: String?) -> Decimal? {
        switch self {
        case .cash: month.netCashFlow
        case .spending: month.spending(in: category)
        case .balance: month.netWorth
        }
    }
}

struct HistoryView: View {
    let state: AppState
    @State private var accountID = ""
    @State private var metric = HistoryMetric.cash
    @State private var range = 60
    @State private var end: Date?
    @State private var focus: Date?
    @State private var category = ""
    @State private var loaded: Loaded?

    private struct Query: Equatable {
        let revision: UInt64, currency: String, account: String, day: Date
    }
    private struct Loaded {
        let query: Query, archive: LedgerHistory
    }
    private var accounts: [FinancialAccount] {
        state.snapshot.accounts.filter { $0.currency.uppercased() == state.currency }
            .sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private var scope: String { accounts.contains { $0.id == accountID } ? accountID : "" }

    var body: some View {
        let through = state.reference
        let query = Query(revision: state.ledgerRevision, currency: state.currency, account: scope, day: Calendar.current.startOfDay(for: through))
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Picker("Accounts", selection: $accountID) {
                    Text("All \(state.currency) accounts").tag("")
                    ForEach(accounts) { Text($0.name).tag($0.id) }
                }.labelsHidden().fixedSize().accessibilityIdentifier("history-account")
                Spacer()
                if let current = loaded, current.query == query, let latest = current.archive.observedMonths.last {
                    endpoint(current.archive, selected: end ?? latest)
                }
            }
            if let current = loaded, current.query == query {
                if let newest = current.archive.observedMonths.last {
                    report(current.archive, through: end ?? newest)
                } else {
                    Text("No dated records for this selection").font(.role(.bodyStrong))
                    Text("Import account balances or posted transactions to see a history in \(state.currency).")
                        .foregroundStyle(Color.textSecondary)
                }
            } else { ProgressView("Reading history").controlSize(.small) }
        }.foregroundStyle(Color.text)
            .onChange(of: state.currency) { accountID = "" }
            .task(id: query) {
                let snapshot = state.snapshot
                let worker = Task.detached(priority: .userInitiated) {
                    var scoped = snapshot
                    if !query.account.isEmpty { scoped.accounts = snapshot.accounts.filter { $0.id == query.account } }
                    return LedgerAnalytics(snapshot: scoped, currency: query.currency).history(through: through)
                }
                let archive = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled else { return }
                if loaded?.query.currency != query.currency || loaded?.query.account != query.account || loaded == nil {
                    end = nil
                    focus = nil
                    category = ""
                    if let first = archive.observedMonths.first, let last = archive.observedMonths.last {
                        let span = (Calendar.current.dateComponents([.month], from: first, to: last).month ?? 0) + 1
                        range = span <= 12 ? 12 : (span <= 36 ? 36 : 60)
                    }
                }
                loaded = Loaded(query: query, archive: archive)
            }
    }

    private func endpoint(_ archive: LedgerHistory, selected: Date) -> some View {
        let years = Dictionary(grouping: archive.observedMonths) { Calendar.current.component(.year, from: $0) }
        return Menu {
            Button("Latest record") { end = nil; focus = nil }
            Divider()
            ForEach(years.keys.sorted(by: >), id: \.self) { year in
                Menu(String(year)) {
                    ForEach((years[year] ?? []).reversed(), id: \.self) { date in
                        Button(date.formatted(.dateTime.month(.wide).year())) { end = date; focus = date }
                    }
                }
            }
        } label: {
            Text("Through " + selected.formatted(.dateTime.month(.abbreviated).year()))
        }.fixedSize().accessibilityIdentifier("history-through")
            .help("End the chart at any month with dated records")
    }

    private func report(_ archive: LedgerHistory, through: Date) -> some View {
        let points = archive.months(ending: through, count: range)
        let index = points.firstIndex { $0.date == focus } ?? max(0, points.count - 1)
        let names = Set(points.flatMap { $0.categories.map { SpendingCategory.key($0.category) } })
        let selectedCategory: String? = category.isEmpty || !names.contains(SpendingCategory.key(category)) ? nil : category
        return VStack(alignment: .leading, spacing: 15) {
            Rectangle().fill(Color.rule).frame(height: 1)
            ViewThatFits(in: .horizontal) {
                HStack { metricPicker; Spacer(minLength: 16); rangePicker }
                VStack(alignment: .leading, spacing: 8) { metricPicker; rangePicker }
            }
            if let first = points.first, let last = points.last {
                Text(first.date.formatted(.dateTime.month(.abbreviated).year()) + " – " + last.date.formatted(.dateTime.month(.abbreviated).year()))
                    .font(.role(.figure)).accessibilityIdentifier("history-span")
                Text(takeaway(points, category: selectedCategory)).font(.role(.body)).foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("history-takeaway")
            }
            if metric == .spending {
                Picker("Spending category", selection: Binding(get: { selectedCategory ?? "" }, set: { category = $0 })) {
                    Text("All categories").tag("")
                    ForEach(names.sorted(), id: \.self) { key in Text(key.capitalized).tag(key) }
                }.fixedSize().accessibilityIdentifier("history-category")
            }
            if points.indices.contains(index) {
                let selected = points[index]
                let peak = metric == .cash ? peakSpending(points) : nil
                let prior = archive.months(ending: selected.date, count: 2).first
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Caption(metric == .cash ? "Net cash flow" : (metric == .balance ? "Reported account balances" : "Net spending"))
                        // Net cash flow is a change, so it carries its sign; spending and balances do not.
                        let value = metric.amount(selected, category: selectedCategory)
                        Text(value.map { metric == .cash ? signedMoney($0, state.currency) : money($0, state.currency) } ?? "—")
                            .font(.role(.figureLead)).monospacedDigit()
                            .foregroundStyle(metric == .cash ? Color.change(value ?? 0) : Color.text)
                            .accessibilityIdentifier("history-value")
                    }
                    Spacer(minLength: 4)
                    monthNavigation(points, index: index)
                }
                if metric == .cash {
                    HStack(spacing: Space.x4) {
                        seriesKey("Income", color: Color.gain, dashed: false)
                        seriesKey("Spending", color: Color.accent, dashed: true)
                        bandKey("Kept", fill: Color.gainWash, edge: Color.gain)
                        bandKey("Spent more than earned", fill: Color.lossWash, edge: Color.loss)
                        Text(state.currency).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        Spacer(minLength: 4)
                        if let peak, let amount = points[peak].spending {
                            let date = points[peak].date
                            Button {
                                focus = date
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "diamond.fill").font(.role(.caption))
                                    Text("Peak spending: " + money(amount, state.currency) + " in " + date.formatted(.dateTime.month(.abbreviated).year()))
                                }
                            }.buttonStyle(.plain).font(.role(.caption)).foregroundStyle(Color.accent)
                                .accessibilityLabel("Inspect peak spending, " + money(amount, state.currency) + " in " + date.formatted(.dateTime.month(.wide).year()))
                                .accessibilityIdentifier("history-peak")
                        }
                    }
                }
                HistoryPlot(points: points, metric: metric, category: selectedCategory, currency: state.currency,
                            selection: index, peak: peak, select: { focus = points[$0].date })
                if metric == .cash {
                    Text(cashSentence(selected)).font(.role(.body)).accessibilityIdentifier("history-month-takeaway")
                }
                Text(explanation).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                inspector(selected, previous: prior, priorYear: archive.priorYear(for: selected.date), category: selectedCategory)
                HistoryCoverage(months: points, selected: selected.date) { focus = $0 }
            }
        }
    }

    private func peakSpending(_ months: [HistoryMonth]) -> Int? {
        let values = months.compactMap(\.spending)
        guard let high = values.max(), high > 0, let low = values.min(), low < high else { return nil }
        return months.lastIndex { $0.spending == high }
    }

    private func takeaway(_ months: [HistoryMonth], category: String?) -> String {
        let observed = months.filter { $0.postedCount > 0 }
        if metric == .balance {
            let reports = months.compactMap(\.netWorth)
            guard let first = reports.first, let last = reports.last else {
                return "No month in this range has a balance report for every selected account."
            }
            let count = reports.count
            if count == 1 { return "One month has a balance report for every selected account, totaling \(money(last, state.currency))." }
            let change = last - first
            return "Balances were reported for all selected accounts in \(count) months. The latest total is \(money(abs(change), state.currency)) \(change >= 0 ? "above" : "below") the first."
        }
        guard !observed.isEmpty else { return "This range contains no posted transactions." }
        let monthsLabel = "\(observed.count) " + (observed.count == 1 ? "month" : "months") + " with postings"
        if metric == .spending {
            let categoryName = category
            let sum = observed.compactMap { $0.spending(in: categoryName) }.reduce(Decimal.zero, +)
            let name = categoryName.map { $0.capitalized + " spending" } ?? "Net spending"
            return "\(name) totaled \(money(sum, state.currency)) across \(monthsLabel)."
        }
        let surplus = observed.compactMap(\.netCashFlow).reduce(Decimal.zero, +)
        if surplus == 0 { return "Recorded income and spending matched across \(monthsLabel)." }
        return "Across \(monthsLabel), recorded \(surplus > 0 ? "income exceeded spending" : "spending exceeded income") by \(money(abs(surplus), state.currency))."
    }

    private func cashSentence(_ month: HistoryMonth) -> String {
        let name = month.date.formatted(.dateTime.month(.wide))
        guard let income = month.income, let spending = month.spending else { return "\(name) has no posted transactions to compare." }
        if month.postedCount == month.transferCount { return "\(name) contains only transfers. Recorded income and spending are both zero." }
        return "In \(name), recorded income was \(money(income, state.currency)) and net spending was \(money(spending, state.currency))."
    }

    private func bandKey(_ label: String, fill: Color, edge: Color) -> some View {
        HStack(spacing: Space.x1) {
            RoundedRectangle(cornerRadius: 2).fill(fill)
                .overlay { RoundedRectangle(cornerRadius: 2).stroke(edge, lineWidth: Metrics.hairline) }
                .frame(width: 14, height: 10).accessibilityHidden(true)
            Text(label).font(.role(.caption)).foregroundStyle(Color.text)
        }
    }

    private func seriesKey(_ label: String, color: Color, dashed: Bool) -> some View {
        HStack(spacing: Space.x1) {
            Canvas { context, size in
                var line = Path()
                line.move(to: CGPoint(x: 0, y: size.height / 2))
                line.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(line, with: .color(color), style: .init(lineWidth: 2, dash: dashed ? [4, 2] : []))
            }.frame(width: 22, height: 10).accessibilityHidden(true)
            Text(label).font(.role(.caption)).foregroundStyle(Color.text)
        }
    }

    private var metricPicker: some View {
        Picker("History metric", selection: $metric) {
            ForEach(HistoryMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityIdentifier("history-metric")
    }
    private var rangePicker: some View {
        Picker("History range", selection: $range) {
            Text("1Y").tag(12); Text("3Y").tag(36); Text("5Y").tag(60)
        }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityIdentifier("history-range")
    }
    private func monthNavigation(_ points: [HistoryMonth], index: Int) -> some View {
        HStack(spacing: 6) {
            Button { focus = points[index - 1].date } label: { Image(systemName: "chevron.left") }
                .disabled(index == 0).accessibilityLabel("Previous month").accessibilityIdentifier("history-earlier")
            Menu(points[index].date.formatted(.dateTime.month(.abbreviated).year())) {
                ForEach(points.reversed()) { month in
                    Button(month.date.formatted(.dateTime.month(.wide).year())) { focus = month.date }
                }
            }.fixedSize().accessibilityLabel("Inspect " + points[index].date.formatted(.dateTime.month(.wide).year()))
                .accessibilityIdentifier("history-month")
            Button { focus = points[index + 1].date } label: { Image(systemName: "chevron.right") }
                .disabled(index == points.count - 1).accessibilityLabel("Next month").accessibilityIdentifier("history-later")
        }
    }
    private var explanation: String {
        switch metric {
        case .cash: "Lines connect adjacent months with posted entries. Gaps have no postings. Transfers are excluded."
        case .spending: "Purchases less categorized refunds. A negative month has more refunds than purchases. A blank month has no postings."
        case .balance: "Each point sums the latest balances reported within that month. A gap means at least one selected account has no report."
        }
    }

    private func annualComparison(_ current: HistoryMonth, previous: HistoryMonth?, category: String?) -> String? {
        guard let previous, metric == .balance || current.hasSamePostingScope(as: previous),
              let latest = metric.amount(current, category: category),
              let earlier = metric.amount(previous, category: category) else { return nil }
        let name = switch metric {
        case .cash: "Net cash flow"
        case .spending: category.map { $0.capitalized + " spending" } ?? "Net spending"
        case .balance: "Reported balances"
        }
        let delta = latest - earlier
        let amount = signedMoney(delta, state.currency)
        return "\(name) vs. \(previous.date.formatted(.dateTime.month(.wide).year())): \(amount)"
    }

    private func inspector(_ month: HistoryMonth, previous: HistoryMonth?, priorYear: HistoryMonth?, category: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(month.date.formatted(.dateTime.month(.wide).year())).font(.role(.bodyStrong))
                Spacer()
                if month.postedCount > 0 {
                    Button("Open month in ledger") { state.openLedger(accountID: scope.isEmpty ? nil : scope, month: month.date) }
                        .accessibilityIdentifier("history-ledger")
                }
            }
            HStack(alignment: .top, spacing: 14) {
                datum("Income", month.income)
                datum("Spending", month.spending)
                datum("Reported balances", month.netWorth)
            }
            if let comparison = annualComparison(month, previous: priorYear, category: category) {
                Text(comparison).font(.role(.body)).accessibilityIdentifier("history-year-change")
            }
            Text("\(month.postedCount) posted \(month.postedCount == 1 ? "entry" : "entries"), " + balanceCoverage(month))
                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            HistorySpendingChanges(state: state, current: month, prior: previous, accountID: scope.isEmpty ? nil : scope)
        }.padding(15).background(Color.well, in: RoundedRectangle(cornerRadius: 6))
    }

    private func balanceCoverage(_ month: HistoryMonth) -> String {
        if month.accountCount == 1 { return month.balanceAccountCount == 1 ? "1 account reported a balance" : "No balance report for this account" }
        return "\(month.balanceAccountCount) of \(month.accountCount) accounts reported a balance"
    }

    private func datum(_ title: String, _ value: Decimal?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Caption(title)
            Text(value.map { money($0, state.currency) } ?? "—").font(.role(.amount))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
