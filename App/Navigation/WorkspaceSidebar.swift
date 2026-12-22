import FinanceCore
import SwiftUI

/// The eight areas. The screens inside one are tabs at the top of the window.
struct WorkspaceSidebar: View {
    let state: AppState
    let open: (Destination) -> Void
    @Binding var appearance: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openSettings) private var openSettings
    @State private var compact = false
    @State private var browsing = false
    @State private var expanded = false

    private var available: Bool { state.isReady && !state.workspaceHidden }
    private var needsReview: Bool { state.reviewIsPrepared && state.reviewCount > 0 }
    private var selected: Destination { state.destination }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brand.padding(.vertical, compact ? Space.x2 : Space.x3)
            if available {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.half) {
                        ForEach(Area.allCases) { area in
                            switch area {
                            case .accounts: accounts
                            case .activity:
                                link(area, count: needsReview ? state.reviewCount : nil)
                                if state.personalReady, !state.statementDrafts.isEmpty { imports }
                            default: link(area)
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

    private func link(_ area: Area, count: Int? = nil) -> some View {
        let active = Area(selected) == area
        return Button { navigate(area.destinations[0]) } label: {
            row(area.rawValue, symbol: area.symbol, active: active, count: count, shortcut: area == .ask)
        }.buttonStyle(.row(radius: 8))
        .accessibilityLabel(area.rawValue)
        .accessibilityValue(count.map { AppState.count($0, "item") + " to review" } ?? "")
        .help(ListFormatter.localizedString(byJoining: area.destinations.map(\.navigationTitle)))
        .accessibilityIdentifier("area-" + String(describing: area))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var imports: some View {
        Button { state.showingStatementReview = true } label: {
            row("Imports", symbol: "doc.badge.clock", count: state.statementDrafts.count).padding(.leading, Space.x4)
        }.buttonStyle(.row(radius: 8)).disabled(state.isBusy)
            .accessibilityLabel("Imports to review").accessibilityValue(String(state.statementDrafts.count))
            .accessibilityIdentifier("review-statement-drafts")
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
        Button { browsing.toggle() } label: {
            row("All screens", symbol: "square.grid.3x3")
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

    /// Three columns, so all eight areas fit without scrolling.
    static let columns: [[Area]] = [[.home, .activity, .cards], [.spending, .accounts], [.plan, .investments, .ask]]

    static func results(for text: String) -> [Destination] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = Area.allCases.flatMap(\.destinations)
        return term.isEmpty ? all : all.filter { $0.navigationTitle.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        let results = Self.results(for: query)
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x2) {
                Image(systemName: "magnifyingglass").foregroundStyle(PS.secondary)
                TextField("Find a screen", text: $query).accessibilityLabel("Find a screen").textFieldStyle(.plain).focused($searching)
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
                    ForEach(Self.columns, id: \.self) { areas in
                        VStack(alignment: .leading, spacing: Space.x3) {
                            ForEach(areas) { area in
                                let matches = area.destinations.filter(results.contains)
                                if !matches.isEmpty { group(area, screens: matches) }
                            }
                        }.frame(width: 158, alignment: .topLeading)
                    }
                }
            }
        }.frame(width: 490, height: 322, alignment: .topLeading)
            .padding(Space.x4).background(PS.sidebar).onAppear { searching = true }
    }
    private func group(_ area: Area, screens: [Destination]) -> some View {
        VStack(alignment: .leading, spacing: Space.half) {
            Text(area.rawValue).font(.role(.caption)).fontWeight(.semibold)
                .foregroundStyle(PS.secondary).padding(.leading, Space.x2).padding(.bottom, Space.x1)
            ForEach(screens) { screen in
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
        }
    }
}
