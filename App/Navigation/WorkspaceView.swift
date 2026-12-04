import SwiftUI
import FinanceCore

struct WorkspaceView: View {
    @Bindable var state: AppState
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var section = OverviewSection.top
    @State private var jump: OverviewJump?
    /// The account whose transactions the sidebar opened, while Transactions still shows it.
    @State private var sidebarAccount: String?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            // A native source list: system selection, keyboard navigation, vibrancy and
            // the user's own accent colour. Screens first, then the accounts as a balance sheet.
            let groups = state.isReady ? AccountGroup.groups(state.snapshot.accounts, currency: state.currency) : []
            List(selection: selection) {
                Section("Finances") {
                    ForEach(Destination.finances) { destinationRow($0) }
                }
                Section("Planning") {
                    ForEach(Destination.planning) { destinationRow($0) }
                }
                SidebarAccountSections(groups: groups, currency: state.currency)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top, spacing: 0) {
                workspaceSwitcher.padding(.horizontal, Space.x3).padding(.vertical, Space.x2)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: Space.x3) {
                    if !groups.isEmpty {
                        SidebarNetWorth(total: groups.reduce(0) { $0 + $1.total }, currency: state.currency) {
                            selection.wrappedValue = .destination(.netWorth)
                        }
                        Rule()
                    }
                    Button { openSettings() } label: {
                        Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless).foregroundStyle(.textSecondary)
                }
                .padding(.horizontal, Space.x4).padding(.vertical, Space.x3)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 300)
        } detail: {
            VStack(spacing: 0) {
                if let notice = state.notice { noticeBanner(notice) }
                if !state.isReady {
                    if state.isLocked || (!state.isSample && !state.isBusy) {
                        LockedWorkspaceView(state: state)
                    } else {
                        ProgressView("Opening workspace").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if state.destination == .overview {
                    OverviewView(state: state, section: $section, jump: $jump).id(state.isSample)
                } else if state.destination == .workbook {
                    WorkbookView(state: state).id(state.isSample)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.x6) {
                            HStack(alignment: .center) {
                                VStack(alignment: .leading, spacing: Space.x1) {
                                    Text(state.destination.rawValue)
                                        .font(.role(.title)).accessibilityAddTraits(.isHeader)
                                    Text(state.destination.subtitle).font(.role(.body)).foregroundStyle(Color.textSecondary)
                                }
                                Spacer()
                                if [.transactions, .recurring, .budgets, .netWorth, .cards, .insights].contains(state.destination) {
                                    periodPicker
                                }
                            }
                            detail
                        }
                        .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x6)
                        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset).frame(maxWidth: .infinity)
                    }.id(state.destination)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.text)
            .background(Color.canvas.ignoresSafeArea())
            .sheet(item: vaultSheet) { sheet in
                switch sheet {
                case .recoveryKey:
                    if let key = state.pendingRecoveryKey { RecoveryKeySheet(state: state, key: key) }
                case .restore: RestoreBackupSheet(state: state)
                }
            }
            .toolbar(removing: .title)
            .toolbar {
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: Space.x1) {
                        if state.isBusy { ProgressView().controlSize(.small) }
                        else { Image(systemName: "lock").imageScale(.small) }
                        Text("Local workspace")
                    }.font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    .help("Your ledger is stored encrypted on this Mac and never leaves it.")
                }.sharedBackgroundVisibility(.hidden)
                if state.destination == .overview {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            jumpButton("Cash flow", "point.3.connected.trianglepath.dotted", .flow)
                            jumpButton("Balance movement", "chart.xyaxis.line", .balance)
                            jumpButton("Transaction ledger", "list.bullet", .ledger)
                        } label: { Label("Overview sections", systemImage: "list.bullet.indent") }
                        .accessibilityLabel("Overview sections").accessibilityIdentifier("overview-sections")
                    }
                }
                if state.currencies.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        Picker("Currency", selection: $state.currency) {
                            ForEach(state.currencies, id: \.self) { Text($0).tag($0) }
                        }.fixedSize().accessibilityLabel("Display currency")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { state.ask() } label: {
                        Label("Ask", systemImage: "text.magnifyingglass").labelStyle(.titleAndIcon)
                    }
                        .disabled(!state.isReady || state.isLocked || state.snapshot.accounts.isEmpty)
                        .accessibilityIdentifier("toolbar-ask").help("Ask a question in the workbook (⌘K)")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { state.add() } label: {
                        Label("Add data", systemImage: "plus").labelStyle(.titleAndIcon)
                    }
                        .disabled(state.isBusy || state.isLocked)
                        .accessibilityLabel("Add data").help("Connect a bank, import a statement, or add an account")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 830, minHeight: 580)
        .sheet(isPresented: $state.showingAddData, onDismiss: state.didDismissDataSheet) { AddDataView(state: state) }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, state.isReady, !state.isBusy, !state.isLocked,
                  urls.allSatisfy(StatementDocument.supports) else { return false }
            state.addStatements(urls)
            return true
        }
        .alert("Stashed", isPresented: Binding(get: { state.errorMessage != nil && !state.showingAddData }, set: { if !$0 { state.errorMessage = nil } })) {
            Button("OK") { state.errorMessage = nil }
        } message: { Text(state.errorMessage ?? "") }
        .onChange(of: state.destination) { _, destination in
            if destination != .overview { section = .top; jump = nil }
            if destination != .transactions { sidebarAccount = nil }
        }
        .onChange(of: state.isSample) { section = .top; jump = nil }
    }

    /// A new recovery key takes priority over a restore, and both wait for the data sheet to close.
    private var vaultSheet: Binding<VaultSheet?> {
        Binding(get: {
            if state.showingAddData { return nil }
            if state.pendingRecoveryKey != nil { return .recoveryKey }
            return state.showingRestore ? .restore : nil
        }, set: { sheet in
            guard sheet == nil else { return }
            if state.pendingRecoveryKey != nil { state.pendingRecoveryKey = nil }
            else { state.showingRestore = false }
        })
    }

    /// Sidebar selection. Choosing Overview again returns it to the top; choosing an account
    /// opens its transactions, and choosing Transactions again clears that account's filter.
    private var selection: Binding<SidebarItem?> {
        Binding(get: {
            if let sidebarAccount, state.destination == .transactions { return .account(sidebarAccount) }
            return .destination(state.destination)
        }, set: { item in
            switch item {
            case .account(let id):
                sidebarAccount = id
                state.openLedger(accountID: id)
            case .destination(let destination):
                let leavingAccount = sidebarAccount != nil && destination == .transactions
                sidebarAccount = nil
                if leavingAccount { state.openLedger(); return }
                state.ledgerRequest = nil
                state.destination = destination
                if destination == .overview { section = .top; jump = OverviewJump(section: .top) }
            case nil:
                return
            }
        })
    }

    private func destinationRow(_ item: Destination) -> some View {
        Label(item.rawValue, systemImage: item.symbol)
            .badge(item == .review ? state.reviewCount : 0)
            .tag(SidebarItem.destination(item))
            .accessibilityIdentifier(item == .overview ? "rail-top" : "destination-" + String(describing: item))
    }

    private func jumpButton(_ title: String, _ symbol: String, _ target: OverviewSection) -> some View {
        Button {
            section = target
            jump = OverviewJump(section: target)
        } label: {
            Label(title, systemImage: symbol)
        }.accessibilityLabel(title)
        .accessibilityIdentifier("rail-" + String(describing: target))
    }

    private var workspaceSwitcher: some View {
        Menu {
            Button("Sample workspace") { state.openSample() }
            Button("Personal workspace") { Task { await state.openPersonal() } }
        } label: {
            HStack(spacing: Space.x2) {
                StashedMark().frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Stashed").font(.role(.heading))
                    Text(state.isSample ? "Sample" : "Personal")
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 1)
                Image(systemName: "chevron.up.chevron.down").font(.role(.caption))
                    .foregroundStyle(Color.textSecondary)
            }.padding(.horizontal, Space.x1).padding(.vertical, Space.x1).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .disabled(state.isBusy).accessibilityLabel("Switch workspace")
        .accessibilityValue(state.isSample ? "Sample workspace" : "Personal workspace")
    }

    private var periodPicker: some View {
        Menu(state.selectionDate.formatted(.dateTime.month(.wide).year())) {
            ForEach(state.months, id: \.self) { month in
                Button(month.formatted(.dateTime.month(.wide).year())) { state.selectionDate = month }
            }
        }.fixedSize().accessibilityLabel("Select month")
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack {
            Image(systemName: "info.circle")
            Text(text).textSelection(.enabled)
            Spacer()
            Button { state.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("Dismiss message")
        }.font(.role(.body)).padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x2).background(Color.well)
    }

    @ViewBuilder private var detail: some View {
        switch state.destination {
        case .overview: EmptyView()
        case .accounts: AccountsView(state: state)
        case .review: ReviewView(state: state)
        case .transactions: TransactionsView(state: state)
        case .recurring: RecurringView(state: state)
        case .netWorth: NetWorthView(state: state)
        case .history: HistoryView(state: state)
        case .workbook: EmptyView()
        case .budgets, .savings, .cards, .shopping, .insights: PlanningView(state: state)
        }
    }
}
