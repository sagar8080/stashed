import SwiftUI
import FinanceCore

extension MonthlyCashFlow {
    var transferLabel: String {
        if netTransfers < 0 { return "Net sent" }
        if netTransfers > 0 { return "Net received" }
        return "Net transfers"
    }
}

extension CashFlowBranch {
    var title: String {
        switch self {
        case .income: "Income"
        case .refunds: "Net credits"
        case .drawdown: "Shortfall"
        case .netTransfers: "Net transfers"
        case .cardPayments: "Card payments"
        case .savingsOut: "To savings"
        case .savingsIn: "From savings"
        case .transfersOut: "Transfers out"
        case .transfersIn: "Transfers in"
        case .netActivity: "Net activity"
        case .spent: "Spent"
        case .reversals: "Reversals"
        case .saved: "Income less spending"
        case .category(let name): name
        case .remainder: "Remaining categories"
        }
    }

    var ink: Color {
        switch self {
        case .income, .refunds, .saved: .gain
        case .drawdown, .reversals: .loss
        case .category(let name): .category(name)
        case .netTransfers, .transfersIn, .transfersOut: .accent
        case .savingsIn, .savingsOut: .category("Savings")
        case .cardPayments: .category("Credit Card Payment")
        case .netActivity: .text
        case .spent, .remainder: .textSecondary
        }
    }
}

/// Keep the selected ribbon, the inspector and the underlying ledger in sync.
struct CashFlowView: View {
    let flow: MonthlyCashFlow
    let width: CGFloat
    let previous: MonthlyCashFlow?
    var previousLabel = "vs. prior month"
    @Binding var selection: CashFlowBranch?
    let transfers: TransferBreakdown
    let showTransfer: (TransferBreakdown.Group.ID) -> Void
    let onShowEntries: (CashFlowBranch, CashFlowMerchant?) -> Void

    @State private var expanded = false

    var body: some View {
        let model = RibbonModel(flow, expanded: expanded)
        let reviewing = selection == .netTransfers && !flow.transfers.isEmpty
        let selected = reviewing ? CashFlowBranch.netTransfers : selection.flatMap { model.keys.contains($0) ? $0 : nil } ?? model.defaultKey
        let stacked = width < 900
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.x4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.x6))
        layout {
            VStack(alignment: .leading, spacing: Space.x4) {
                VStack(alignment: .leading, spacing: Space.x1) {
                    HStack {
                        Text("Cash flow").font(.role(.heading))
                        Spacer()
                        if flow.categories.count > RibbonModel.limit + 1 {
                            Button(expanded ? "Show top \(RibbonModel.limit)" : "Show all \(flow.categories.count) categories") {
                                expanded.toggle()
                            }.buttonStyle(.pressable).font(.role(.body)).foregroundStyle(Color.accent)
                            .accessibilityIdentifier("flow-category-toggle")
                        }
                    }
                    Text(summary).font(.role(.body)).foregroundStyle(Color.textSecondary)
                    ForEach(flow.categories.filter {
                        LocalSpendingCategory.isFallback($0.category)
                    }) { category in
                        Button {
                            onShowEntries(.category(category.category), nil)
                        } label: {
                            HStack(spacing: Space.x2) {
                                CategoryIcon(category: category.category, size: 17)
                                Text("Review \(category.category)")
                                Text(money(category.amount, flow.currency, cents: true)).monospacedDigit()
                                Image(systemName: "chevron.right").font(.role(.caption))
                            }
                        }.buttonStyle(.pressable).font(.role(.body)).foregroundStyle(Color.accent)
                            .accessibilityIdentifier("flow-broad-review")
                    }
                }
                if model.sources.isEmpty {
                    Text(flow.postings.isEmpty ? "Pending entries are excluded." : "There is no net income or spending to plot.")
                        .font(.role(.body)).foregroundStyle(Color.textSecondary).padding(.vertical, Space.x6)
                } else {
                    RibbonDiagram(model: model, currency: flow.currency,
                                  selection: Binding(get: { selected }, set: { selection = $0 }))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !model.sources.isEmpty || reviewing {
                Rule(axis: stacked ? .horizontal : .vertical)
                RibbonInspector(flow: flow, previous: previous, previousLabel: previousLabel, key: selected,
                                transfers: transfers, showTransfer: showTransfer,
                                selectCategory: { name in
                                    let branch = CashFlowBranch.category(name)
                                    if !model.keys.contains(branch) { expanded = true }
                                    selection = branch
                                }, onShowEntries: onShowEntries)
                    .frame(width: stacked ? nil : min(280, max(220, width * 0.23)), alignment: .leading)
            }
        }
        .foregroundStyle(Color.text)
        .onChange(of: model.keys, initial: true) {
            if let selection, !reviewing, !model.keys.contains(selection) { self.selection = model.defaultKey }
        }
    }

    private var summary: String {
        if flow.postings.isEmpty { return "No posted activity" }
        let before = signedMoney(flow.netSavings, flow.currency)
        if flow.transactions.isEmpty { return "No classified income or spending in this period." }
        if !flow.excluded.isEmpty {
            return "Classified income less spending was \(before). Transfers and excluded entries are outside this diagram."
        }
        if flow.refunds > 0 {
            return "Net spending was \(money(flow.netSpending, flow.currency)) after \(money(flow.refunds, flow.currency)) in refunds beyond purchases."
        }
        return "Income less spending was \(before). Transfers are shown in Money movement."
    }
}

private struct RibbonMetric: Identifiable {
    let id: CashFlowBranch
    let amount: Decimal
    let label: String
    let ink: Color
    private let signedValue: Decimal?

    func formatted(_ currency: String, cents: Bool? = nil) -> String {
        if let signedValue { return signedMoney(signedValue, currency, cents: cents) }
        return money(amount, currency, cents: cents)
    }

    init(_ branch: CashFlowBranch, flow: MonthlyCashFlow) {
        id = branch
        let value = flow.amount(for: branch)
        amount = abs(value)
        signedValue = branch == .netActivity || branch.isTransferComponent ? value : nil
        ink = branch == .netActivity ? .change(value) : branch.ink
        switch branch {
        case .remainder(let count): label = "\(flow.categories.count - count) more"
        case .netActivity: label = value > 0 ? "Net inflow" : "Net outflow"
        case .netTransfers: label = flow.transferLabel
        default: label = branch.title
        }
    }

    var identifier: String {
        switch id {
        case .netActivity: return "flow-net-activity"
        case .netTransfers: return "flow-net-transfers"
        case .cardPayments: return "flow-card-payments"
        case .savingsOut: return "flow-to-savings"
        case .savingsIn: return "flow-from-savings"
        case .transfersIn: return "flow-transfers-in"
        case .transfersOut: return "flow-transfers-out"
        case .remainder: return "flow-remainder"
        case .category(let name): return "flow-" + name.lowercased()
        default: return "flow-total-" + label.lowercased()
        }
    }
}

private struct RibbonModel {
    static let limit = 6
    let sources: [RibbonMetric]
    let allocations: [RibbonMetric]
    let categories: [RibbonMetric]
    let funds: Decimal
    let spent: Decimal
    var keys: [CashFlowBranch] { (sources + allocations + categories).map(\.id) }
    var defaultKey: CashFlowBranch {
        if let transfer = (sources + allocations).filter({ $0.id.isTransferComponent }).max(by: { $0.amount < $1.amount }),
           transfer.amount >= (categories.first?.amount ?? 0) { return transfer.id }
        return categories.first?.id ?? allocations.first?.id ?? sources.first?.id ?? .spent
    }

    init(_ flow: MonthlyCashFlow, expanded: Bool) {
        func metrics(_ keys: [CashFlowBranch]) -> [RibbonMetric] {
            keys.map { RibbonMetric($0, flow: flow) }
        }
        let branches = flow.operatingBranches
        sources = metrics(branches.sources)
        allocations = metrics(branches.uses)
        categories = metrics(flow.spendingBranches(limit: expanded ? nil : Self.limit))
        funds = sources.reduce(0) { $0 + $1.amount }
        spent = flow.spent
    }
}

private struct RibbonNode: Identifiable {
    let metric: RibbonMetric
    let x: CGFloat, y: CGFloat, height: CGFloat
    var id: CashFlowBranch { metric.id }
    var center: CGFloat { y + height / 2 }
}

private struct Ribbon: Identifiable {
    let id: Int, key: CashFlowBranch, ink: Color
    let path: Path, strengths: ClosedRange<Double>
}

private struct RibbonGeometry {
    let sources: [RibbonNode], allocations: [RibbonNode], categories: [RibbonNode]
    let ribbons: [Ribbon]
    let pool: CGRect?
    let firstX: CGFloat, middleX: CGFloat, lastX: CGFloat
    static let rail: CGFloat = 5

    init(model: RibbonModel, size: CGSize, compact: Bool) {
        let w = size.width, h = size.height
        let x0: CGFloat = compact ? 8 : min(112, max(91, w * 0.14))
        let x1: CGFloat = model.categories.isEmpty ? w * 0.62 : (compact ? w * 0.44 : w * (w < 600 ? 0.37 : 0.405))
        let x2: CGFloat = compact ? w - 13 : w - max(w < 600 ? 182 : 204, min(294, w * 0.32))
        firstX = x0; middleX = x1; lastX = x2
        let mass: CGFloat = compact ? 95 : 143
        func bandHeight(_ value: Decimal) -> CGFloat { CGFloat(amountValue(value / model.funds)) * mass }
        func arrange(_ metrics: [RibbonMetric], x: CGFloat, minSlot: CGFloat, gap: CGFloat, top: CGFloat) -> [RibbonNode] {
            let room = h - top - 9
            let slots = metrics.map { max(minSlot, bandHeight($0.amount)) }
            let total = slots.reduce(0, +) + CGFloat(max(0, slots.count - 1)) * gap
            var y = top + max(0, (room - total) / 2)
            return zip(metrics, slots).map { metric, slot in
                let height = bandHeight(metric.amount)
                defer { y += slot + gap }
                return RibbonNode(metric: metric, x: x, y: y + (slot - height) / 2, height: height)
            }
        }
        sources = arrange(model.sources, x: x0, minSlot: compact ? 12 : 34, gap: compact ? 8 : 15, top: 42)
        allocations = arrange(model.allocations, x: x1, minSlot: compact ? 10 : 42, gap: compact ? 18 : 36, top: compact ? 29 : 70)
        categories = arrange(model.categories, x: x2, minSlot: compact ? 8 : 31, gap: compact ? 5 : 8, top: 32)
        var bands: [Ribbon] = []
        func join(_ metric: RibbonMetric, _ xA: CGFloat, _ yA: CGFloat, _ xB: CGFloat, _ yB: CGFloat,
                  _ height: CGFloat, _ strengths: ClosedRange<Double>) {
            guard height > 0, xA < xB else { return }
            // Keep category ribbons level past the labels on lower allocations.
            let lead = xA == x1 + Self.rail && !compact && model.allocations.count > 1 ? min(102, (xB - xA) * 0.56) : 0
            let bend = xA + lead
            let c = (xB - bend) * 0.5
            var p = Path()
            p.move(to: CGPoint(x: xA, y: yA))
            p.addLine(to: CGPoint(x: bend, y: yA))
            p.addCurve(to: CGPoint(x: xB, y: yB), control1: CGPoint(x: bend + c, y: yA), control2: CGPoint(x: xB - c, y: yB))
            p.addLine(to: CGPoint(x: xB, y: yB + height))
            p.addCurve(to: CGPoint(x: bend, y: yA + height), control1: CGPoint(x: xB - c, y: yB + height), control2: CGPoint(x: bend + c, y: yA + height))
            p.addLine(to: CGPoint(x: xA, y: yA + height))
            p.closeSubpath()
            bands.append(Ribbon(id: bands.count, key: metric.id, ink: metric.ink, path: p, strengths: strengths))
        }
        let rail = Self.rail
        var trunkStart = sources.first?.y ?? 0
        var trunkX = x0 + rail
        if sources.count > 1 {
            // Multiple kinds of funding enter a common pool. The diagram shows their total
            // without asserting that a particular refund or drawdown funded a purchase.
            let px = x0 + (x1 - x0) * 0.42
            let py = (sources[0].y + sources.last!.y + sources.last!.height - mass) / 2
            var offset: CGFloat = 0
            for source in sources {
                join(source.metric, trunkX, source.y, px, py + offset, source.height, 0.26...0.53)
                offset += source.height
            }
            pool = CGRect(x: px, y: py, width: 2, height: mass)
            trunkX = px + 2
            trunkStart = py
        } else { pool = nil }

        for node in allocations {
            if node.id == .spent {
                var offset: CGFloat = 0
                for leaf in categories {
                    join(leaf.metric, trunkX, trunkStart + offset, x1, node.y + offset, leaf.height, 0.20...0.47)
                    join(leaf.metric, x1 + rail, node.y + offset, x2, leaf.y, leaf.height, 0.46...0.90)
                    offset += leaf.height
                }
            } else {
                join(node.metric, trunkX, trunkStart, x1, node.y, node.height, 0.27...0.70)
            }
            trunkStart += node.height
        }
        ribbons = bands
    }
}

private struct RibbonDiagram: View {
    let model: RibbonModel, currency: String
    @Binding var selection: CashFlowBranch
    private enum LayoutSize: Equatable, Sendable { case compact, regular, wide }
    @State private var layoutSize = LayoutSize.regular
    @State private var hovered: CashFlowBranch?
    @FocusState private var focused: CashFlowBranch?
    private var compact: Bool { layoutSize == .compact }
    private var diagramHeight: CGFloat {
        // Space for labels is independent of band thickness. Even penny-sized
        // branches keep their true proportion and a full-size target.
        let mass: CGFloat = compact ? 95 : 143
        func room(_ metrics: [RibbonMetric], slot: CGFloat, gap: CGFloat, top: CGFloat) -> CGFloat {
            metrics.reduce(top + 10) { $0 + max(slot, CGFloat(amountValue($1.amount / model.funds)) * mass) }
                + CGFloat(max(0, metrics.count - 1)) * gap
        }
        return max(compact ? 172 : 274,
                   room(model.sources, slot: compact ? 12 : 34, gap: compact ? 8 : 15, top: 42),
                   room(model.allocations, slot: compact ? 10 : 42, gap: compact ? 18 : 36, top: compact ? 29 : 70),
                   room(model.categories, slot: compact ? 8 : 31, gap: compact ? 5 : 8, top: 32))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            GeometryReader { proxy in
                let g = RibbonGeometry(model: model, size: proxy.size, compact: compact)
                ZStack(alignment: .topLeading) {
                    // The money runs across from its sources to where it went.
                    ZStack(alignment: .topLeading) {
                        ForEach(g.ribbons) { ribbon in
                            let ink = ribbon.ink
                            let emphasis = hovered == ribbon.key || focused == ribbon.key ? 0.12 : 0
                            // Flat, translucent fills so crossing ribbons stay readable. The selected flow
                            // keeps its own colour and comes forward; the rest step back.
                            let strength = ribbon.key == selection ? ribbon.strengths.upperBound
                                : (ribbon.strengths.lowerBound + ribbon.strengths.upperBound) / 2 * 0.8
                            ribbon.path.fill(ink.opacity(min(1, strength + emphasis)))
                                .contentShape(ribbon.path)
                                .onTapGesture { selection = ribbon.key }
                                .onHover { inside in hovered = inside ? ribbon.key : nil }
                                .accessibilityHidden(true)
                        }
                        if let pool = g.pool { Path(pool).fill(Color.textSecondary.opacity(0.55)).allowsHitTesting(false) }
                    }.wipesIn().motion(.state, value: selection).motion(.state, value: hovered)
                    ForEach(g.sources + g.allocations + g.categories) { node in
                        Rectangle().fill(node.metric.ink).frame(width: RibbonGeometry.rail, height: max(0.75, node.height))
                            .position(x: node.x + RibbonGeometry.rail / 2, y: node.center).allowsHitTesting(false)
                    }
                    heading("Sources", x: 0, width: compact ? proxy.size.width * 0.28 : g.firstX + 5)
                    heading("Uses", x: g.middleX - 4, width: compact ? proxy.size.width * 0.19 : max(50, min(99, g.lastX - g.middleX - 10)))
                    if !model.categories.isEmpty {
                        heading("Spending categories", x: compact ? proxy.size.width * 0.67 : g.lastX,
                                width: compact ? proxy.size.width * 0.33 : proxy.size.width - g.lastX)
                    }
                    if !compact {
                        ForEach(g.sources) { node in
                            amountButton(node.metric)
                                .frame(width: g.firstX - 9, alignment: .leading)
                                .position(x: (g.firstX - 9) / 2, y: node.center)
                        }
                        ForEach(g.allocations) { node in
                            let labelWidth = model.categories.isEmpty ? 115 : max(0, min(115, g.lastX - g.middleX - 12))
                            // The top ranked ribbon can rise steeply above the split.
                            // Keep the spent label over the junction, away from its outgoing path.
                            let split = node.id == .spent
                            amountButton(node.metric)
                                .frame(width: labelWidth, alignment: split ? .center : .leading)
                                .position(x: split ? node.x : node.x + 10 + labelWidth / 2,
                                          y: split ? node.y - 26 : node.center)
                        }
                        ForEach(g.categories) { node in
                            let labelWidth = proxy.size.width - g.lastX - 14
                            categoryButton(node.metric)
                                .frame(width: labelWidth)
                                .position(x: g.lastX + 14 + labelWidth / 2, y: node.center)
                        }
                    }
                }
            }.frame(height: diagramHeight)
            if compact {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168), spacing: Space.x3)], alignment: .leading, spacing: Space.x1) {
                    ForEach(model.sources + model.allocations + model.categories) { metric in categoryButton(metric) }
                }
            }
        }
        .onGeometryChange(for: LayoutSize.self) {
            $0.size.width < 595 ? .compact : ($0.size.width < 800 ? .regular : .wide)
        } action: { layoutSize = $0 }
        .onMoveCommand { move in
            guard let focused, let i = model.keys.firstIndex(of: focused) else { return }
            let offset: Int
            switch move { case .left, .up: offset = -1; case .right, .down: offset = 1; default: return }
            let next = model.keys[min(max(i + offset, 0), model.keys.count - 1)]
            self.focused = next
            selection = next
        }
    }

    private func heading(_ title: String, x: CGFloat, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Text(title).font(.role(.caption)).lineLimit(1)
                .minimumScaleFactor(0.72).foregroundStyle(Color.textSecondary)
            Rectangle().fill(Color.rule).frame(height: 1)
        }.frame(width: width, height: 20, alignment: .topLeading).position(x: x + width / 2, y: 10)
    }

    private func amountButton(_ metric: RibbonMetric) -> some View {
        Button { selection = metric.id } label: {
            VStack(alignment: .leading, spacing: Space.half) {
                Text(metric.label).font(.role(selection == metric.id ? .bodyStrong : .body)).lineLimit(1).minimumScaleFactor(0.75)
                Text(metric.formatted(currency)).font(.role(metric.id == .income ? .figure : .heading)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .foregroundStyle(metric.id == .netActivity ? metric.ink : Color.text)
            }.foregroundStyle(Color.text)
                .contentShape(Rectangle())
        }.buttonStyle(.row).focused($focused, equals: metric.id)
            .accessibilityLabel("\(metric.label), \(metric.formatted(currency, cents: true))")
            .help(metric.label + ", " + metric.formatted(currency, cents: true))
            .accessibilityIdentifier(metric.identifier)
            .accessibilityAddTraits(selection == metric.id ? .isSelected : [])
    }

    private func categoryButton(_ metric: RibbonMetric) -> some View {
        Button { selection = metric.id } label: {
            VStack(spacing: Space.x1) {
                HStack(spacing: Space.x2) {
                    if compact {
                        RoundedRectangle(cornerRadius: 2).fill(metric.ink).frame(width: 8, height: 8)
                    } else {
                        if case .category(let name) = metric.id {
                            CategoryIcon(category: name, size: 18)
                        } else {
                            Image(systemName: "square.stack").foregroundStyle(Color.textSecondary).frame(width: 18)
                        }
                    }
                    Text(metric.label).font(.role(selection == metric.id ? .bodyStrong : .body))
                    Spacer(minLength: 0)
                    if layoutSize == .wide, model.spent > 0 {
                        Text(branchPercent(metric.amount, of: model.spent))
                            .font(.role(.caption)).monospacedDigit().foregroundStyle(Color.textSecondary)
                    }
                    Text(metric.formatted(currency)).font(.role(.amountStrong)).monospacedDigit().layoutPriority(1)
                }.lineLimit(1).minimumScaleFactor(0.72)
                Rectangle().fill(selection == metric.id || hovered == metric.id ? metric.id.ink : Color.rule)
                    .frame(height: selection == metric.id ? 2 : 1)
            }.padding(.vertical, Space.x1).contentShape(Rectangle())
        }.buttonStyle(.row).foregroundStyle(Color.text)
            .onHover { inside in hovered = inside ? metric.id : nil }
            .focused($focused, equals: metric.id)
            .accessibilityLabel("\(metric.label), \(metric.formatted(currency, cents: true))")
            .help(metric.label + ", " + metric.formatted(currency, cents: true))
            .accessibilityIdentifier(metric.identifier)
            .accessibilityAddTraits(selection == metric.id ? .isSelected : [])
    }
}

private func branchPercent(_ amount: Decimal, of total: Decimal) -> String {
    guard total > 0 else { return "—" }
    if amount > 0 && amount / total < 0.001 { return "<0.1%" }
    return (amount / total).formatted(.percent.precision(.fractionLength(1)))
}

private struct RibbonInspector: View {
    let flow: MonthlyCashFlow, previous: MonthlyCashFlow?
    let previousLabel: String
    let key: CashFlowBranch
    let transfers: TransferBreakdown
    let showTransfer: (TransferBreakdown.Group.ID) -> Void
    let selectCategory: (String) -> Void
    let onShowEntries: (CashFlowBranch, CashFlowMerchant?) -> Void

    // The enclosing view is scoped to one ledger revision, currency and month.
    // A branch selection only loads the merchants on that branch.
    private struct MerchantDetails: Sendable {
        let branch: CashFlowBranch
        let items: [CashFlowMerchant]
        let credits: Decimal
    }
    @State private var details: MerchantDetails?
    @State private var expanded = false
    private var value: Decimal { flow.amount(for: key) }
    private var isNet: Bool { key == .saved || key == .drawdown }
    private var signed: Bool { key == .netActivity || key == .netTransfers || key.isTransferComponent }

    var body: some View {
        let count = isNet ? flow.transactions.count : flow.transactions(for: key).count
        VStack(alignment: .leading, spacing: Space.x3) {
            Caption("Selected flow")
            VStack(alignment: .leading, spacing: Space.x1) {
                HStack(spacing: Space.x2) {
                    if case .category(let name) = key { CategoryIcon(category: name, size: 22) }
                    Text(key == .netTransfers ? flow.transferLabel : key.title).font(.role(.heading)).foregroundStyle(Color.text)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Text(signed ? signedMoney(value, flow.currency) : money(value, flow.currency)).font(.role(.figure))
                    .foregroundStyle(key == .netActivity ? Color.change(value) : Color.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(note).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let previous {
                let delta = flow.change(for: key, from: previous)
                let risingIsGood = key == .income || key == .refunds || key == .saved || key == .netActivity
                statistic(previousLabel, signedMoney(delta, flow.currency), tint: key == .netTransfers || key.isTransferComponent ? .text : .change(delta, risingIsGood: risingIsGood))
            }
            Rule()
            switch key {
            case .netTransfers:
                if !transfers.unpaired.isEmpty {
                    ForEach([CashFlowBranch.cardPayments, .savingsOut, .savingsIn, .transfersOut, .transfersIn], id: \.self) { branch in
                        let amount = flow.amount(for: branch)
                        if amount != 0 { statistic(branch.title, signedMoney(amount, flow.currency)) }
                    }
                } else {
                    statistic("Sent", signedMoney(-transfers.sent, flow.currency))
                    statistic("Received", signedMoney(transfers.received, flow.currency))
                }
                transferGroups
            case .netActivity:
                statistic("Net cash flow", signedMoney(flow.netSavings, flow.currency))
                statistic(flow.transferLabel, signedMoney(flow.netTransfers, flow.currency))
            case .saved, .drawdown:
                statistic("Net income", money(flow.netIncome, flow.currency))
                statistic("Net spending", money(flow.netSpending, flow.currency))
            case .spent:
                categoryBreakdown(flow.categories[...])
            case .remainder(let offset):
                categoryBreakdown(flow.categories.dropFirst(offset))
            default:
                if let details, details.branch == key {
                    if details.credits > 0 {
                        statistic("Charges", money(value + details.credits, flow.currency, cents: true))
                        statistic("Credits", signedMoney(-details.credits, flow.currency, cents: true))
                    }
                    merchantBreakdown(details.items)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            if count > 0 {
                Button { onShowEntries(key, nil) } label: {
                    Text(isNet ? "See cash flow entries" : "See \(count.formatted()) " + (count == 1 ? "transaction" : "transactions"))
                        .font(.role(.body)).contentShape(Rectangle())
                }.buttonStyle(.pressable).foregroundStyle(Color.accent)
                    .accessibilityLabel("Show \(count) transactions for \(key.title)")
                    .accessibilityIdentifier("flow-show-entries")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: key) { [flow, key] in
            switch key {
            case .netTransfers, .netActivity, .saved, .drawdown, .spent, .remainder: return
            default: break
            }
            guard let next = try? await AppState.background({
                var credits = Decimal.zero
                if case .category(let name) = key,
                   LocalSpendingCategory.isFallback(name) {
                    credits = flow.transactions(for: key).reduce(0) { $0 + max(0, $1.amount) }
                }
                return MerchantDetails(branch: key, items: flow.merchants(for: key), credits: credits)
            }), !Task.isCancelled else { return }
            details = next
        }
        .onChange(of: key) { expanded = false }
    }

    private var note: String {
        switch key {
        case .netTransfers:
            if value == 0 { return "Transfers in and out balance across the accounts shown." }
            let direction = value < 0 ? "More went out than came in." : "More came in than went out."
            return direction + " Payments can appear here when the other account or posting date falls outside this view."
        case .savingsOut: return "Moved to savings. This reduces the balance here and is excluded from spending."
        case .savingsIn: return "Moved back from savings. This increases the balance here and is excluded from income."
        case .cardPayments: return "Card payments reduce debt. Purchases count as spending on the card itself."
        case .transfersIn: return "Transfers received without a matching debit in this view. Excluded from income."
        case .transfersOut: return "Transfers sent without a matching credit in this view. Excluded from spending."
        case .netActivity: return "The sum of all visible posted entries."
        case .saved: return "Income less spending before transfers."
        case .drawdown: return "Spending above net income for this period."
        case .income: return "Posted income after reversals, excluding transfers."
        case .refunds: return "Credits left after offsetting purchases in each category."
        case .reversals: return "Income reversals above recorded income."
        case .spent: return "Category spending before subtracting refunds beyond purchases."
        case .category(let name) where ["other", "others"].contains(SpendingCategory.key(name)):
            return "This category comes from an import, rule or edit. Select a merchant to review its charges."
        case .category(let name) where LocalSpendingCategory.needsDetail(name):
            return "These charges count toward spending. Their purpose is still uncertain. Select a merchant to review its entries."
        case .remainder(let offset):
            return "The next \(flow.categories.dropFirst(offset).count) categories by net spending. Select one to see its merchants."
        case .category:
            return branchPercent(value, of: flow.spent) + (flow.refunds > 0 ? " of spending before refunds beyond purchases" : " of spending")
        }
    }

    @ViewBuilder private var transferGroups: some View {
        if !transfers.unpaired.isEmpty {
            Caption("No matching side in this view")
            transferRows(transfers.unpaired, paired: false)
        }
        if !transfers.linked.isEmpty {
            Caption("Between your accounts, zero net effect")
            transferRows(transfers.linked, paired: true)
        }
    }

    private func transferRows(_ groups: [TransferBreakdown.Group], paired: Bool) -> some View {
        TransferGroupList(groups: groups, paired: paired, currency: flow.currency, show: showTransfer)
    }

    @ViewBuilder private func categoryBreakdown(_ items: ArraySlice<CategoryTotal>) -> some View {
        Caption("Categories")
        breakdown(items: Array(items)) { item in
            Button { selectCategory(item.category) } label: {
                detailRow(item.category, item.amount)
            }.buttonStyle(.row)
        }
    }

    @ViewBuilder private func merchantBreakdown(_ items: [CashFlowMerchant]) -> some View {
        Caption(key.isTransferComponent ? "Statement descriptions" : (key == .income ? "Income sources" : "Merchants"))
        breakdown(items: items) { item in
            Button { onShowEntries(key, item) } label: {
                detailRow(item.name, item.amount)
            }.buttonStyle(.row)
            .accessibilityHint("Show this merchant’s transactions")
            .accessibilityIdentifier("flow-merchant")
        }
    }

    @ViewBuilder private func breakdown<Item: Identifiable, Row: View>(items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        if expanded && items.count > 6 {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.x2) { ForEach(items, content: row) }
            }.frame(height: 190)
        } else {
            VStack(alignment: .leading, spacing: Space.x2) {
                ForEach(items.prefix(expanded ? items.count : 4), content: row)
            }
        }
        if items.count > 4 {
            Button(expanded ? "Show fewer" : "Show all \(items.count.formatted())") { expanded.toggle() }
                .font(.role(.caption)).buttonStyle(.pressable).foregroundStyle(Color.accent)
        }
    }

    private func detailRow(_ label: String, _ amount: Decimal) -> some View {
        HStack(spacing: Space.x2) {
            Text(label).font(.role(.body)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Text(money(amount, flow.currency, cents: true)).font(.role(.amountStrong)).monospacedDigit().fixedSize()
            RowDisclosure()
        }.frame(minHeight: Metrics.minimumTarget).contentShape(Rectangle())
            .help(label + ", " + money(amount, flow.currency, cents: true))
    }

    private func statistic(_ label: String, _ value: String, tint: Color = .text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
            Text(label).foregroundStyle(Color.textSecondary)
            Spacer(minLength: 0)
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(tint)
        }.font(.role(.caption))
    }
}

/// Keep both sides of a linked transfer together when opening the ledger.
private struct TransferGroupList: View {
    let groups: [TransferBreakdown.Group]
    let paired: Bool
    let currency: String
    let show: (TransferBreakdown.Group.ID) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            if expanded && groups.count > 5 {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.x2) {
                        ForEach(groups) { group in row(group) }
                    }
                }.frame(height: 210)
            } else {
                ForEach(groups.prefix(expanded ? groups.count : 3)) { group in row(group) }
            }
            if groups.count > 3 {
                Button(expanded ? "Show fewer" : "Show all \(groups.count) groups") { expanded.toggle() }
                    .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
            }
        }
    }

    private func row(_ group: TransferBreakdown.Group) -> some View {
        let amount = paired ? money(group.amount, currency) : signedMoney(group.amount, currency)
        let count = paired ? AppState.count(group.rows.count / 2, "transfer") : AppState.count(group.rows.count, "posting")
        return Button { show(group.id) } label: {
            VStack(alignment: .leading, spacing: Space.half) {
                HStack(spacing: Space.x1) {
                    Text(group.title).font(.role(.bodyStrong)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(amount).font(.role(.amountStrong)).monospacedDigit().fixedSize()
                    RowDisclosure()
                }
                Caption(group.detail + ", " + count).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.row)
            .help([group.title, group.detail, amount, count].joined(separator: ", "))
            .accessibilityIdentifier(paired ? "flow-linked-transfer" : "flow-unpaired-transfer")
    }
}
