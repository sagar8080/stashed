import SwiftUI
import FinanceCore

/// Allocation and evidence share a selection so an open ledger can follow the selected branch.
struct CashFlowView: View {
    let flow: MonthlyCashFlow
    let previous: MonthlyCashFlow?
    /// Names what `previous` covers: the whole prior month, or its first days while this one runs.
    var previousLabel = "vs. prior month"
    let accounts: [FinancialAccount]
    @Binding var selection: String
    let onShowEntries: (String) -> Void

    @State private var width: CGFloat = 1000
    private var model: RibbonModel { RibbonModel(flow) }
    private var selected: String { model.keys.contains(selection) ? selection : model.defaultKey }

    var body: some View {
        let stacked = width < 770
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 22))
        layout {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Cash flow").font(.role(.heading))
                    Text(summary).font(.role(.body)).foregroundStyle(Color.textSecondary)
                }
                if model.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No posted cash flow").font(.role(.bodyStrong))
                        Text("Choose a month with income or expenses.").font(.role(.body)).foregroundStyle(Color.textSecondary)
                    }.padding(.vertical, 27)
                } else {
                    RibbonDiagram(model: model, currency: flow.currency, selection: $selection)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !model.sources.isEmpty {
                if stacked { Rectangle().fill(Color.rule).frame(height: 1) }
                else { Rectangle().fill(Color.rule).frame(width: 1) }
                RibbonInspector(flow: flow, previous: previous, previousLabel: previousLabel, accounts: accounts, key: selected, onShowEntries: onShowEntries)
                    .frame(width: stacked ? nil : min(258, max(211, width * 0.225)), alignment: .leading)
            }
        }
        .foregroundStyle(Color.text)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: selected, initial: true) {
            if selection != selected { selection = selected }
        }
        .onChange(of: selection) {
            if !model.keys.contains(selection) && !model.keys.isEmpty { selection = model.defaultKey }
        }
    }

    private var summary: String {
        if flow.drawdown > 0 {
            return "\(flowMoney(flow.drawdown, flow.currency)) was needed beyond this month’s inflows."
        }
        if flow.refunds > 0 {
            return "Available funds include \(flowMoney(flow.refunds, flow.currency)) in excess refunds."
        }
        if flow.income > 0 {
            let kept = flow.netSavings / flow.income * 100
            return "For every \(flowMoney(100, flow.currency)) earned, about \(money(kept, flow.currency)) remained after expenses."
        }
        return "Posted activity in \(flow.currency)."
    }
}

/// The diagram is a summary, so it speaks in whole units (DESIGN.md § Money).
private func flowMoney(_ amount: Decimal, _ code: String) -> String { money(amount, code) }

private enum RibbonInk {
    /// Money in and money kept are green, money that ran short is red, the spending trunk is
    /// neutral, and each spending category flows in its own colour, the one its icon wears
    /// in the ledger and its bar in Budgets.
    static func color(_ key: String) -> Color {
        switch key {
        case "Income", "Refunds", "Saved": Color.gain
        case "Drawdown", "Income reversals": Color.loss
        case "Spent": Color.textSecondary
        default: Color.category(key)
        }
    }

    /// Whether a rise in this flow is good news: more income or more saved is, more spending isn't.
    static func risingIsGood(_ key: String) -> Bool {
        ["Income", "Refunds", "Saved"].contains(key)
    }
}

private struct RibbonMetric: Identifiable {
    let id: String
    let amount: Decimal
    init(_ key: String, _ value: Decimal) { id = key; amount = value }
}

private struct RibbonModel {
    let sources: [RibbonMetric]
    let allocations: [RibbonMetric]
    let categories: [RibbonMetric]
    let funds: Decimal
    var keys: [String] { (sources + allocations + categories).map(\.id) }
    var defaultKey: String { categories.first?.id ?? allocations.first?.id ?? sources.first?.id ?? "" }

    init(_ flow: MonthlyCashFlow) {
        sources = [RibbonMetric("Income", flow.income), RibbonMetric("Refunds", flow.refunds),
                   RibbonMetric("Drawdown", flow.drawdown)].filter { $0.amount > 0 }
        allocations = [RibbonMetric("Spent", flow.spent), RibbonMetric("Income reversals", flow.incomeReversals),
                       RibbonMetric("Saved", flow.saved)].filter { $0.amount > 0 }
        categories = flow.categories.filter { $0.amount > 0 }.map { RibbonMetric($0.category, $0.amount) }
        funds = flow.income + flow.refunds + flow.drawdown
    }

    func amount(for key: String) -> Decimal { (sources + allocations + categories).first { $0.id == key }?.amount ?? 0 }
}

private struct RibbonNode: Identifiable {
    let metric: RibbonMetric
    let x: CGFloat, y: CGFloat, height: CGFloat
    var id: String { metric.id }
    var center: CGFloat { y + height / 2 }
}

private struct Ribbon: Identifiable {
    let id: Int, key: String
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
        let x0: CGFloat = compact ? 8 : min(112, max(77, w * 0.14))
        let x1: CGFloat = model.categories.isEmpty ? w * 0.62 : (compact ? w * 0.44 : w * 0.43)
        let x2: CGFloat = compact ? w - 13 : w - max(112, min(170, w * 0.205))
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
        allocations = arrange(model.allocations, x: x1, minSlot: compact ? 9 : 34, gap: compact ? 18 : 36, top: compact ? 29 : 62)
        categories = arrange(model.categories, x: x2, minSlot: compact ? 8 : 26, gap: compact ? 5 : 8, top: compact ? 27 : 32)
        var bands: [Ribbon] = []
        func join(_ key: String, _ xA: CGFloat, _ yA: CGFloat, _ xB: CGFloat, _ yB: CGFloat,
                  _ height: CGFloat, _ strengths: ClosedRange<Double>) {
            guard height > 0, xA < xB else { return }
            let c = (xB - xA) * 0.5
            var p = Path()
            p.move(to: CGPoint(x: xA, y: yA))
            p.addCurve(to: CGPoint(x: xB, y: yB), control1: CGPoint(x: xA + c, y: yA), control2: CGPoint(x: xB - c, y: yB))
            p.addLine(to: CGPoint(x: xB, y: yB + height))
            p.addCurve(to: CGPoint(x: xA, y: yA + height), control1: CGPoint(x: xB - c, y: yB + height), control2: CGPoint(x: xA + c, y: yA + height))
            p.closeSubpath()
            bands.append(Ribbon(id: bands.count, key: key, path: p, strengths: strengths))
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
                join(source.id, trunkX, source.y, px, py + offset, source.height, 0.26...0.53)
                offset += source.height
            }
            pool = CGRect(x: px, y: py, width: 2, height: mass)
            trunkX = px + 2
            trunkStart = py
        } else { pool = nil }

        for node in allocations {
            if node.id == "Spent" {
                var offset: CGFloat = 0
                for leaf in categories {
                    join(leaf.id, trunkX, trunkStart + offset, x1, node.y + offset, leaf.height, 0.20...0.47)
                    join(leaf.id, x1 + rail, node.y + offset, x2, leaf.y, leaf.height, 0.46...0.90)
                    offset += leaf.height
                }
            } else {
                join(node.id, trunkX, trunkStart, x1, node.y, node.height, 0.27...0.70)
            }
            trunkStart += node.height
        }
        ribbons = bands
    }
}

private struct RibbonDiagram: View {
    let model: RibbonModel, currency: String
    @Binding var selection: String
    @State private var width: CGFloat = 650
    @State private var hovered: String?
    @FocusState private var focused: String?
    private var compact: Bool { width < 495 }
    private var diagramHeight: CGFloat { compact ? 158 : (model.allocations.count > 2 ? 327 : 274) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                let g = RibbonGeometry(model: model, size: proxy.size, compact: compact)
                ZStack(alignment: .topLeading) {
                    ForEach(g.ribbons) { ribbon in
                        let ink = RibbonInk.color(ribbon.key)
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
                    ForEach(g.sources + g.allocations + g.categories) { node in
                        Rectangle().fill(RibbonInk.color(node.id)).frame(width: RibbonGeometry.rail, height: max(0.75, node.height))
                            .position(x: node.x + RibbonGeometry.rail / 2, y: node.center).allowsHitTesting(false)
                    }
                    heading("Money in", x: 0, width: compact ? proxy.size.width * 0.28 : g.firstX + 5)
                    heading("Allocation", x: g.middleX - 4, width: compact ? proxy.size.width * 0.19 : max(50, min(99, g.lastX - g.middleX - 10)))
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
                            let labelWidth = min(115, g.lastX - g.middleX - 12)
                            amountButton(node.metric)
                                .frame(width: labelWidth, alignment: .leading)
                                .position(x: node.x + (node.id == "Spent" ? -4 : 10) + labelWidth / 2,
                                          y: node.id == "Spent" ? node.y - 21 : node.center)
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 12)], alignment: .leading, spacing: 5) {
                    ForEach(model.sources + model.allocations + model.categories) { metric in categoryButton(metric) }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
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
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.role(.caption)).lineLimit(1)
                .minimumScaleFactor(0.72).foregroundStyle(Color.textSecondary)
            Rectangle().fill(Color.rule).frame(height: 1)
        }.frame(width: width, height: 20, alignment: .topLeading).position(x: x + width / 2, y: 10)
    }

    private func amountButton(_ metric: RibbonMetric) -> some View {
        Button { selection = metric.id } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(metric.id).font(.role(selection == metric.id ? .bodyStrong : .body))
                Text(flowMoney(metric.amount, currency)).font(.role(metric.id == "Income" ? .figure : .heading)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .foregroundStyle(metric.id == "Saved" || metric.id == "Drawdown" ? RibbonInk.color(metric.id) : Color.text)
            }.foregroundStyle(Color.text)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).focused($focused, equals: metric.id)
            .accessibilityLabel("\(metric.id), \(money(metric.amount, currency, cents: true))")
            .accessibilityIdentifier("flow-" + metric.id.lowercased())
            .accessibilityAddTraits(selection == metric.id ? .isSelected : [])
    }

    private func categoryButton(_ metric: RibbonMetric) -> some View {
        Button { selection = metric.id } label: {
            VStack(spacing: 4) {
                HStack(spacing: Space.x2) {
                    if compact {
                        RoundedRectangle(cornerRadius: 2).fill(RibbonInk.color(metric.id)).frame(width: 8, height: 8)
                    } else {
                        CategoryIcon(category: metric.id, size: 18)
                    }
                    Text(metric.id).font(.role(selection == metric.id ? .bodyStrong : .body))
                    Spacer(minLength: 0)
                    Text(flowMoney(metric.amount, currency)).font(.role(.bodyStrong)).monospacedDigit()
                }.lineLimit(1).minimumScaleFactor(0.72)
                Rectangle().fill(selection == metric.id || hovered == metric.id ? RibbonInk.color(metric.id) : Color.rule)
                    .frame(height: selection == metric.id ? 2 : 1)
            }.padding(.vertical, 4).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Color.text)
            .onHover { inside in hovered = inside ? metric.id : nil }
            .focused($focused, equals: metric.id)
            .accessibilityLabel("\(metric.id), \(money(metric.amount, currency, cents: true))")
            .accessibilityIdentifier("flow-" + metric.id.lowercased())
            .accessibilityAddTraits(selection == metric.id ? .isSelected : [])
    }
}

private struct RibbonInspector: View {
    let flow: MonthlyCashFlow, previous: MonthlyCashFlow?
    let previousLabel: String
    let accounts: [FinancialAccount]
    let key: String
    let onShowEntries: (String) -> Void

    @State private var expandedBreakdown = false
    private var model: RibbonModel { RibbonModel(flow) }
    private var value: Decimal { model.amount(for: key) }
    private var isNet: Bool { key == "Saved" || key == "Drawdown" }
    private var title: String { key == "Other" ? "Other spending" : key }
    private var rows: [LedgerTransaction] { flow.transactions(for: key) }
    private var details: [CategoryTotal] { flow.breakdown(for: key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Caption("Selected flow")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: Space.x2) {
                    if model.categories.contains(where: { $0.id == key }) { CategoryIcon(category: key, size: 22) }
                    Text(title).font(.role(.heading)).foregroundStyle(Color.text)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Text(money(value, flow.currency)).font(.role(.figure))
                    .foregroundStyle(isNet ? RibbonInk.color(key) : Color.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(note).font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }
            separator
            VStack(alignment: .leading, spacing: 6) {
                if isNet {
                    statistic("Money in", flowMoney(flow.income, flow.currency))
                    if flow.refunds > 0 { statistic("Excess refunds", flowMoney(flow.refunds, flow.currency)) }
                    statistic("Money spent", flowMoney(flow.spent, flow.currency))
                    if flow.incomeReversals > 0 { statistic("Income reversals", flowMoney(flow.incomeReversals, flow.currency)) }
                } else {
                    if key != "Income" && flow.income > 0 { statistic("Share of income", percent(value, of: flow.income)) }
                    if let previous {
                        let delta = value - RibbonModel(previous).amount(for: key)
                        statistic(previousLabel, signed(delta),
                                  tint: .change(delta, risingIsGood: RibbonInk.risingIsGood(key)))
                    }
                }
            }
            if key == "Other" || key == "Spent", !details.isEmpty {
                separator
                VStack(alignment: .leading, spacing: 6) {
                    Caption("Categories")
                    let limit = expandedBreakdown ? details.count : min(details.count, 4)
                    ForEach(details.prefix(limit)) { item in
                        statistic(item.category, flowMoney(item.amount, flow.currency))
                    }
                    if details.count > 4 {
                        Button(expandedBreakdown ? "Show fewer" : "Show all \(details.count) categories") { expandedBreakdown.toggle() }
                            .font(.role(.caption)).buttonStyle(.link).foregroundStyle(Color.text)
                    }
                }
            } else if let row = rows.first {
                separator
                VStack(alignment: .leading, spacing: 5) {
                    Caption(rows.count == 1 ? "Transaction" : "Latest transaction")
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(row.merchant).font(.role(.bodyStrong)).lineLimit(2)
                        Spacer(minLength: 0)
                        Text(signed(row.amount)).font(.role(.caption)).monospacedDigit().fixedSize()
                            .foregroundStyle(Color.amount(row.amount, category: row.category))
                    }
                    let name = accounts.first { $0.id == row.accountID }?.name
                    Text([row.date.formatted(.dateTime.month(.abbreviated).day()), name].compactMap { $0 }.joined(separator: ", "))
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary).lineLimit(2)
                }
            }
            let count = isNet ? flow.transactions.count : rows.count
            if count > 0 {
                Button { onShowEntries(key) } label: {
                    Text(isNet ? "See cash flow entries" : "See transactions")
                        .font(.role(.body)).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Color.accent)
                    .accessibilityLabel("Show \(count) ledger entries for \(title)")
                    .accessibilityIdentifier("flow-show-entries")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: key) { expandedBreakdown = false }
    }

    private var separator: some View { Rectangle().fill(Color.rule).frame(height: 1) }

    private var note: String {
        switch key {
        case "Saved": return percent(value, of: flow.income + flow.refunds) + " of inflows kept this month"
        case "Drawdown": return percent(value, of: flow.spent + flow.incomeReversals) + " of outflows funded from balances"
        case "Income", "Refunds": return percent(value, of: model.funds) + " of available funds"
        case "Spent", "Income reversals": return percent(value, of: model.funds) + " of available funds used"
        default: return percent(value, of: flow.spent) + " of all spending"
        }
    }

    private func percent(_ amount: Decimal, of total: Decimal) -> String {
        guard total > 0 else { return "—" }
        return (amount / total).formatted(.percent.precision(.fractionLength(1)))
    }

    private func signed(_ amount: Decimal) -> String {
        signedMoney(amount, flow.currency)
    }

    private func statistic(_ label: String, _ value: String, tint: Color = .text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(label).foregroundStyle(Color.textSecondary)
            Spacer(minLength: 0)
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(tint)
        }.font(.role(.caption))
    }
}
