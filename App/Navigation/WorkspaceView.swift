import SwiftUI
import FinanceCore

struct WorkspaceView: View {
    @Bindable var state: AppState
    @State private var connections = false
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var section = OverviewSection.top
    @State private var jump: OverviewJump?
    @State private var pulse = PulseSession()
    @AppStorage("stashedAppearance") private var appearance = "system"
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            pulseSidebar
                .navigationSplitViewColumnWidth(min: 198, ideal: 218, max: 310)
        } detail: {
            VStack(spacing: 0) {
                if state.isReady, !state.workspaceHidden, let notice = state.notice { noticeBanner(notice) }
                // The screens of the current area. In the window, not the toolbar, so they stay
                // in reach when full screen hides the toolbar.
                if state.isReady, !state.workspaceHidden, !state.destination.dashboard, Area(state.destination).destinations.count > 1 {
                    let screens = Area(state.destination).destinations
                    ViewThatFits(in: .horizontal) {
                        PulseTabs(labels: screens.map(\.navigationTitle), value: Binding(
                            get: { screens.firstIndex(of: state.destination) ?? 0 },
                            set: { if screens.indices.contains($0) { open(screens[$0]) } }
                        )).fixedSize()
                        Menu(state.destination.navigationTitle) {
                            ForEach(screens) { screen in
                                Button { open(screen) } label: { Label(screen.navigationTitle, systemImage: screen.symbol) }
                            }
                        }
                    }
                    .accessibilityLabel("Screen").accessibilityIdentifier("area-screens")
                    .frame(maxWidth: Metrics.contentWidth, alignment: .leading)
                    .padding(.horizontal, Metrics.screenInset).padding(.top, Space.x3)
                    .frame(maxWidth: .infinity)
                }
                if !state.isReady {
                    if state.isLocked || (!state.isSample && !state.isBusy) {
                        LockedWorkspaceView(state: state)
                    } else {
                        ProgressView("Opening workspace").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if state.workspaceHidden {
                    VStack(spacing: Space.x5) {
                        Image(systemName: "eye.slash").font(PS.title)
                        Text("Workspace hidden").font(PS.heading)
                        PulseNote("Your workspace is still unlocked.")
                        if state.personalReady {
                            Button("Lock workspace") { state.lock() }.buttonStyle(.pressable).foregroundStyle(PS.accent)
                        }
                        Button("Show workspace") { state.workspaceHidden = false }.buttonStyle(PulseAction(primary: true))
                    }.reportSurface().frame(maxWidth: 450)
                } else if state.destination.dashboard {
                    PulseDashboard(state: state, session: pulse)
                } else if state.destination == .today, !state.reviewIsPrepared {
                    ProgressView("Checking transactions").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if state.destination == .today {
                    TodayView(state: state).id(state.isSample)
                } else if state.destination == .overview {
                    OverviewView(state: state, section: $section, jump: $jump).id(state.isSample)
                } else if state.destination == .workbook {
                    WorkbookView(state: state).id(state.isSample)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.x6) {
                            // Recurring owns its header because its month is a forecast, independent of the ledger.
                            if state.destination != .recurring {
                                ScreenHeader(state.destination.navigationTitle, subtitle: state.destination.subtitle) {
                                    if state.destination == .transactions {
                                        HStack(spacing: Space.x2) {
                                            PulseTabs(labels: ["All time", "Month"], value: Binding(
                                                get: { state.transactionsAllTime ? 0 : 1 },
                                                set: { state.transactionsAllTime = $0 == 0 }
                                            ))
                                            if !state.transactionsAllTime {
                                                MonthStepper(month: $state.selectionDate, months: state.months, latest: state.reference)
                                            }
                                        }
                                    } else if [.budgets, .cards, .insights].contains(state.destination) {
                                        MonthStepper(month: $state.selectionDate, months: state.months, latest: state.reference)
                                    }
                                }
                            }
                            if state.destination == .recurring {
                                detail
                            } else {
                                detail.reportSurface()
                            }
                        }
                        .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x6)
                        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset).frame(maxWidth: .infinity)
                    }.id(state.destination)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(PS.ink).tint(PS.accent)
            .background(PS.canvas.ignoresSafeArea())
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
                    if state.personalReady && !state.workspaceHidden && state.bankPaused {
                        Button { connections.toggle() } label: {
                            Label("Bank sync paused", systemImage: "pause.circle")
                        }.popover(isPresented: $connections) {
                            BankResumeRow(state: state).padding(Space.x4).frame(width: 340)
                        }
                    } else {
                        HStack(spacing: Space.x1) {
                            if state.isBusy { ProgressView().controlSize(.small) }
                            else { Image(systemName: "lock").imageScale(.small) }
                            Text("On this Mac")
                        }.font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        .help("Your personal records are encrypted on this Mac. You choose what to share with an assistant.")
                    }
                }.sharedBackgroundVisibility(.hidden)
                if state.isReady && !state.workspaceHidden && state.destination == .overview {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            jumpButton("Cash flow", "point.3.connected.trianglepath.dotted", .flow)
                            jumpButton("Balance movement", "chart.xyaxis.line", .balance)
                            jumpButton("Transactions", "list.bullet", .ledger)
                        } label: { Label("Overview sections", systemImage: "list.bullet.indent") }
                        .accessibilityLabel("Overview sections").accessibilityIdentifier("overview-sections")
                    }
                }
                if state.isReady && !state.workspaceHidden {
                    ToolbarItem(placement: .primaryAction) {
                        Button { state.workspaceHidden = true } label: {
                            Label("Hide workspace", systemImage: "eye")
                        }.help("Hide this workspace for screen sharing. Use Lock for security.")
                    }
                }
                if state.isReady && !state.workspaceHidden && state.currencies.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        Picker("Currency", selection: $state.currency) {
                            ForEach(state.currencies, id: \.self) { Text($0).tag($0) }
                        }.fixedSize().accessibilityLabel("Display currency")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { state.add() } label: {
                        Label("Add data", systemImage: "plus").labelStyle(.titleAndIcon)
                    }
                        .disabled(state.isBusy || state.isLocked || state.workspaceHidden)
                        .accessibilityLabel("Add data").help("Connect a bank, import a statement, or add an account")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 830, minHeight: 580)
        .task(id: state.reviewPreparation) { await state.prepareReview() }
        .sheet(isPresented: $state.showingStatementReview) {
            if state.personalReady { StatementDraftReview(state: state) }
        }
        .sheet(isPresented: $state.showingAddData, onDismiss: state.didDismissDataSheet) { AddDataView(state: state) }
        .dropDestination(for: URL.self) { urls, _ in
            guard !state.workspaceHidden, !urls.isEmpty, state.isReady, !state.isBusy, !state.isLocked,
                  urls.contains(where: StatementDocument.supports) else { return false }
            state.addStatements(urls)
            return true
        }
        .alert("Stashed", isPresented: Binding(get: { !state.workspaceHidden && state.errorMessage != nil && !state.showingAddData && !state.showingStatementReview }, set: { if !$0 { state.errorMessage = nil } })) {
            Button("OK") { state.errorMessage = nil }
        } message: { Text(state.errorMessage ?? "") }
        .onChange(of: state.destination) { _, destination in
            if destination != .overview { section = .top; jump = nil }
        }
        .onChange(of: state.isSample) { section = .top; jump = nil; pulse = PulseSession() }
        .onChange(of: state.workspaceHidden) { if state.workspaceHidden { connections = false } }
        .onChange(of: state.isReady) {
            if !state.isReady { connections = false; section = .top; jump = nil; pulse = PulseSession() }
        }
        .onChange(of: state.isLocked) { if state.isLocked { pulse = PulseSession() } }
        .onChange(of: state.currency) { pulse = PulseSession() }
        .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
    }

    /// A new recovery key takes priority over a restore, and both wait for the data sheet to close.
    private var vaultSheet: Binding<VaultSheet?> {
        Binding(get: {
            if state.workspaceHidden || state.showingAddData { return nil }
            if state.pendingRecoveryKey != nil { return .recoveryKey }
            return state.showingRestore ? .restore : nil
        }, set: { sheet in
            guard sheet == nil else { return }
            if state.pendingRecoveryKey != nil { state.pendingRecoveryKey = nil }
            else { state.showingRestore = false }
        })
    }

    /// Shows a screen. Opening Overview returns it to the top.
    private func open(_ destination: Destination) {
        state.ledgerRequest = nil
        state.destination = destination
        if destination == .overview { state.overviewMonthly = false; section = .top; jump = OverviewJump(section: .top) }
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

    private var pulseSidebar: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            workspaceSwitcher.padding(.bottom, Space.x3)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x1) {
                    ForEach(Destination.primary) { target in
                        let active = state.destination == target
                        Button {
                            if target == .workbook { state.ask() } else { open(target) }
                        } label: {
                            HStack(spacing: Space.x3) {
                                Image(systemName: target.symbol).font(PS.heading).frame(width: 23)
                                Text(target.navigationTitle).font(active ? PS.strong : PS.text).lineLimit(1)
                                Spacer(minLength: 0)
                                if target == .workbook { Text("⌘K").font(PS.small) }
                            }.padding(.horizontal, Space.x3).frame(height: 43)
                            .foregroundStyle(active ? PS.accent : PS.secondary)
                            .background(active ? PS.tint : Color.clear, in: RoundedRectangle(cornerRadius: 13))
                        }.buttonStyle(.row(radius: 13)).disabled(!state.isReady || state.workspaceHidden)
                        .accessibilityIdentifier("pulse-" + String(describing: target))
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                    if state.isReady && !state.workspaceHidden {
                        Menu {
                            ForEach(Area.allCases.filter { $0 != .ask }) { area in
                                Section(area.rawValue) {
                                    ForEach(area.destinations) { item in
                                        Button { open(item) } label: { Label(item.navigationTitle, systemImage: item.symbol) }
                                    }
                                }
                            }
                        } label: {
                            Label("More tools", systemImage: "ellipsis.circle").font(PS.strong).foregroundStyle(PS.accent)
                        }.menuStyle(.borderlessButton).padding(.horizontal, Space.x3).padding(.vertical, Space.x2)
                        if state.reviewIsPrepared && state.reviewCount > 0 {
                            Button("Review (\(state.reviewCount))") { open(.review) }
                                .buttonStyle(.pressable).foregroundStyle(PS.accent).padding(.leading, Space.x3)
                        }
                        if state.personalReady && !state.statementDrafts.isEmpty {
                            Button("Imports (\(state.statementDrafts.count))") { state.showingStatementReview = true }
                                .buttonStyle(.pressable).disabled(state.isBusy).accessibilityIdentifier("review-statement-drafts")
                        }
                        Divider().padding(.vertical, Space.x2)
                        Button { open(.accounts) } label: {
                            HStack { Text("Accounts").font(PS.strong); Spacer(); Image(systemName: "chevron.right") }
                                .padding(.horizontal, Space.x3)
                        }.buttonStyle(.pressable)
                        let accounts = state.analytics.reportedAccounts(asOf: state.throughToday)
                        ForEach(AccountGroup.groups(accounts, currency: state.currency)) { group in
                            ForEach(group.accounts) { account in
                                Button { state.openLedger(accountID: account.id, allTime: true) } label: {
                                    HStack(spacing: Space.x2) {
                                        Image(systemName: account.pulseSymbol).pulseSymbol(account.pulseColor)
                                        VStack(alignment: .leading, spacing: Space.half) {
                                            Text(account.name).font(PS.strong).lineLimit(1)
                                            Text(money(account.balance, state.currency, cents: true))
                                                .font(PS.small).foregroundStyle(PS.secondary).lineLimit(1).minimumScaleFactor(0.7)
                                        }
                                        Spacer(minLength: 0)
                                    }.padding(Space.x2)
                                }.buttonStyle(.row).accessibilityIdentifier("sidebar-account-" + account.id)
                            }
                        }
                    }
                }
            }
            Button { appearance = scheme == .dark ? "light" : "dark" } label: {
                Label(scheme == .dark ? "Light mode" : "Dark mode", systemImage: scheme == .dark ? "sun.max" : "moon")
                    .font(PS.text).padding(Space.x2)
            }.buttonStyle(.row)
            Divider()
            Button { openSettings() } label: {
                HStack {
                    Image(systemName: "person.crop.circle.fill").font(PS.title).foregroundStyle(PS.accent)
                    Text(state.isSample ? "Sample" : "Personal").font(PS.strong)
                    Spacer()
                    Image(systemName: "gearshape")
                }.padding(Space.x2)
            }.buttonStyle(.row).accessibilityLabel("Settings").disabled(state.workspaceHidden)
        }.padding(Space.x3).foregroundStyle(PS.ink).background(PS.sidebar.ignoresSafeArea())
    }

    private var workspaceSwitcher: some View {
        #if DEBUG
        Menu {
            Button("Sample workspace") { state.openSample() }
            Button("Personal workspace") { Task { await state.openPersonal() } }
        } label: {
            HStack(spacing: Space.x2) {
                StashedMark().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Stashed").font(PS.amount)
                    Text(state.isSample ? "Sample" : "Personal")
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 1)
                Image(systemName: "chevron.up.chevron.down").font(.role(.caption))
                    .foregroundStyle(Color.textSecondary)
            }.padding(.horizontal, Space.x1).padding(.vertical, Space.x1).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.row).menuIndicator(.hidden)
        .disabled(state.isBusy).accessibilityLabel("Switch workspace")
        .accessibilityValue(state.isSample ? "Sample workspace" : "Personal workspace")
        #else
        HStack(spacing: Space.x2) {
            StashedMark().frame(width: 34, height: 34)
            Text("Stashed").font(PS.amount)
            Spacer()
        }.padding(Space.x1)
        #endif
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack {
            Image(systemName: "info.circle")
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if state.readingStatements {
                Button("Cancel") { state.cancelStatementRead() }.disabled(state.committingStatements)
            } else if state.statementNotice {
                if !state.statementDrafts.isEmpty {
                    Button("Resolve") { state.showingStatementReview = true }.disabled(state.isBusy)
                        .accessibilityIdentifier("resolve-statements")
                }
                if !state.failedStatements.isEmpty {
                    Button("Inspect files") { state.inspectStatements() }
                }
                if let group = state.lastStatementGroup {
                    Button("Undo import") { Task { await state.undoStatementGroup(group) } }
                        .disabled(state.isBusy)
                }
            }
            Button { state.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.row).accessibilityLabel("Dismiss message")
        }.font(.role(.body)).padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x2).background(Color.well)
    }

    @ViewBuilder private var detail: some View {
        switch state.destination {
        case .today, .overview, .pulse, .charts, .spend, .flow, .portfolio, .goalJourney, .opportunities: EmptyView()
        case .accounts: AccountsView(state: state)
        case .review: ReviewView(state: state)
        case .transactions: TransactionsView(state: state)
        case .categories: CategoriesView(state: state)
        case .recurring: RecurringView(state: state)
        case .netWorth: NetWorthView(state: state)
        case .history: HistoryView(state: state)
        case .workbook: EmptyView()
        case .budgets, .savings, .cards, .shopping, .insights: PlanningView(state: state)
        }
    }
}

struct BankResumeRow: View {
    let state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Text("Plaid connections").font(.role(.bodyStrong))
            if let last = state.plaid?.banks.filter(\.connected).compactMap(\.lastSync).max() {
                Caption("Last updated " + last.formatted(date: .abbreviated, time: .shortened))
            }
            Text("Your bank links are saved. When you resume, macOS may ask for your Keychain password once for all linked banks.")
                .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
            Button("Resume sync") { Task { await state.resumePlaid() } }
                .disabled(state.isBusy || state.chatGPTBusy || state.planReaders > 0)
                .accessibilityIdentifier("resume-plaid")
        }
    }
}
