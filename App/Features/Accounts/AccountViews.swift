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

extension FinancialAccount {
    var ledgerSymbol: String { isProperty ? "key" : kind.ledgerSymbol }
}

extension AppState {
    /// An account's name with its bank and last four digits, so two cards both called "Credit Card" can be told apart.
    func label(for account: FinancialAccount) -> String {
        var parts = [account.name]
        if !account.institution.isEmpty, !account.name.localizedCaseInsensitiveContains(account.institution) { parts.append(account.institution) }
        if let digits = overlay.accountSuffixes[account.id], !account.name.contains(digits) { parts.append("ending " + digits) }
        return parts.joined(separator: ", ")
    }
}

private enum AccountScope: String, CaseIterable {
    case all = "All accounts", assets = "Assets", debt = "Liabilities"
    func includes(_ account: FinancialAccount) -> Bool {
        switch self { case .all: true; case .assets: account.balance >= 0; case .debt: account.balance < 0 }
    }
}

private struct AccountSummary: Sendable {
    let position: BalancePosition
    let reports: [String: [Date: AccountBalance]]
    let recent: [String: [LedgerTransaction]]
    let coverage: [String: AccountCoverage]
    let months: [Date]

    init(ledger: LedgerSnapshot, query: BalanceQuery) {
        let accounts = LedgerAnalytics(snapshot: ledger, currency: query.currency, calendar: query.calendar)
            .reportedAccounts(asOf: query.through)
        let analytics = LedgerAnalytics(snapshot: ledger, currency: query.currency, calendar: query.calendar)
        coverage = Dictionary(analytics.accountCoverage(through: query.through).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = query.calendar.dateInterval(of: .month, for: query.through)?.start ?? query.through
        months = (-11...0).compactMap { query.calendar.date(byAdding: .month, value: $0, to: current) }
        let all = ledger.accounts.filter { $0.currency.uppercased() == query.currency }
        position = BalancePosition(accounts: accounts, all: all, through: query.through)
        let history = Dictionary(grouping: ledger.balances, by: \.accountID)
        var monthly = [String: [Date: AccountBalance]]()
        for account in accounts {
            monthly[account.id] = account.monthlyBalances(in: history[account.id] ?? [], through: query.through, calendar: query.calendar)
        }
        reports = monthly
        let ids = Set(accounts.map(\.id))
        let rows = ledger.transactions.filter { $0.date <= query.through && ids.contains($0.accountID) }
        recent = Dictionary(grouping: rows, by: \.accountID).mapValues { entries in
            Array(entries.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(4))
        }
    }
}

struct AccountsView: View {
    let state: AppState
    @State private var expanded: String?
    @State private var scope = AccountScope.all
    @State private var merge: MergeRequest?
    @State private var renaming: FinancialAccount?
    @State private var newName = ""
    @State private var loaded: BalanceQuery?
    @State private var report: AccountSummary?

    var body: some View {
        let query = BalanceQuery(state)
        Group {
            if loaded != query {
                ProgressView("Preparing accounts").frame(maxWidth: .infinity).padding(Space.x8)
            } else if let report {
                content(report)
            } else {
                Label("Couldn’t load balances. Reopen Accounts to try again.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color.attention)
            }
        }
        .task(id: query) {
            let ledger = state.snapshot
            let value = try? await state.screenReport(for: query) { AccountSummary(ledger: ledger, query: query) }
            guard !Task.isCancelled, !state.isLocked, state.isReady, BalanceQuery(state) == query else { return }
            report = value
            loaded = query
        }
        .sheet(isPresented: Bindable(state).addingProperty) { AddPropertySheet(state: state) }
        .onChange(of: state.currency) { expanded = nil; scope = .all; merge = nil }
        .onChange(of: state.isSample) { expanded = nil; scope = .all; merge = nil }
    }

    @ViewBuilder private func content(_ report: AccountSummary) -> some View {
        let accounts = report.position.accounts
        let held = accounts.filter { !$0.isEnteredByHand }
        let groups = Dictionary(grouping: held.filter(scope.includes)) { $0.institution }
        VStack(alignment: .leading, spacing: PS.gap) {
            if !accounts.isEmpty {
                NetWorthView(state: state)
            }
            PropertyView(state: state, accounts: accounts).reportSurface()
            VStack(alignment: .leading, spacing: Space.x5) {
            ViewThatFits(in: .horizontal) {
                HStack { Text("Accounts by institution").font(.role(.heading)).fixedSize(); Spacer(); scopePicker }
                VStack(alignment: .leading, spacing: Space.x2) { Text("Accounts by institution").font(.role(.heading)); scopePicker }
            }
            if accounts.isEmpty && !report.position.missing.isEmpty {
                Caption("No balance reported through today for " + ListFormatter.localizedString(byJoining: report.position.missing.map(\.name)) + ".")
                LedgerLink(title: "Add a balance") { state.add() }
            } else if groups.isEmpty {
                EmptyMessage(symbol: "building.columns", title: held.isEmpty ? "Add your first account" : "No accounts in this group",
                             detail: held.isEmpty ? "Connect a bank, import a statement, or enter a balance." : "Choose another account group.",
                             scene: held.isEmpty ? .harbour : nil) {
                    if held.isEmpty { Button("Add account") { state.add() }.buttonStyle(PulseAction(primary: true)) }
                }
            }
            ForEach(groups.keys.sorted(), id: \.self) { institution in
                let members = (groups[institution] ?? []).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Caption(institution.isEmpty ? "Unspecified institution" : institution)
                        Spacer()
                        Text("\(members.count) \(members.count == 1 ? "account" : "accounts")")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    }.padding(.bottom, Space.x2)
                    Rule()
                    ForEach(members) { account in
                        accountRow(account, reports: report.reports[account.id] ?? [:], recent: report.recent[account.id] ?? [],
                                   coverage: report.coverage[account.id].map { coverageNote($0, months: report.months) })
                    }
                }
            }
            if state.journal != nil {
                let excluded = state.rawSnapshot.accounts.filter { (state.overlay.evidence.ownership[$0.id] ?? .owned) != .owned }
                if !excluded.isEmpty {
                    Rule()
                    SectionHeader("Outside my finances", info: "These accounts are saved and excluded from totals. Include an account to restore its balances and activity.")
                    ForEach(excluded) { account in
                        HStack {
                            Text(state.overlay.accountNames[account.id] ?? account.name)
                            Caption([account.institution, account.currency].filter { !$0.isEmpty }.joined(separator: ", "))
                            Spacer()
                            Button("Include in my finances") { state.setOwnership(.owned, for: account.id) }
                                .buttonStyle(.pressable).foregroundStyle(Color.accent)
                        }
                    }
                }
            }
            AccountMatchesView(state: state, merge: $merge)
            ImportHistoryView(state: state)
            }.reportSurface()
        }.foregroundStyle(Color.text)
        .alert("Rename account", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { account in
            TextField("Account name", text: $newName)
            Button("Save") { state.renameAccount(account.id, to: newName) }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if state.overlay.accountNames[account.id] != nil {
                Button("Use original name") { state.renameAccount(account.id, to: nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The new name appears everywhere in Stashed. Your bank’s records don’t change.") }
    }

    /// Which of the last 12 months the account has activity for.
    private func coverageNote(_ account: AccountCoverage, months: [Date]) -> CoverageNote {
        guard let start = account.start else { return CoverageNote("No transactions recorded for this account", incomplete: true) }
        let first = "Records from " + start.formatted(.dateTime.month(.abbreviated).year())
        let missing = months.filter { $0 >= start && !account.record(in: $0).hasActivityRecord }
        guard !missing.isEmpty else { return CoverageNote(first + ", no gaps in the last 12 months") }
        return CoverageNote(first + ". No activity recorded in " + (missing.count > 3 ? "\(missing.count) of the last 12 months"
            : ListFormatter.localizedString(byJoining: missing.map { $0.formatted(.dateTime.month(.wide).year()) })), incomplete: true)
    }

    private var scopePicker: some View {
        Picker("Show accounts", selection: $scope) {
            ForEach(AccountScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("accounts-scope")
    }

    @ViewBuilder private func accountRow(_ account: FinancialAccount, reports: [Date: AccountBalance], recent: [LedgerTransaction], coverage: CoverageNote?) -> some View {
        Button {
            expanded = expanded == account.id ? nil : account.id
        } label: {
            HStack(spacing: Space.x3) {
                AccountLabel(account, digits: state.overlay.accountSuffixes[account.id], detail: account.kind.title)
                Spacer(minLength: 6)
                let trail = reportMonths(ending: account.asOf).map { reports[$0]?.amount }
                if trail.compactMap({ $0 }).count > 1 {
                    let first = trail.compactMap { $0 }.first ?? 0, last = trail.compactMap { $0 }.last ?? 0
                    ViewThatFits(in: .horizontal) {
                        Sparkline(points: trail, tint: last == first ? .dataNeutral : last > first ? .gain : .loss, showsZero: account.balance < 0)
                            .frame(width: 120, height: 30)
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                VStack(alignment: .trailing, spacing: Space.x1) {
                    Text(money(account.balance, account.currency, cents: true)).font(.role(.bodyStrong)).monospacedDigit()
                    Text(account.asOf.formatted(date: .abbreviated, time: .omitted)).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Image(systemName: expanded == account.id ? "chevron.up" : "chevron.down").font(.role(.caption))
            }.padding(.vertical, Space.x3).contentShape(Rectangle())
        }.buttonStyle(.row).accessibilityLabel("\(account.name), \(money(account.balance, account.currency, cents: true))")
         .accessibilityHint("Shows balance reports and recent activity")
         .accessibilityIdentifier("account-row-" + account.id)
        if expanded == account.id { accountDetail(account, reports: reports, rows: recent, coverage: coverage) }
        Rule()
    }

    private func accountDetail(_ account: FinancialAccount, reports: [Date: AccountBalance], rows: [LedgerTransaction], coverage: CoverageNote?) -> some View {
        return VStack(alignment: .leading, spacing: Space.x3) {
            if let coverage { coverage.accessibilityIdentifier("account-coverage") }
            AccountReportHistory(account: account, reports: reports) { month in
                state.openLedger(accountID: account.id, month: month)
            }
            if state.journal != nil {
                HStack {
                    Caption("Included in balances, spending and income")
                    Spacer()
                    Button("This account isn’t mine") { state.setOwnership(.external, for: account.id) }
                        .buttonStyle(.pressable).foregroundStyle(Color.accent)
                        .help("Remove this account from reports. Restore it below the account list at any time.")
                }
            }
            Caption("Recent activity")
            if rows.isEmpty { Text("No transactions recorded.").font(.role(.body)).foregroundStyle(Color.textSecondary) }
            ForEach(rows.prefix(4)) { row in
                Button { state.openLedger(transaction: row) } label: {
                    HStack(spacing: Space.x3) {
                        Text(row.date.formatted(.dateTime.month(.abbreviated).day())).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                            .frame(width: 46, alignment: .leading)
                        Text(row.displayName).lineLimit(1)
                        Spacer()
                        Text(money(row.amount, account.currency, cents: true)).monospacedDigit()
                        RowDisclosure()
                    }.contentShape(Rectangle())
                }.font(.role(.body)).buttonStyle(.row).accessibilityIdentifier("account-entry-" + row.id)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.x5) { actions(account, latest: rows.first?.date ?? account.asOf) }.fixedSize()
                VStack(alignment: .leading, spacing: Space.x3) { actions(account, latest: rows.first?.date ?? account.asOf) }
            }
        }.padding(Space.x4).frame(maxWidth: .infinity, alignment: .leading)
         .background(Color.well, in: RoundedRectangle(cornerRadius: Radius.element)).padding(.bottom, Space.x3)
    }

    @ViewBuilder private func actions(_ account: FinancialAccount, latest: Date) -> some View {
        LedgerLink(title: "Open " + latest.formatted(.dateTime.month(.wide).year()) + " in Transactions") {
            state.openLedger(accountID: account.id, month: latest)
        }.accessibilityIdentifier("account-open-ledger")
        Button("Import statement") { state.addStatement(forAccountID: account.id) }
            .buttonStyle(.pressable).font(.role(.body)).foregroundStyle(Color.textSecondary)
            .accessibilityIdentifier("account-import-statement")
        Button("Rename") { newName = account.name; renaming = account }
            .buttonStyle(.pressable).font(.role(.body)).foregroundStyle(Color.textSecondary)
            .accessibilityIdentifier("account-rename")
        let reported = state.rawSnapshot.accounts.first { $0.id == account.id }?.kind ?? account.kind
        Menu("Type: " + account.kind.title) {
            ForEach(AccountKind.allCases, id: \.self) { kind in
                Button(kind.title + (kind == reported ? " (from your bank)" : "")) { state.setAccountKind(kind, for: account.id) }
                    .disabled(kind == account.kind)
            }
        }.menuStyle(.borderlessButton).fixedSize().accessibilityIdentifier("account-kind")
            .help("Correct the account type. Your choice stays when the account syncs.")
        let others = state.snapshot.accounts.filter {
            $0.id != account.id && !$0.isEnteredByHand && $0.currency.caseInsensitiveCompare(account.currency) == .orderedSame &&
            (AppState.isStatementAccount($0) || AppState.isStatementAccount(account))
        }
        if !others.isEmpty, !state.isSample {
            Menu("Merge with another account") {
                ForEach(others) { other in
                    Button(state.label(for: other)) {
                        merge = MergeRequest(first: account, second: other)
                    }
                }
            }.menuStyle(.borderlessButton).fixedSize().accessibilityIdentifier("account-merge")
        }
    }
}

/// Six calendar slots, including every gap, ending at the account's latest actual report.
private func reportMonths(ending date: Date) -> [Date] {
    let calendar = Calendar.current
    guard let end = calendar.dateInterval(of: .month, for: date)?.start else { return [] }
    return (-5...0).compactMap { calendar.date(byAdding: .month, value: $0, to: end) }
}

private struct AccountReportHistory: View {
    let account: FinancialAccount
    let reports: [Date: AccountBalance]
    let select: (Date) -> Void

    var body: some View {
        let months = reportMonths(ending: account.asOf)
        let values = months.map { reports[$0]?.amount }
        if values.compactMap({ $0 }).count > 1 {
            Caption("Balance reports")
            GeometryReader { proxy in
                Sparkline(points: values, tint: .accent)
                    .padding(.horizontal, max(0, proxy.size.width / CGFloat(2 * months.count) - 3))
            }.frame(height: 68).accessibilityHidden(true)
            HStack(spacing: 0) {
                ForEach(months, id: \.self) { month in
                    let amount = reports[month]?.amount
                    Button { select(month) } label: {
                        Text(month.formatted(.dateTime.month(.abbreviated))).font(.role(.caption))
                            .frame(maxWidth: .infinity, minHeight: Metrics.minimumTarget)
                    }.buttonStyle(.pressable).disabled(amount == nil)
                        .help(amount.map { money($0, account.currency, cents: true) } ?? "No report")
                        .accessibilityLabel(month.formatted(.dateTime.month(.wide).year()))
                        .accessibilityValue(amount.map { money($0, account.currency, cents: true) } ?? "No report")
                }
            }
        }
    }
}
