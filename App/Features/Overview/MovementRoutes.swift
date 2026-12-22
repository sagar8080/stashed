import FinanceCore
import SwiftUI

struct StatementCoverageView: View {
    let report: FinancialReport
    let names: [String: String]
    let coverage: PlaidCoverage
    let inspect: (OverviewLedgerScope) -> Void
    let review: () -> Void
    let openPlaid: () -> Void
    let add: () -> Void
    @State private var expanded = false

    var body: some View {
        let linked = coverage.linked.intersection(names.keys)
        if report.partial || !report.flow.excluded.isEmpty || !linked.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: Space.x2) {
                    if !linked.isEmpty { syncedAccounts(linked) }
                    let gaps = report.gaps.filter { !linked.contains($0.accountID) }
                    if !gaps.isEmpty {
                        Text("Dates without verified statement coverage")
                            .font(.role(.bodyStrong))
                        ForEach(gaps.indices, id: \.self) { index in
                            let gap = gaps[index]
                            let first = gap.firstDay.formatted(date: .abbreviated, time: .omitted)
                            let last = gap.lastDay.formatted(date: .abbreviated, time: .omitted)
                            LabeledContent(names[gap.accountID] ?? "Account", value: first == last ? first : first + " – " + last)
                        }
                        if linked.isEmpty {
                            Button("Import a statement", action: add).buttonStyle(.pressable).foregroundStyle(Color.accent)
                        }
                    }
                    if !report.missingPeers.isEmpty {
                        Text("Unmatched transfers affect balances and stay out of income and spending.")
                        if report.withoutOpposite > 0 {
                            LabeledContent("No opposite posting in this view within \(TransferMatcher.postingDays) days",
                                           value: report.withoutOpposite.formatted())
                        }
                        if report.transferSuggestions > 0 {
                            Button("Review possible matches (\(report.transferSuggestions))", action: review)
                                .buttonStyle(.pressable).foregroundStyle(Color.accent)
                        }
                        Button("Show unmatched entries") { inspect(.unmatched) }
                            .buttonStyle(.pressable).foregroundStyle(Color.accent).accessibilityIdentifier("coverage-unmatched")
                    }
                    if report.invalidCount > 0 { Text(AppState.count(report.invalidCount, "conflicting source record")) }
                    if !report.flow.excluded.isEmpty { excludedLinks }
                    if report.balances.mismatchCount > 0 || report.balances.uncheckedCount > 0 ||
                        report.balances.hiddenCount > 0 || !report.balances.outside.isEmpty {
                        Text("Balance check below shows which postings fall between reported balances and which remain unverified.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Space.x2)
                .font(.role(.body)).foregroundStyle(Color.textSecondary)
            } label: {
                Label(summary(linked), systemImage: linked.isEmpty ? "doc.text.magnifyingglass" : "building.columns")
                    .font(.role(.bodyStrong)).foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("coverage-partial")
            }
            .padding(.vertical, Space.x2)
            .onChange(of: report.scope) { expanded = false }
        }
    }

    /// The most important open item. The rest are counted here and listed when the row opens.
    private func summary(_ linked: Set<String>) -> String {
        var open = [String]()
        if !report.reconciliation.isConsistent { open.append("The balance check needs attention") }
        if !linked.isDisjoint(with: coverage.needsAttention) { open.append("A bank connection needs attention") }
        if report.balances.mismatchCount > 0 { open.append("Some balances don’t match their transactions") }
        let excluded = report.flow.excluded.count
        if excluded > 0 { open.append((excluded == 1 ? "1 entry" : "\(excluded.formatted()) entries") + " left out of totals") }
        if !report.missingPeers.isEmpty { open.append(AppState.count(report.missingPeers.count, "unmatched transfer")) }
        if !linked.isDisjoint(with: coverage.collecting) { open.append("Older bank history is still loading") }
        guard let first = open.first else {
            return linked.isEmpty ? "Account coverage" : "Plaid connected to " + AppState.count(linked.count, "account")
        }
        return open.count == 1 ? first : first + ", and \(open.count - 1) more to check"
    }

    @ViewBuilder private func syncedAccounts(_ linked: Set<String>) -> some View {
        PulseNote("History from Plaid", info: "Plaid provides the history each bank makes available. The first posted transaction may be later than the account opening date.")
        ForEach(linked.sorted { (names[$0] ?? "", $0) < (names[$1] ?? "", $1) }, id: \.self) { id in
            LabeledContent(names[id] ?? "Account", value: status(id))
        }
        Button("Manage Plaid connection", action: openPlaid).buttonStyle(.pressable).foregroundStyle(Color.accent)
        Rule()
    }

    private func status(_ id: String) -> String {
        if coverage.needsAttention.contains(id) { return "Review sync" }
        if coverage.collecting.contains(id) { return "Older transactions pending" }
        guard let first = coverage.historyStart[id] else { return "No synced postings available" }
        return "First Plaid posting " + first.formatted(date: .abbreviated, time: .omitted)
    }

    private var excludedLinks: some View {
        let rows = report.flow.excluded
        let incoming = rows.reduce(Decimal.zero) { $0 + max(0, $1.amount) }
        let outgoing = rows.reduce(Decimal.zero) { $0 - min(0, $1.amount) }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.x4) { reviewLinks(rows.count, incoming, outgoing) }
            VStack(alignment: .leading, spacing: Space.x2) { reviewLinks(rows.count, incoming, outgoing) }
        }
        .buttonStyle(.pressable).foregroundStyle(Color.accent)
    }

    @ViewBuilder private func reviewLinks(_ count: Int, _ incoming: Decimal, _ outgoing: Decimal) -> some View {
        Button(count == 1 ? "Review 1 excluded entry" : "Review \(count) excluded entries") { inspect(.excluded) }
            .accessibilityIdentifier("flow-review-excluded")
        if incoming > 0 {
            Button("\(money(incoming, report.scope.currency, cents: true)) in", systemImage: "arrow.down.left") {
                inspect(.excludedIn)
            }.accessibilityIdentifier("flow-review-in")
        }
        if outgoing > 0 {
            Button("\(money(outgoing, report.scope.currency, cents: true)) out", systemImage: "arrow.up.right") {
                inspect(.excludedOut)
            }.accessibilityIdentifier("flow-review-out")
        }
    }
}

struct MovementRoutes: View {
    let report: FinancialReport
    let names: [String: String]
    let open: (FinanceCore.TransactionKey) -> Void
    @State private var expanded = false
    @State private var selected: MovementDiagram.Endpoint?

    var body: some View {
        let currency = report.scope.currency
        let diagram = MovementDiagram(events: report.routes, names: names)
        let routes = report.routes.filter { event in
            guard let selected else { return true }
            return MovementDiagram.endpoint(event, sending: selected.sending) == selected
        }.sorted {
            let a = abs($0.observed[0].amount), b = abs($1.observed[0].amount)
            return a == b ? $0.id.rowKey < $1.id.rowKey : a > b
        }
        let maximum = routes.first.map { abs($0.observed[0].amount) } ?? 0
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack(spacing: Space.x6) {
                figure("Moved once per route", money(report.grossMovement, currency))
                figure("Checking & savings change", signedMoney(report.cashChange, currency))
                if report.inTransit != 0 { figure("In transit at close", signedMoney(report.inTransit, currency)) }
            }
            PulseNote("Select an account, then a route", info: "Transfers run left to right by departure date. Selecting an account filters its routes; selecting a route shows its postings. Cash change includes all checking and savings activity.")
            if report.routes.isEmpty {
                Text("No transfers recorded in this period.")
            } else {
                MovementSankey(diagram: diagram, currency: currency, selected: $selected)
                if let selected {
                    HStack {
                        Caption((selected.sending ? "From " : "To ") + diagram.name(selected))
                        Button("Show all routes") { self.selected = nil }
                            .buttonStyle(.pressable).foregroundStyle(Color.accent)
                    }
                }
            }
            ForEach(routes.prefix(expanded ? routes.count : 8)) { event in
                let row = event.observed[0]
                let source = names[row.accountID] ?? "Account"
                let other = event.observed.dropFirst().first.flatMap { names[$0.accountID] } ?? event.kind.title
                let share = maximum > 0 ? CGFloat(amountValue(abs(row.amount) / maximum)) : 0
                Button { open(event.id) } label: {
                    HStack(spacing: Space.x3) {
                        Text(row.amount < 0 ? source : other).frame(maxWidth: .infinity, alignment: .leading)
                        GeometryReader { geometry in
                            Capsule().fill(Color.accent.opacity(0.55))
                                .frame(height: max(1, share * 22)).position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                        }.frame(height: 24)
                        Image(systemName: "arrow.right").foregroundStyle(Color.textSecondary)
                        Text(row.amount < 0 ? other : source).frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .trailing, spacing: Space.x1) {
                            Text(money(abs(row.amount), currency, cents: true)).monospacedDigit()
                            Text(row.date.formatted(date: .abbreviated, time: .omitted) +
                                 (event.resolution == .paired ? ", linked" : ", one side"))
                                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }.frame(minWidth: 150, alignment: .trailing)
                    }.font(.role(.body)).contentShape(Rectangle())
                }.buttonStyle(.row)
                Divider()
            }
            if routes.count > 8 {
                Button(expanded ? "Show fewer" : "Show all \(routes.count) transfers") { expanded.toggle() }
                    .buttonStyle(.pressable).foregroundStyle(Color.accent)
            }
        }
        .onChange(of: report.scope) { selected = nil; expanded = false }
    }

    private func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(label)
            Text(value).font(.role(.heading)).monospacedDigit()
        }
    }
}

/// Keep accounts distinct even when they have the same display name. A missing
/// statement is grouped by purpose and direction, never assigned a guessed account.
private struct MovementDiagram {
    struct Endpoint: Hashable {
        let sending: Bool
        let id: String?
        let missing: EconomicKind?
    }
    struct Route: Hashable {
        let from: Endpoint
        let to: Endpoint
    }
    struct Band: Identifiable {
        let id: Route
        let start: CGFloat
        let end: CGFloat
        let thickness: CGFloat
        let color: Color
    }

    let names: [String: String]
    let totals: [Endpoint: Decimal]
    let centers: [Endpoint: CGFloat]
    let bands: [Band]
    let height: CGFloat
    let endpoints: [Endpoint]

    static func endpoint(_ event: JournalEvent, sending: Bool) -> Endpoint {
        let account = event.observed.first { ($0.amount < 0) == sending }?.accountID
        return Endpoint(sending: sending, id: account, missing: account == nil ? event.kind : nil)
    }

    func name(_ node: Endpoint) -> String {
        if let id = node.id { return names[id] ?? "Account" }
        return (node.missing?.title ?? "Transfer") + " (one side)"
    }

    init(events: [JournalEvent], names: [String: String]) {
        self.names = names
        var amounts = [Route: Decimal](), sums = [Endpoint: Decimal]()
        for event in events {
            let route = Route(from: Self.endpoint(event, sending: true), to: Self.endpoint(event, sending: false))
            let amount = abs(event.observed[0].amount)
            amounts[route, default: 0] += amount
            sums[route.from, default: 0] += amount
            sums[route.to, default: 0] += amount
        }
        totals = sums
        let ordered = sums.keys.sorted { a, b in
            if sums[a] != sums[b] { return sums[a]! > sums[b]! }
            return (a.id ?? a.missing?.rawValue ?? "") < (b.id ?? b.missing?.rawValue ?? "")
        }
        let left = ordered.filter(\.sending), right = ordered.filter { !$0.sending }
        endpoints = left + right
        let size = CGFloat(max(left.count, right.count)) * 64
        height = size
        let maximum = sums.values.max() ?? 0
        func width(_ amount: Decimal) -> CGFloat { maximum > 0 ? CGFloat(amountValue(amount / maximum)) * 48 : 0 }
        var middle = [Endpoint: CGFloat](), cursor = [Endpoint: CGFloat]()
        for side in [left, right] {
            for (index, node) in side.enumerated() {
                let y = size * (CGFloat(index) + 0.5) / CGFloat(side.count)
                middle[node] = y
                cursor[node] = y - width(sums[node]!) / 2
            }
        }
        centers = middle
        var paths = [Band]()
        for (index, from) in left.enumerated() {
            for to in right {
                let route = Route(from: from, to: to)
                guard let amount = amounts[route] else { continue }
                let thickness = width(amount)
                paths.append(Band(id: route, start: cursor[from]!, end: cursor[to]!, thickness: thickness, color: .series(index)))
                cursor[from]! += thickness
                cursor[to]! += thickness
            }
        }
        bands = paths
    }
}

private struct MovementSankey: View {
    let diagram: MovementDiagram
    let currency: String
    @Binding var selected: MovementDiagram.Endpoint?

    var body: some View {
        GeometryReader { proxy in
            let edge = min(210, proxy.size.width * 0.32)
            let right = proxy.size.width - edge
            let mid = proxy.size.width / 2
            ZStack(alignment: .topLeading) {
                ForEach(diagram.bands) { band in
                    let active = selected == nil || selected == band.id.from || selected == band.id.to
                    Path { path in
                        let a = band.start, b = band.end, h = band.thickness
                        path.move(to: CGPoint(x: edge, y: a))
                        path.addCurve(to: CGPoint(x: right, y: b), control1: CGPoint(x: mid, y: a), control2: CGPoint(x: mid, y: b))
                        path.addLine(to: CGPoint(x: right, y: b + h))
                        path.addCurve(to: CGPoint(x: edge, y: a + h), control1: CGPoint(x: mid, y: b + h), control2: CGPoint(x: mid, y: a + h))
                        path.closeSubpath()
                    }.fill(band.color.opacity(active ? 0.62 : 0.12)).accessibilityHidden(true)
                }
                ForEach(diagram.endpoints, id: \.self) { node in
                    Button { selected = selected == node ? nil : node } label: {
                        VStack(alignment: node.sending ? .trailing : .leading, spacing: Space.x1) {
                            Text(diagram.name(node)).font(.role(.body)).lineLimit(1)
                            Text(money(diagram.totals[node] ?? 0, currency, cents: true)).font(.role(.amountStrong)).monospacedDigit()
                        }.foregroundStyle(selected == node ? Color.accent : Color.text)
                            .frame(width: edge - Space.x4, alignment: node.sending ? .trailing : .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.row)
                        .accessibilityLabel((node.sending ? "From " : "To ") + diagram.name(node))
                        .accessibilityValue(money(diagram.totals[node] ?? 0, currency, cents: true))
                        .accessibilityIdentifier(node.sending ? "movement-source" : "movement-destination")
                        .position(x: node.sending ? edge / 2 : right + edge / 2, y: diagram.centers[node] ?? 0)
                }
            }
        }.frame(height: diagram.height)
    }
}
