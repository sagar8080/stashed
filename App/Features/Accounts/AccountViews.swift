import Charts
import FinanceCore
import SwiftUI

extension AccountKind {
    var ledgerSymbol: String {
        switch self {
        case .checking: "building.columns"
        case .savings: "banknote"
        case .investment: "chart.line.uptrend.xyaxis"
        case .credit: "creditcard"
        case .loan: "percent"
        case .other: "wallet.bifold"
        }
    }
}

private enum AccountScope: String, CaseIterable {
    case all = "All accounts", assets = "Assets", debt = "Liabilities"
    func includes(_ account: FinancialAccount) -> Bool {
        switch self { case .all: true; case .assets: account.balance >= 0; case .debt: account.balance < 0 }
    }
}

struct AccountsView: View {
    let state: AppState
    @State private var expanded: String?
    @State private var scope = AccountScope.all

    var body: some View {
        let accounts = state.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }
        let groups = Dictionary(grouping: accounts.filter(scope.includes)) { $0.institution }
        VStack(alignment: .leading, spacing: 19) {
            BalanceSummary(accounts: accounts, currency: state.currency)
            Rule()
            HStack {
                Text("Accounts by institution").font(.role(.heading))
                Spacer()
                Picker("Show accounts", selection: $scope) {
                    ForEach(AccountScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("accounts-scope")
            }
            if groups.isEmpty {
                EmptyMessage(symbol: "building.columns", title: accounts.isEmpty ? "Add your first account" : "No accounts in this group",
                             detail: accounts.isEmpty ? "Connect a bank, import a statement, or enter a balance." : "Choose another account group.")
                if accounts.isEmpty { LedgerLink(title: "Add account") { state.add() } }
            }
            ForEach(groups.keys.sorted(), id: \.self) { institution in
                let members = (groups[institution] ?? []).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Caption(institution.isEmpty ? "Unspecified institution" : institution)
                        Spacer()
                        Text("\(members.count) \(members.count == 1 ? "account" : "accounts")")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    }.padding(.bottom, 8)
                    Rule()
                    ForEach(members) { account in accountRow(account) }
                }
            }
        }.foregroundStyle(Color.text)
        .onChange(of: state.currency) { expanded = nil; scope = .all }
        .onChange(of: state.isSample) { expanded = nil; scope = .all }
    }

    @ViewBuilder private func accountRow(_ account: FinancialAccount) -> some View {
        Button {
            expanded = expanded == account.id ? nil : account.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: account.kind.ledgerSymbol).font(.role(.heading))
                    .foregroundStyle(Color.textSecondary).frame(width: 27).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.name).font(.role(.bodyStrong))
                    Text(account.kind.rawValue.capitalized).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(money(account.balance, account.currency, cents: true)).font(.role(.bodyStrong)).monospacedDigit()
                    Text(account.asOf.formatted(date: .abbreviated, time: .omitted)).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Image(systemName: expanded == account.id ? "chevron.up" : "chevron.down").font(.role(.caption))
            }.padding(.vertical, 11).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(account.name), \(money(account.balance, account.currency, cents: true))")
         .accessibilityHint("Shows balance reports and recent activity")
         .accessibilityIdentifier("account-row-" + account.id)
        if expanded == account.id { accountDetail(account) }
        Rule()
    }

    private func accountDetail(_ account: FinancialAccount) -> some View {
        let rows = state.snapshot.transactions.filter { $0.accountID == account.id }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        return VStack(alignment: .leading, spacing: 11) {
            AccountReportHistory(account: account, reports: state.snapshot.balances)
            Caption("Recent activity")
            if rows.isEmpty { Text("No transactions recorded.").font(.role(.body)).foregroundStyle(Color.textSecondary) }
            ForEach(rows.prefix(4)) { row in
                Button { state.openLedger(transaction: row) } label: {
                    HStack(spacing: 10) {
                        Text(row.date.formatted(.dateTime.month(.abbreviated).day())).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                            .frame(width: 46, alignment: .leading)
                        Text(row.merchant).lineLimit(1)
                        Spacer()
                        Text(money(row.amount, account.currency, cents: true)).monospacedDigit()
                        RowDisclosure()
                    }.contentShape(Rectangle())
                }.font(.role(.body)).buttonStyle(.plain).accessibilityIdentifier("account-entry-" + row.id)
            }
            Divider()
            HStack(spacing: 18) {
                let latest = rows.first?.date ?? account.asOf
                LedgerLink(title: "Open " + latest.formatted(.dateTime.month(.wide).year()) + " in the ledger") {
                    state.openLedger(accountID: account.id, month: latest)
                }.accessibilityIdentifier("account-open-ledger")
                if account.id.hasPrefix("manual-") || account.id.hasPrefix("csv:") {
                    Button("Import statement") { state.addStatement(forAccountID: account.id) }
                        .buttonStyle(.plain).font(.role(.body)).foregroundStyle(Color.textSecondary)
                        .accessibilityIdentifier("account-import-statement")
                }
            }
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
         .background(Color.rule.opacity(0.17), in: RoundedRectangle(cornerRadius: 5)).padding(.bottom, 10)
    }
}

private struct AccountReportHistory: View {
    let account: FinancialAccount
    let reports: [AccountBalance]

    var body: some View {
        let latest = AccountBalance(accountID: account.id, date: account.asOf, amount: account.balance)
        let all = reports.filter { $0.accountID == account.id } + [latest]
        let groups = Dictionary(grouping: all) { Calendar.current.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
        let months = groups.values.compactMap { $0.max { $0.date < $1.date } }.sorted { $0.date < $1.date }.suffix(6)
        if let start = months.first, let end = months.last, months.count >= 2 {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Caption("Balance reports")
                    Text(start.date.formatted(.dateTime.month(.abbreviated).year()) + "–" + end.date.formatted(.dateTime.month(.abbreviated).year()))
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                Chart(months, id: \.date) { point in
                    LineMark(x: .value("Report", point.date), y: .value("Balance", amountValue(point.amount)))
                        .foregroundStyle(Color.accent).lineStyle(StrokeStyle(lineWidth: 1.5))
                    PointMark(x: .value("Report", point.date), y: .value("Balance", amountValue(point.amount)))
                        .foregroundStyle(Color.accent).symbolSize(17)
                }.chartYAxis(.hidden).chartXAxis(.hidden).chartYScale(domain: .automatic(includesZero: false))
                 .frame(maxWidth: 160).frame(height: 32).accessibilityLabel("Monthly balance reports for " + account.name)
            }.padding(.bottom, 4)
        }
    }
}

private struct BalanceSummary: View {
    let accounts: [FinancialAccount]
    let currency: String
    var partial = false
    var body: some View {
        let assets = accounts.reduce(Decimal.zero) { $0 + max(0, $1.balance) }
        let debt = accounts.reduce(Decimal.zero) { $0 - min(0, $1.balance) }
        HStack(alignment: .bottom, spacing: Space.x10) {
            Figure(label: "Assets", value: money(assets, currency))
            Figure(label: "Liabilities", value: money(debt, currency))
            Figure(label: partial ? "Reported net balance" : "Net balance", value: money(assets - debt, currency))
            Spacer(minLength: 0)
        }.padding(.vertical, Space.x1)
    }
}

struct NetWorthView: View {
    let state: AppState
    @State private var length = 6
    @State private var focus: Date?

    var body: some View {
        let history = state.analytics.balanceBridge(ending: state.periodEnd, months: length)
        let selected = history.first { $0.date == focus } ?? history.last
        let date = selected?.days.last?.date ?? state.periodEnd
        let cutoff = min(state.periodEnd, Calendar.current.dateInterval(of: .day, for: date)?.end.addingTimeInterval(-0.001) ?? date)
        let reported = state.analytics.reportedAccounts(asOf: cutoff)
        let accounts = state.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }
        VStack(alignment: .leading, spacing: 19) {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Caption("Net worth history")
                    Spacer()
                    Picker("History range", selection: $length) {
                        Text("3 months").tag(3); Text("6 months").tag(6); Text("1 year").tag(12)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("worth-history-range")
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(selected?.closing.map { money($0, state.currency, cents: true) } ?? "—")
                        .font(.role(.title)).monospacedDigit()
                        .accessibilityIdentifier("worth-selected-value")
                    Text(date.formatted(.dateTime.month(.abbreviated).day().year()))
                        .font(.role(.body)).foregroundStyle(Color.textSecondary)
                }
                if !accounts.isEmpty {
                    WorthHistoryChart(history: history, focus: selected?.date, currency: state.currency, select: { focus = $0 })
                } else { Text("Add an account balance to start tracking net worth.").font(.role(.body)) }
                if let selected {
                    if selected.closing == nil {
                        Text("A total will appear once every account in \(state.currency) has a balance report.")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    } else if selected.high == nil {
                        Text("This closing balance carries forward the latest available reports.")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    }
                }
            }.padding(16)
             .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.rule, lineWidth: 1) }
            HStack {
                Text("Balance sheet").font(.role(.heading))
                Spacer()
                Text("\(reported.count) of \(accounts.count) accounts reported").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }
            if !reported.isEmpty {
                BalanceSummary(accounts: reported, currency: state.currency, partial: reported.count < accounts.count)
                    .accessibilityLabel("Reported account balances")
            }
            if !accounts.isEmpty {
                accountBreakdown(accounts: accounts, reported: reported, month: selected?.date ?? state.selectionDate)
            }
        }.foregroundStyle(Color.text)
        .onChange(of: state.currency) { focus = nil }.onChange(of: state.selectionDate) { focus = nil }
        .onChange(of: length) { focus = nil }.onChange(of: state.isSample) { focus = nil }
    }

    private func accountBreakdown(accounts: [FinancialAccount], reported: [FinancialAccount], month: Date) -> some View {
        let byID = Dictionary(uniqueKeysWithValues: reported.map { ($0.id,$0) })
        return VStack(alignment: .leading, spacing: 0) {
            Rule()
            ForEach(accounts.sorted { ($0.name, $0.id) < ($1.name, $1.id) }) { account in
                Button { state.openLedger(accountID: account.id, month: month) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: account.kind.ledgerSymbol).foregroundStyle(Color.textSecondary).frame(width: 22)
                        Text(account.name).font(.role(.body))
                        Spacer()
                        if let record = byID[account.id] {
                            Text(record.asOf.formatted(date: .abbreviated, time: .omitted)).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                            Text(money(record.balance, account.currency, cents: true)).monospacedDigit().fontWeight(.semibold)
                        } else { Text("No report").font(.role(.caption)).foregroundStyle(Color.textSecondary) }
                        RowDisclosure()
                    }.padding(.vertical, 9).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("worth-account-" + account.id)
                Rule()
            }
        }
    }
}

private struct WorthHistoryChart: View {
    let history: [BalanceBridgeMonth]
    let focus: Date?
    let currency: String
    let select: (Date) -> Void
    @State private var plotLeft: CGFloat = 36
    @State private var plotRight: CGFloat = 0

    var body: some View {
        let focusIndex = history.firstIndex { $0.date == focus }
        let values = history.compactMap(\.closing).map(amountValue)
        let low = values.min() ?? 0, high = values.max() ?? 1
        let pad = max((high - low) * 0.16, abs(high) * 0.009, 1)
        VStack(alignment: .leading, spacing: 4) {
            Chart {
                ForEach(Array(history.enumerated()), id: \.element.date) { index, month in
                    if let amount = month.closing {
                        LineMark(x: .value("Month", Double(index)), y: .value("Net worth", amountValue(amount)))
                            .foregroundStyle(Color.accent).lineStyle(StrokeStyle(lineWidth: 2))
                        PointMark(x: .value("Month", Double(index)), y: .value("Net worth", amountValue(amount)))
                            .symbolSize(month.date == focus ? 36 : 12)
                            .foregroundStyle(month.low != nil ? Color.accent : Color.textSecondary)
                    }
                }
                if let focusIndex { RuleMark(x: .value("Selected month", Double(focusIndex))).lineStyle(StrokeStyle(dash: [2,3])).foregroundStyle(Color.text.opacity(0.3)) }
            }
            .chartXScale(domain: -0.5...(Double(max(1, history.count)) - 0.5), range: .plotDimension(startPadding: 0, endPadding: 0))
            .chartYScale(domain: (low-pad)...(high+pad))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.8, dash: [2,3])).foregroundStyle(Color.text.opacity(0.2))
                if let value = v.as(Double.self) { AxisValueLabel { Text(value.formatted(.currency(code: currency).notation(.compactName))) } }
            } }
            .chartXSelection(value: Binding<Double?>(get: { focusIndex.map(Double.init) }, set: { x in
                guard let x, !history.isEmpty else { return }
                let i = min(history.count - 1, max(0, Int(x.rounded())))
                select(history[i].date)
            }))
            .chartBackground { proxy in
                GeometryReader { geo in
                    if let anchor = proxy.plotFrame {
                        let frame = geo[anchor]
                        Color.clear.onChange(of: frame, initial: true) {
                            plotLeft = max(0, frame.minX)
                            plotRight = max(0, geo.size.width - frame.maxX)
                        }
                    }
                }
            }
            .frame(height: 152).accessibilityLabel("Monthly net worth in \(currency)")
            HStack(spacing: 1) {
                ForEach(history) { month in
                    let selected = month.date == focus
                    Button { select(month.date) } label: {
                        Text(month.date.formatted(.dateTime.month(.abbreviated))).font(.role(.caption)).fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(selected ? Color.accent : Color.textSecondary).padding(.vertical, 4).frame(maxWidth: .infinity)
                            .overlay(alignment: .bottom) { if selected { Capsule().fill(Color.accent).frame(width: 18, height: 2) } }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(month.date.formatted(.dateTime.month(.wide).year()))
                        .accessibilityValue(month.closing.map { money($0, currency, cents: true) } ?? "No complete balance")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("worth-month-" + String(Calendar.current.component(.month, from: month.date)))
                }
            }.padding(.leading, plotLeft).padding(.trailing, plotRight)
        }
    }
}
