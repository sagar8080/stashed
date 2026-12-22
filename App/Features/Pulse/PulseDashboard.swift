import FinanceCore
import SwiftUI
import Charts

extension FinancialAccount {
    var pulseSymbol: String {
        switch kind {
        case .checking: "building.columns"
        case .credit: "creditcard"
        case .investment: "chart.line.uptrend.xyaxis"
        case .savings: "leaf"
        default: isProperty ? "key" : "wallet.bifold"
        }
    }
    var pulseColor: Color {
        switch kind {
        case .savings: PS.gain
        case .credit, .loan: PS.loss
        default: PS.accent
        }
    }
}

@Observable @MainActor
final class PulseSession {
    var lens = 0
    var metric = 1
    var period = PulseReport.trendLength - 1
    var sameDays = false
    var selected: String?
    var month = 1
    var day = 1
    var rent = false
    var extra = 0.0
    var goalID: UUID?
    var choice = 0
    var cuts: [String: Decimal] = [:]
    var deposit: Decimal?
    var years = 1
    var rate = 2
    var cursor: Int?
    var horizon: Int { [5,10,20,30][years] }
    var annual: Int { [-3,0,5,8][rate] }
}

struct PulseDashboard: View {
    let state: AppState
    let session: PulseSession
    @State private var result: PulseReport?
    @State private var failed = false
    @State private var retry = 0
    @State private var review = false
    @State private var width: CGFloat = 0

    /// Spending, Cash flow, Trends and Changes follow the chosen month. The calendar, projections and plans start from today.
    private var hasPeriod: Bool { [.spend, .flow].contains(state.destination) || state.destination == .charts && lens < 2 }
    /// The report ends an instant before midnight, which formats as the next day.
    private var lastDay: Date { query.end.addingTimeInterval(-1) }
    private var query: PulseQuery { PulseQuery(state, end: hasPeriod ? state.periodEnd : nil) }
    var mainWidth: CGFloat { min(Metrics.contentWidth, max(300, width - 2 * Metrics.screenInset)) }
    var cur: String { state.currency }
    var lens: Int { session.lens }
    var title: String { state.destination.navigationTitle }
    var subtitle: String? {
        switch state.destination {
        case .spend, .flow: "Through " + lastDay.formatted(.dateTime.month(.wide).day().year())
        default: state.destination.subtitle
        }
    }
    func show(_ target: Destination, _ index: Int) { session.lens = index; state.destination = target }
    var body: some View {
        let key = query
        ScrollView {
            VStack(alignment: .leading, spacing: PS.gap) {
                header
                if state.snapshot.accounts.isEmpty {
                    EmptyMessage(symbol: "building.columns", title: "Start with an account", detail: "Connect a bank or import your first statement.", scene: .harbour) {
                        Button("Add data") { state.add() }.buttonStyle(PulseAction(primary: true))
                    }
                } else if let result, result.query == key && width > 0 {
                    PulseContent(state: state, session: session, report: result, mainWidth: mainWidth)
                } else if failed {
                    Button("Try loading again") { retry += 1 }
                } else {
                    ProgressView("Preparing your charts").frame(maxWidth: .infinity).padding(Space.x12)
                }
            }.frame(width: mainWidth, alignment: .topLeading)
                .padding(.vertical, Space.x6).frame(maxWidth: .infinity)
        }
        .id(ScrollKey(destination: state.destination, lens: state.destination == .charts ? session.lens : 0))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .font(PS.text).foregroundStyle(PS.ink).tint(PS.accent)
        .task(id: LoadKey(query: key, retry: retry)) {
            guard state.isReady, !state.isLocked, !state.snapshot.accounts.isEmpty else { return }
            failed = false
            let analytics = state.analytics, original = state.rawSnapshot
            do {
                let next = try await state.screenReport(for: key) {
                    try PulseReport(query: key, analytics: analytics, original: original)
                }
                guard !Task.isCancelled, query == key else { return }
                result = next
            } catch { if !Task.isCancelled { failed = true } }
        }
        .sheet(isPresented: $review) {
            PurchaseReview(state: state).id(state.session)
        }
        .accessibilityIdentifier("dashboard-" + String(describing: state.destination))
    }
    private struct ScrollKey: Hashable { var destination: Destination; var lens: Int }
    struct LoadKey: Equatable { var query: PulseQuery; var retry: Int }
    @ViewBuilder private var header: some View {
        @Bindable var ui = session
        let isChart = state.destination == .charts
        let tabs = PulseTabs(labels: ["Trends","Changes","Calendar","What if"], value: $ui.lens)
        HStack(spacing: Space.x3) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(title).font(PS.title).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
                if let subtitle { PulseNote(subtitle) }
            }
            Spacer(minLength: 0)
            if isChart && mainWidth > 1100 { tabs }
            if hasPeriod {
                PeriodControl(month: Binding(get: { state.selectionDate }, set: { state.selectionDate = $0; session.selected = nil }),
                              months: state.months, latest: state.reference)
            }
            if state.destination == .spend {
                Button { review = true } label: {
                    if mainWidth > 760 { Text("Receipts and taxes") } else { Image(systemName: "doc.text") }
                }.buttonStyle(PulseAction()).accessibilityLabel("Receipts and taxes").help("Receipts and taxes")
            } else if !isChart && mainWidth > 900 {
                Button { show(.charts, state.destination == .flow ? 0 : 3) } label: {
                    Label("Explore insights",systemImage: "chart.bar")
                }.buttonStyle(.pressable).foregroundStyle(PS.secondary)
            }
            Button {
                if isChart {
                    let index = session.period
                    let selected = result.flatMap { $0.query == query ? $0.trends(sameDays: session.sameDays)[index] : nil }
                    let period = selected?.rangeLabel ?? "this month"
                    let comparison = session.sameDays || selected?.days != selected?.monthDays
                        ? "the same days in the previous three months" : "the previous three months"
                    let month = lastDay.formatted(.dateTime.month(.wide).year())
                    let metric = ["income","spending","net cash flow"][session.metric]
                    state.pulseQuestion = [
                        "How did my \(metric) in \(period) compare with \(comparison)?",
                        "Which merchants changed my spending the most in \(month)?",
                        "Which upcoming payments will affect my cash balance?",
                        "What would monthly contributions mean over \(session.horizon) years?"
                    ][lens]
                }
                state.ask()
            } label: {
                Label("Ask Stashed",systemImage: Destination.workbook.symbol)
            }.buttonStyle(PulseAction(primary: true))
        }
        if isChart && mainWidth <= 1100 { tabs }
    }
}

struct PulseContent: View {
    let state: AppState
    let session: PulseSession
    let report: PulseReport
    let mainWidth: CGFloat
    @State private var flowKey: CashFlowBranch?
    var cur: String { report.currency }
    var lens: Int { session.lens }
    func value(_ amount: Decimal) -> String { money(amount, cur, cents: true) }
    func show(_ target: Destination, _ index: Int? = nil) {
        if let index { session.lens = index }
        if target == .budgets || target == .accounts { state.selectionDate = state.reference }
        state.destination = target
    }
    func rows(_ rows: [LedgerTransaction], _ label: String) {
        guard !rows.isEmpty else { return }
        state.openLedger(selection: LedgerSelection(label: label, rows: rows), allTime: true)
    }

    @ViewBuilder var body: some View {
        switch state.destination {
        case .charts:
            switch lens {
            case 0:
                momentum
                LazyVStack { horizons }
            case 1:
                drivers
                worthBridge
            case 2: timing
            default: scenarios
            }
        case .spend: spending
        case .flow: flowView(selection: $flowKey)
        case .portfolio: WealthStudio(state: state, report: report) { portfolio }
        case .opportunities:
            opportunities
            safety
        default: EmptyView()
        }
    }
}
