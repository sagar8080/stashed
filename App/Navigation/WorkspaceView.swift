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

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            WorkspaceSidebar(state: state, open: open, appearance: $appearance)
                .navigationSplitViewColumnWidth(min: 204, ideal: 224, max: 310)
        } detail: {
            VStack(spacing: 0) {
                if state.isReady, !state.workspaceHidden, let notice = state.notice { noticeBanner(notice) }
                // The screens of the current area, on every screen of it. In the window, not the toolbar, so they stay
                // in reach when full screen hides the toolbar.
                if state.isReady, !state.workspaceHidden, Area(state.destination).destinations.count > 1 {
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
                    // A group, so each tab keeps its own name for VoiceOver.
                    .accessibilityElement(children: .contain).accessibilityLabel("Screens").accessibilityIdentifier("area-screens")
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
                    ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.x6) {
                            // Recurring owns its header because its month is a forecast, independent of the ledger.
                            if state.destination != .recurring {
                                ScreenHeader(state.destination.navigationTitle, subtitle: state.destination.subtitle) {
                                    if state.destination == .transactions {
                                        PeriodControl(month: $state.selectionDate, months: state.months, latest: state.reference, allTime: $state.transactionsAllTime)
                                    } else if [.budgets, .insights].contains(state.destination) {
                                        PeriodControl(month: $state.selectionDate, months: state.months, latest: state.reference)
                                    }
                                }
                            }
                            // These lay out their own cards.
                            if [.review, .recurring, .subscriptions, .accounts, .budgets, .savings, .cards, .insights].contains(state.destination) {
                                detail
                            } else {
                                detail.reportSurface()
                            }
                        }
                        .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x6)
                        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset).frame(maxWidth: .infinity)
                    }.id(state.destination)
                    .environment(\.scrollToSection) { id in withAnimation { proxy.scrollTo(id, anchor: .top) } }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(PS.ink).tint(PS.accent).buttonStyle(QuietButton()).menuStyle(.button)
            .background(PS.canvas.ignoresSafeArea())
            .environment(\.lead, Area(state.destination).lead)
            .overlay(alignment: .bottom) { if !state.workspaceHidden { DecisionToast(state: state) } }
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
        .sheet(item: $state.monthReview) { month in
            if let recap = state.recap(of: month.date) { MonthInReview(state: state, recap: recap) }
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
        case .today, .overview, .charts, .spend, .flow, .portfolio, .opportunities: EmptyView()
        case .accounts: AccountsView(state: state)
        case .review: ReviewView(state: state)
        case .transactions: TransactionsView(state: state)
        case .categories: CategoriesView(state: state)
        case .recurring: RecurringView(state: state)
        case .subscriptions: SubscriptionsView(state: state)
        case .history: HistoryView(state: state)
        case .workbook: EmptyView()
        case .cards: CardsView(state: state)
        case .budgets, .savings, .insights: PlanningView(state: state)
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
