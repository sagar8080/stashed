import SwiftUI
import FinanceCore

struct WorkspaceView: View {
    @Bindable var state: AppState
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var section = OverviewSection.top
    @State private var jump: OverviewJump?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            VStack(spacing: 0) {
                workspaceSwitcher.padding(.top, 7).padding(.bottom, 17)
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        sidebarGroup("Finances")
                        ForEach(Destination.finances) { item in
                            destinationButton(item)
                        }
                        sidebarGroup("Planning").padding(.top, 16)
                        ForEach(Destination.planning) { item in destinationButton(item) }
                    }.padding(.top, 2)
                }.scrollIndicators(.hidden)
                Divider().padding(.bottom, 7)
                Button { openSettings() } label: { sidebarLabel("Settings", "gearshape", selected: false) }
                    .buttonStyle(.plain).padding(.bottom, 12)
            }
            .padding(.horizontal, 8)
            .background(OverviewStyle.sidebar.ignoresSafeArea())
            .navigationSplitViewColumnWidth(min: 166, ideal: 180, max: 220)
            .toolbar(removing: .sidebarToggle)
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
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            HStack(alignment: .center) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(state.destination.rawValue)
                                        .font(.system(size: 28, weight: .semibold)).tracking(-0.9)
                                    Text(state.destination.subtitle).font(.callout).foregroundStyle(Ink.secondary)
                                }
                                Spacer()
                                if [.transactions, .recurring, .budgets, .netWorth, .cards, .insights].contains(state.destination) {
                                    periodPicker
                                }
                            }
                            detail
                        }.padding(.horizontal, 28).padding(.vertical, 23).frame(maxWidth: 1500).frame(maxWidth: .infinity)
                    }.id(state.destination)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OverviewStyle.paper.ignoresSafeArea())
            .sheet(item: vaultSheet) { sheet in
                switch sheet {
                case .recoveryKey:
                    if let key = state.pendingRecoveryKey { RecoveryKeySheet(state: state, key: key) }
                case .restore: RestoreBackupSheet(state: state)
                }
            }
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button {
                        withAnimation { visibility = visibility == .detailOnly ? .all : .detailOnly }
                    } label: { Image(systemName: "sidebar.left") }
                    .accessibilityLabel("Toggle sidebar").help("Toggle sidebar")
                }
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 9) {
                        Text(Destination.planning.contains(state.destination) ? "Planning" : "Finances")
                            .foregroundStyle(OverviewStyle.muted)
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .medium))
                            .foregroundStyle(OverviewStyle.muted)
                        Text(state.destination.rawValue).fontWeight(.medium)
                    }.font(.system(size: 12)).accessibilityElement(children: .combine)
                }.sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    HStack(spacing: 7) {
                        if state.isBusy { ProgressView().controlSize(.small) }
                        else { Image(systemName: "lock").imageScale(.small) }
                        Text("Local workspace")
                    }.font(.caption).foregroundStyle(OverviewStyle.muted)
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
                    Button { state.add() } label: {
                        HStack(spacing: 5) { Image(systemName: "plus"); Text("Add data") }
                    }
                        .disabled(state.isBusy || state.isLocked)
                        .accessibilityLabel("Add data").help("Connect a bank, import a statement, or add an account")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(OverviewStyle.accent).foregroundStyle(OverviewStyle.ink)
        .preferredColorScheme(.light)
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

    private func sidebarGroup(_ title: String) -> some View {
        Text(title).font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(OverviewStyle.muted)
            .padding(.leading, 9).padding(.bottom, 5)
    }

    private func destinationButton(_ item: Destination) -> some View {
        let selected = state.destination == item
        return Button {
            state.ledgerRequest = nil
            state.destination = item
            if item == .overview { section = .top; jump = OverviewJump(section: .top) }
        } label: { sidebarLabel(item.rawValue, item.symbol, selected: selected) }
        .buttonStyle(.plain).accessibilityLabel(item.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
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

    private func sidebarLabel(_ title: String, _ symbol: String, selected: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 13, weight: .regular)).frame(width: 16)
                .foregroundStyle(selected ? OverviewStyle.ink : OverviewStyle.muted)
            Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .regular)).fixedSize()
            Spacer(minLength: 0)
        }.padding(.horizontal, 8).frame(height: 31)
        .foregroundStyle(OverviewStyle.ink)
        .background(selected ? OverviewStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }

    private var workspaceSwitcher: some View {
        Menu {
            Button("Sample workspace") { state.openSample() }
            Button("Personal workspace") { Task { await state.openPersonal() } }
        } label: {
            HStack(spacing: 8) {
                StashedMark().frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Stashed").font(.system(size: 15, weight: .semibold)).tracking(-0.4)
                    Text(state.isSample ? "Sample" : "Personal")
                        .font(.system(size: 10)).foregroundStyle(OverviewStyle.muted).lineLimit(1)
                }
                Spacer(minLength: 1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .medium))
                    .foregroundStyle(OverviewStyle.muted)
            }.padding(.horizontal, 5).padding(.vertical, 3).contentShape(Rectangle())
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
        }.font(.callout).padding(.horizontal, 22).padding(.vertical, 8).background(OverviewStyle.subtle)
    }

    @ViewBuilder private var detail: some View {
        switch state.destination {
        case .overview: EmptyView()
        case .accounts: AccountsView(state: state)
        case .transactions: TransactionsView(state: state)
        case .recurring: RecurringView(state: state)
        case .netWorth: NetWorthView(state: state)
        case .history: HistoryView(state: state)
        case .budgets, .savings, .cards, .shopping, .insights: PlanningView(state: state)
        }
    }
}
