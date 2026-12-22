import FinanceCore
import SwiftUI

enum HistoryMetric: String, CaseIterable {
    case cash = "Cash flow", spending = "Spending", balance = "Balances"

    func amount(_ month: HistoryMonth, category: String?) -> Decimal? {
        switch self {
        case .cash: month.netCashFlow
        case .spending: month.spending(in: category)
        case .balance: month.displayBalance
        }
    }

    func average(_ average: HistoryAnalysis.Average?, category: String?) -> Decimal? {
        switch self {
        case .cash: average?.netCashFlow
        case .spending: average?.spending(in: category)
        case .balance: nil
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

    private struct Query: Equatable, Sendable {
        let session: UInt64, revision: UInt64, currency: String, account: String, through: Date
        let bankStart: [String: Date]
        let calendar: Calendar
    }
    private struct Loaded: Sendable {
        let query: Query
        let archive: LedgerHistory
        let analysis: HistoryAnalysis
        let balances: BalanceJourney
        let names: [String: String]
    }
    private var accounts: [FinancialAccount] {
        state.snapshot.accounts.filter { $0.currency.uppercased() == state.currency }
            .sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private var request: Query {
        let scope = accounts.contains { $0.id == accountID } ? accountID : ""
        return Query(session: state.session, revision: state.ledgerRevision, currency: state.currency, account: scope,
                     through: state.throughToday, bankStart: state.bankHistoryStart, calendar: .current)
    }

    var body: some View {
        let query = request
        VStack(alignment: .leading, spacing: Space.x4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.x3) { metricPicker; Spacer(minLength: Space.x2); accountPicker; rangePicker }
                VStack(alignment: .leading, spacing: Space.x3) {
                    HStack { metricPicker; Spacer(); rangePicker }
                    accountPicker
                }
            }
            if let current = loaded, current.query == query {
                if let newest = current.archive.observedMonths.last {
                    report(current, through: end ?? newest)
                } else {
                    EmptyMessage(symbol: "calendar", title: "No dated records for this selection",
                                 detail: "Add an account or check your bank activity in " + query.currency + ".")
                    Button("Add data") { state.add() }.buttonStyle(PulseAction(primary: true)).frame(maxWidth: .infinity)
                }
            } else {
                ProgressView("Reading history").controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, Space.x12)
            }
        }
        .foregroundStyle(Color.text)
        .onChange(of: state.currency) { accountID = "" }
        .task(id: query) {
            guard state.isReady, !state.isLocked, request == query else { return }
            let snapshot = state.snapshot, original = state.rawSnapshot
            let result = try? await state.screenReport(for: query) {
                var scoped = snapshot, raw = original
                scoped.accounts = snapshot.accounts.filter {
                    $0.currency.uppercased() == query.currency && (query.account.isEmpty || $0.id == query.account)
                }
                let names = Dictionary(scoped.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
                raw.accounts = original.accounts.filter { names[$0.id] != nil }
                let journey = BalanceJourney(snapshot: raw, currency: query.currency, through: query.through,
                                             connectedSince: query.bankStart, calendar: query.calendar)
                try Task.checkCancellation()
                let analytics = LedgerAnalytics(snapshot: scoped, currency: query.currency, calendar: query.calendar)
                let history = analytics.history(through: query.through, journey: journey)
                try Task.checkCancellation()
                let analysis = HistoryAnalysis(analytics: analytics, history: history, through: query.through)
                return Loaded(query: query, archive: history, analysis: analysis, balances: journey, names: names)
            }
            guard let result, !Task.isCancelled, state.isReady, !state.isLocked, query == request else { return }
            if loaded?.query.currency != query.currency || loaded?.query.account != query.account || loaded?.query.session != query.session {
                end = nil
                focus = nil
                category = ""
                if let first = result.archive.observedMonths.first, let last = result.archive.observedMonths.last {
                    let span = (query.calendar.dateComponents([.month], from: first, to: last).month ?? 0) + 1
                    range = span <= 12 ? 12 : (span <= 36 ? 36 : 60)
                }
            } else if let end, !result.archive.observedMonths.contains(end) {
                self.end = nil
                focus = nil
            }
            if accountID != query.account { accountID = query.account }
            loaded = result
        }
    }

    private func report(_ current: Loaded, through: Date) -> some View {
        let archive = current.archive
        let start = archive.observedMonths.first ?? through
        let points = archive.months(ending: through, count: range).filter { $0.date >= start }
        let index = points.firstIndex { $0.date == focus }
            ?? points.lastIndex { metric.amount($0, category: nil) != nil } ?? max(0, points.count - 1)
        let names = Dictionary(points.flatMap(\.categories).map { (SpendingCategory.key($0.category), $0.category) },
                               uniquingKeysWith: { first, _ in first })
        let selectedCategory = metric == .spending ? names[SpendingCategory.key(category)] : nil
        let account = current.query.account.isEmpty ? nil : current.query.account
        return VStack(alignment: .leading, spacing: Space.x4) {
            if let first = points.first, let last = points.last, points.indices.contains(index) {
                let selected = points[index]
                let total = points.count { metric.amount($0, category: selectedCategory) != nil }
                let average = metric.average(current.analysis.averages[selected.date], category: selectedCategory)
                let currency = current.query.currency
                let span = first.date == last.date ? shortDate(last.date) : shortDate(first.date) + " – " + shortDate(last.date)
                HStack(spacing: Space.x2) {
                    CoverageNote(total == points.count ? span : span + ", \(total) of \(AppState.count(points.count, "month")) with enough records", incomplete: total < points.count)
                        .accessibilityIdentifier("history-span")
                    Spacer(minLength: Space.x1)
                    if metric == .spending {
                        Picker("Spending category", selection: Binding(get: { selectedCategory ?? "" }, set: { category = $0 })) {
                            Text("All categories").tag("")
                            ForEach(names.values.sorted(), id: \.self) { name in Text(name).tag(name) }
                        }.labelsHidden().fixedSize().accessibilityIdentifier("history-category")
                    }
                    endpoint(archive, selected: through)
                }
                Rule()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.x5) {
                        lead(selected, category: selectedCategory)
                        Spacer(minLength: Space.x2)
                        support(selected, average: average, current: current)
                        monthNavigation(points, index: index)
                    }
                    VStack(alignment: .leading, spacing: Space.x2) {
                        HStack { lead(selected, category: selectedCategory); Spacer(); monthNavigation(points, index: index) }
                        support(selected, average: average, current: current)
                    }
                }
                if total > 0, metric != .balance || total > 1 {
                    legend(points, category: selectedCategory, analysis: current.analysis)
                    HistoryPlot(points: points, metric: metric, category: selectedCategory, currency: currency,
                                analysis: current.analysis, selection: index, select: { focus = points[$0].date })
                } else if metric != .balance {
                    EmptyMessage(symbol: "chart.bar", title: "No recorded cash flow in this range",
                                 detail: "Choose another period or import the missing statements.")
                }
                if metric == .balance {
                    HistorySnapshot(month: selected, balances: current.balances.balances(in: selected.date),
                                    estimated: current.balances.estimatedIDs(in: selected.date), names: current.names,
                                    currency: currency) { id in
                        state.openLedger(accountID: id, month: selected.date)
                    }
                }
                links(selected, current: current, category: selectedCategory, account: account)
                if metric != .balance, total > 0 {
                    Rule()
                    HistoryPatterns(months: points, selected: selected, analysis: current.analysis, currency: currency,
                                    initialMode: metric == .cash ? .months : .categories,
                                    select: { focus = $0 }, open: { name, date in
                        state.openLedger(accountID: account, category: name, month: date, flow: name == nil ? .all : .spending)
                    }).id(metric)
                    if let prior = archive.months(ending: selected.date, count: 2).first,
                       selectedCategory == nil, current.analysis.comparableMonths.contains(selected.date),
                       current.analysis.comparableMonths.contains(prior.date), selected.hasSamePostingScope(as: prior) {
                        DisclosureGroup("Spending changes since " + shortDate(prior.date)) {
                            HistorySpendingChanges(state: state, current: selected, prior: prior, accountID: account)
                        }
                    }
                }
                DisclosureGroup("Record coverage") {
                    HistoryCoverage(months: points, accounts: archive.coverage, names: current.names, selected: selected.date) { focus = $0 }
                }
            }
        }
        .font(.role(.body))
    }

    private func shortDate(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).year()) }

    private func lead(_ month: HistoryMonth, category: String?) -> some View {
        let estimate = metric == .balance && month.isEstimated
        let value = metric.amount(month, category: category)
        let label = switch metric {
        case .cash: "Net cash flow"
        case .spending: category ?? "Net spending"
        case .balance: estimate ? "Estimated balance" : (value == nil ? "Balance unavailable" : "Reported balance")
        }
        let partial = metric != .balance && Calendar.current.isDate(month.date, equalTo: state.reference, toGranularity: .month)
        let amount = value.map { metric == .cash ? signedMoney($0, state.currency) : money($0, state.currency) } ?? "—"
        return VStack(alignment: .leading, spacing: Space.x1) {
            Caption(label + (partial ? " so far" : ""))
            if metric == .cash, month.hasCashActivity, !month.incomeRecorded {
                Caption("Income not recorded").accessibilityIdentifier("history-income-missing")
            }
            Text((estimate ? "~" : "") + amount).font(.role(.figureLead)).monospacedDigit()
                .foregroundStyle(metric == .cash ? Color.change(value ?? 0) : Color.text)
                .lineLimit(1).minimumScaleFactor(0.72).accessibilityIdentifier("history-value")
        }
    }

    private func support(_ month: HistoryMonth, average: Decimal?, current: Loaded) -> some View {
        HStack(alignment: .top, spacing: Space.x5) {
            if metric == .balance {
                let amounts = current.balances.balances(in: month.date)
                let estimates = current.balances.estimatedIDs(in: month.date)
                if month.displayBalance != nil {
                    let assets = amounts.filter { $0.amount > 0 }
                    let debts = amounts.filter { $0.amount < 0 }
                    if !assets.isEmpty && !debts.isEmpty {
                        datum("Assets", assets.reduce(0) { $0 + $1.amount }, estimate: assets.contains { estimates.contains($0.accountID) })
                        datum("Debts", debts.reduce(0) { $0 + $1.amount }, estimate: debts.contains { estimates.contains($0.accountID) })
                    }
                }
            } else {
                if metric == .cash {
                    datum("Income", month.income)
                    datum("Spending", month.spending)
                }
                if let average { datum("3-month average", average) }
            }
        }.fixedSize()
    }

    private func datum(_ title: String, _ value: Decimal?, estimate: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(title)
            Text((estimate ? "~" : "") + (value.map { money($0, state.currency) } ?? "—"))
                .font(.role(.figure)).monospacedDigit()
        }
    }

    private func links(_ month: HistoryMonth, current: Loaded, category: String?, account: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
            if metric != .balance && !month.hasCashActivity {
                Caption(month.postedCount == 0 ? "No posted activity" :
                    (month.postedCount == month.transferCount ? "Only transfers recorded" : "Activity needs classification"))
            } else if let prior = current.archive.priorYear(for: month.date),
                      canCompare(month, prior: prior, analysis: current.analysis),
                      let latest = metric.amount(month, category: category), let before = metric.amount(prior, category: category) {
                let delta = latest - before
                Text(signedMoney(delta, state.currency) + " vs. " + shortDate(prior.date))
                    .font(.role(.amountStrong)).foregroundStyle(Color.change(delta, risingIsGood: metric != .spending))
                    .accessibilityIdentifier("history-year-change")
            } else if metric != .balance {
                Caption(month.postedCount == 1 ? "1 posted entry" : "\(month.postedCount.formatted()) posted entries")
            }
            Spacer(minLength: 0)
            if month.postedCount > 0 {
                Button(category == nil ? "View transactions" : "View category transactions") {
                    state.openLedger(accountID: account, category: category, month: month.date, flow: category == nil ? nil : .spending)
                }
                .buttonStyle(.pressable).foregroundStyle(Color.accent).accessibilityIdentifier("history-ledger")
            }
        }
    }

    private func canCompare(_ month: HistoryMonth, prior: HistoryMonth, analysis: HistoryAnalysis) -> Bool {
        if metric == .balance { return month.netWorth != nil && prior.netWorth != nil }
        return analysis.comparableMonths.contains(month.date) && analysis.comparableMonths.contains(prior.date)
            && month.hasSamePostingScope(as: prior)
    }

    private func legend(_ points: [HistoryMonth], category: String?, analysis: HistoryAnalysis) -> some View {
        let averages = points.contains { analysis.averages[$0.date] != nil }
        let missing = points.count { metric.amount($0, category: category) == nil }
        return HStack(spacing: Space.x4) {
            switch metric {
            case .cash:
                key("Surplus", "plus.rectangle.fill", .gain)
                key("Deficit", "minus.rectangle.fill", .loss)
            case .spending:
                key("Net spending", "chart.bar.fill", category.map { Color.category($0) } ?? .accent)
            case .balance:
                key("Reported", "circle.fill", .accent)
                if points.contains(where: \.isEstimated) {
                    key("Estimated", "diamond.fill", .accent).help("Calculated from a later bank balance and posted transactions.")
                }
            }
            if metric != .balance && averages {
                key("3-month average", "line.diagonal", .text)
                    .help("Three consecutive months with records spanning each month and the same posting accounts.")
            }
            Spacer(minLength: 0)
            if missing > 0 {
                Caption(missing == 1 ? "1 gap" : "\(missing) gaps").help("Gaps have insufficient records for this measure. Cash flow needs an account that receives your income.")
            }
        }
    }

    private func key(_ label: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: Space.x1) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            Text(label)
        }.font(.role(.caption))
    }

    private var metricPicker: some View {
        Picker("History metric", selection: $metric) {
            ForEach(HistoryMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityIdentifier("history-metric")
    }

    private var accountPicker: some View {
        Picker("Accounts", selection: $accountID) {
            Text("All \(state.currency) accounts").tag("")
            ForEach(accounts) { Text(state.label(for: $0)).tag($0.id) }
        }.labelsHidden().frame(maxWidth: 280, alignment: .leading).accessibilityIdentifier("history-account")
    }

    private var rangePicker: some View {
        Picker("History range", selection: $range) {
            Text("1Y").tag(12); Text("3Y").tag(36); Text("5Y").tag(60)
        }.labelsHidden().pickerStyle(.segmented).fixedSize().accessibilityIdentifier("history-range")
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
            Text("Through " + shortDate(selected))
        }.fixedSize().accessibilityIdentifier("history-through")
    }

    private func monthNavigation(_ points: [HistoryMonth], index: Int) -> some View {
        HStack(spacing: Space.x1) {
            Button { focus = points[index - 1].date } label: {
                Image(systemName: "chevron.left").frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget)
            }.disabled(index == 0).accessibilityLabel("Previous month").accessibilityIdentifier("history-earlier")
            Menu(shortDate(points[index].date)) {
                ForEach(points.reversed()) { month in
                    Button(month.date.formatted(.dateTime.month(.wide).year())) { focus = month.date }
                }
            }.fixedSize().accessibilityLabel("Inspect " + points[index].date.formatted(.dateTime.month(.wide).year()))
                .accessibilityIdentifier("history-month")
            Button { focus = points[index + 1].date } label: {
                Image(systemName: "chevron.right").frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget)
            }.disabled(index + 1 >= points.count).accessibilityLabel("Next month").accessibilityIdentifier("history-later")
        }
    }
}
