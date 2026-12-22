import FinanceCore
import SwiftUI

/// Pinned destinations live outside the scroll view, even in a compact window.
struct WorkspaceSidebar: View {
    let state: AppState
    let open: (Destination) -> Void
    @Binding var appearance: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openSettings) private var openSettings
    @State private var compact = false
    @State private var browsing = false
    @State private var expanded = false

    static let pinned: [Destination] = [.pulse, .overview, .workbook]
    static let money: [Destination] = [.transactions, .spend, .flow, .portfolio]
    static let explore: [Destination] = [.charts, .goalJourney, .opportunities]

    private var available: Bool { state.isReady && !state.workspaceHidden }
    private var needsReview: Bool { state.reviewIsPrepared && state.reviewCount > 0 }
    private var selected: Destination { state.destination }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand.padding(.vertical, compact ? Space.x2 : Space.x3)
            if available {
                VStack(spacing: Space.half) {
                    ForEach(Self.pinned) { destination in link(destination) }
                }
                Divider().padding(.horizontal, Space.x2).padding(.top, Space.x3)
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.half) {
                        heading("Money")
                        ForEach(Self.money) { destination in link(destination) }
                        accounts
                        heading("Explore")
                        ForEach(Self.explore) { destination in link(destination) }
                        if needsReview || (state.personalReady && !state.statementDrafts.isEmpty) {
                            heading("Inbox")
                            if needsReview { link(.review, count: state.reviewCount) }
                            if state.personalReady && !state.statementDrafts.isEmpty {
                                Button { state.showingStatementReview = true } label: {
                                    row("Imports", symbol: "tray.and.arrow.down", count: state.statementDrafts.count)
                                }.buttonStyle(.row).disabled(state.isBusy)
                                .accessibilityIdentifier("review-statement-drafts")
                            }
                        }
                    }.padding(.bottom, Space.x3)
                }.scrollBounceBehavior(.basedOnSize)
                Divider().padding(.horizontal, Space.x2).padding(.bottom, Space.x1)
                browserButton
            } else {
                Spacer()
            }
            footer.padding(.top, Space.x1)
        }
        .padding(.horizontal, Space.x3).padding(.bottom, Space.x2)
        .foregroundStyle(PS.ink).background(PS.sidebar.ignoresSafeArea())
        .onGeometryChange(for: Bool.self) { $0.size.height < 650 } action: { compact = $0 }
        .onChange(of: available) { if !available { expanded = false; browsing = false } }
        .onChange(of: state.isSample) { expanded = false; browsing = false }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.role(.caption)).fontWeight(.semibold).foregroundStyle(PS.secondary)
            .padding(.leading, Space.x3).padding(.top, compact ? Space.x2 : Space.x4).padding(.bottom, Space.x1)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ name: String, symbol: String, active: Bool = false,
                     count: Int? = nil, shortcut: Bool = false) -> some View {
        HStack(spacing: Space.x3) {
            Image(systemName: symbol).symbolRenderingMode(.monochrome)
                .frame(width: 18).foregroundStyle(active ? PS.accent : PS.secondary)
            Text(name).font(.role(active ? .bodyStrong : .body)).lineLimit(1)
            Spacer(minLength: 0)
            if let count {
                Text(String(count)).font(.role(.caption)).monospacedDigit()
                    .padding(.horizontal, Space.x1).frame(minWidth: 20, minHeight: 19)
                    .background(Color.well, in: Capsule())
            }
            if shortcut { Text("⌘K").font(.role(.caption)).foregroundStyle(PS.secondary) }
        }
        .font(.role(.body)).foregroundStyle(active ? PS.accent : PS.ink)
        .padding(.horizontal, Space.x3).frame(minHeight: compact ? 30 : 34)
        .background(active ? PS.tint : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private func navigate(_ destination: Destination) {
        browsing = false
        guard available else { return }
        if destination == .workbook { state.ask() } else { open(destination) }
    }

    private func link(_ destination: Destination, count: Int? = nil) -> some View {
        Button { navigate(destination) } label: {
            row(destination.navigationTitle, symbol: destination.symbol, active: selected == destination,
                count: count, shortcut: destination == .workbook)
        }.buttonStyle(.row(radius: 8))
        .accessibilityLabel(destination.navigationTitle)
        .accessibilityValue(count.map(String.init) ?? "")
        .help(destination.subtitle)
        .accessibilityIdentifier("pulse-" + String(describing: destination))
        .accessibilityAddTraits(selected == destination ? .isSelected : [])
    }

    @ViewBuilder private var accounts: some View {
        HStack(spacing: 0) {
            link(.accounts)
            Button { expanded.toggle() } label: {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.role(.caption)).frame(width: 32, height: 32).foregroundStyle(PS.secondary)
            }.buttonStyle(.row)
                .accessibilityIdentifier("sidebar-toggle-accounts")
                .accessibilityLabel(expanded ? "Hide account balances" : "Show account balances")
                .help(expanded ? "Hide account balances" : "Show account balances")
        }
        if expanded {
            let accounts = state.analytics.reportedAccounts(asOf: state.throughToday)
            let groups = AccountGroup.groups(accounts, currency: state.currency)
            VStack(alignment: .leading, spacing: Space.half) {
                if groups.isEmpty {
                    Text("No balances in " + state.currency).font(.role(.caption)).foregroundStyle(PS.secondary)
                } else {
                    SidebarAccountSections(groups: groups) { state.openLedger(accountID: $0, allTime: true) }
                }
            }.padding(.leading, Space.x3)
        }
    }

    private var browserButton: some View {
        let other = !(Self.pinned + Self.money + Self.explore + [.accounts]).contains(selected)
            && !(selected == .review && needsReview)
        return Button { browsing.toggle() } label: {
            row("All screens", symbol: "square.grid.3x3", active: other)
        }.buttonStyle(.row).accessibilityIdentifier("sidebar-all-screens")
            .popover(isPresented: $browsing, arrowEdge: .trailing) {
                ScreenDirectory(current: selected, open: navigate)
            }
    }

    private var wordmark: some View {
        HStack(spacing: Space.x2) {
            StashedMark().frame(width: 24, height: 24)
            Text("Stashed").font(.role(.figure))
            Spacer(minLength: 0)
        }.padding(.leading, Space.x2).frame(height: 34)
    }

    @ViewBuilder private var brand: some View {
        #if DEBUG
        Menu {
            Button("Sample workspace") { state.openSample() }
            Button("Personal workspace") { Task { await state.openPersonal() } }
        } label: {
            HStack(spacing: 0) {
                wordmark
                Image(systemName: "chevron.up.chevron.down").font(.role(.caption))
                    .foregroundStyle(PS.secondary).padding(.trailing, Space.x2)
            }
        }.menuStyle(.button).buttonStyle(.row).menuIndicator(.hidden)
        .disabled(state.isBusy).accessibilityLabel("Switch workspace")
        .accessibilityValue(state.isSample ? "Sample workspace" : "Personal workspace")
        #else
        wordmark
        #endif
    }

    private var footer: some View {
        HStack(spacing: Space.x1) {
            Text(state.isSample ? "Sample" : "Personal").font(PS.small)
                .padding(.leading, Space.x3)
            Spacer(minLength: 0)
            let dark = scheme == .dark
            Button { appearance = dark ? "light" : "dark" } label: {
                Image(systemName: dark ? "sun.max" : "moon").frame(width: 30, height: 30)
            }.help(dark ? "Light mode" : "Dark mode").accessibilityLabel(dark ? "Light mode" : "Dark mode")
            Button { openSettings() } label: {
                Image(systemName: "gearshape").frame(width: 30, height: 30)
            }.help("Settings").accessibilityLabel("Settings").disabled(state.workspaceHidden)
        }.font(.role(.body)).foregroundStyle(PS.secondary).buttonStyle(.row)
    }
}

/// Keep the directory in one place so a new screen cannot disappear from search.
struct ScreenDirectory: View {
    let current: Destination
    let open: (Destination) -> Void
    @State private var query = ""
    @FocusState private var searching: Bool

    static let groups: [(title: String, screens: [Destination])] = [
        ("Reports", [.pulse, .overview, .today, .netWorth, .history, .charts, .workbook]),
        ("Money", [.accounts, .transactions, .review, .categories, .spend, .flow, .recurring]),
        ("Planning", [.portfolio, .goalJourney, .opportunities, .budgets, .savings, .cards, .shopping, .insights])
    ]

    static func results(for text: String) -> [Destination] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = groups.flatMap(\.screens)
        return term.isEmpty ? all : all.filter { $0.navigationTitle.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        let results = Self.results(for: query)
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x2) {
                Image(systemName: "magnifyingglass").foregroundStyle(PS.secondary)
                TextField("Find a screen", text: $query).textFieldStyle(.plain).focused($searching)
                    .onSubmit {
                        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !term.isEmpty, let first = results.first { open(first) }
                    }
            }.font(.role(.body)).padding(Space.x2)
            Divider()
            if results.isEmpty {
                Text("No matching screens").foregroundStyle(PS.secondary).padding(Space.x2)
            } else {
                HStack(alignment: .top, spacing: Space.x2) {
                    ForEach(Self.groups, id: \.title) { group in
                        let matches = group.screens.filter(results.contains)
                        if !matches.isEmpty {
                            VStack(alignment: .leading, spacing: Space.half) {
                                Text(group.title).font(.role(.caption)).fontWeight(.semibold)
                                    .foregroundStyle(PS.secondary).padding(.leading, Space.x2).padding(.bottom, Space.x1)
                                ForEach(matches) { screen in
                                    Button { open(screen) } label: {
                                        HStack(spacing: Space.x2) {
                                            Image(systemName: screen.symbol).frame(width: 18)
                                            Text(screen.navigationTitle).lineLimit(1)
                                        }.font(PS.small).padding(.horizontal, Space.x2)
                                            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                                            .foregroundStyle(screen == current ? PS.accent : PS.ink)
                                            .background(screen == current ? PS.tint : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                    }.buttonStyle(.row).accessibilityAddTraits(screen == current ? .isSelected : [])
                                }
                            }.frame(width: 158)
                        }
                    }
                }
            }
        }.frame(width: 490, height: 322, alignment: .topLeading)
            .padding(Space.x4).background(PS.sidebar).onAppear { searching = true }
    }
}
