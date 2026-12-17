import Charts
import FinanceCore
import SwiftUI

/// The same signed balances drive the headline, chart and account drill-down.
struct BalancePosition: Sendable {
    let accounts: [FinancialAccount]
    let estimated: Set<String>
    let missing: [FinancialAccount]
    let assets: Decimal
    let liabilities: Decimal
    let asOf: Date

    init(accounts: [FinancialAccount], all: [FinancialAccount], estimated: Set<String> = [], through: Date) {
        self.accounts = accounts
        self.estimated = estimated
        let ids = Set(accounts.map(\.id))
        missing = all.filter { !ids.contains($0.id) }
        assets = accounts.reduce(Decimal.zero) { $0 + max(0, $1.balance) }
        liabilities = accounts.reduce(Decimal.zero) { $0 - min(0, $1.balance) }
        asOf = accounts.map(\.asOf).max() ?? through
    }

    func amount(_ value: Decimal, currency: String, estimated: Bool) -> String {
        (estimated ? "~" : "") + money(value, currency, cents: true)
    }

    var carried: [FinancialAccount] {
        guard let start = Calendar.current.dateInterval(of: .month, for: asOf)?.start else { return [] }
        return accounts.filter { $0.asOf < start }.sorted { $0.asOf < $1.asOf }
    }
}

struct BalanceHeadline: View {
    let position: BalancePosition
    let currency: String
    let title: String
    var change: String?
    var tint = Color.textSecondary
    var identifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: Space.x8) {
                    headline.fixedSize()
                    Spacer(minLength: Space.x3)
                    components.fixedSize()
                }
                VStack(alignment: .leading, spacing: Space.x4) { headline; components }
            }
            if let first = position.carried.first {
                let count = position.carried.count
                let date = first.asOf.formatted(date: .abbreviated, time: .omitted)
                Label(count == 1 ? "\(first.name) uses the balance reported on \(date)." :
                        "\(count) balances carry forward from earlier months. The oldest is \(first.name) from \(date).",
                      systemImage: "clock")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("worth-carried")
            }
            if !position.missing.isEmpty {
                Label("Balances missing for " + ListFormatter.localizedString(byJoining: position.missing.map(\.name)) + ".",
                      systemImage: "exclamationmark.circle")
                    .font(.role(.caption)).foregroundStyle(Color.caution)
            }
        }
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption((position.missing.isEmpty ? title : "Reported subtotal") + " as of " +
                    position.asOf.formatted(.dateTime.month(.abbreviated).day().year()))
            Text(position.amount(position.assets - position.liabilities, currency: currency, estimated: !position.estimated.isEmpty))
                .font(.role(.figureLead)).lineLimit(1).minimumScaleFactor(0.65)
                .accessibilityIdentifier(identifier ?? "accounts-net-balance")
            if let change {
                Text(change).font(.role(.amount)).foregroundStyle(tint)
            }
        }
    }

    private var components: some View {
        HStack(alignment: .center, spacing: Space.x4) {
            Figure(label: "Assets", value: position.amount(position.assets, currency: currency,
                    estimated: position.accounts.contains { $0.balance >= 0 && position.estimated.contains($0.id) }))
            Image(systemName: "minus").foregroundStyle(Color.textSecondary).accessibilityLabel("minus")
            Figure(label: "Liabilities", value: position.amount(position.liabilities, currency: currency,
                    estimated: position.accounts.contains { $0.balance < 0 && position.estimated.contains($0.id) }))
        }
    }
}

/// Each side has its own denominator. A liability never increases the size of the assets.
struct BalanceComposition: View {
    let position: BalancePosition
    let currency: String
    let open: (FinancialAccount) -> Void
    @State private var showDebt = false
    @State private var selected: String?
    @State private var hovered: String?
    @State private var expanded = false
    @State private var width: CGFloat = 800

    private struct Slice: Identifiable {
        let account: FinancialAccount
        let share: Int
        let index: Int
        let fraction: Double
        var id: String { account.id }
        var shareLabel: String { share == 0 ? "<1%" : "\(share)%" }
        var color: Color { .series(index) }
    }

    private var debt: Bool { position.assets == 0 || (showDebt && position.liabilities > 0) }

    private var slices: [Slice] {
        let rows = position.accounts.filter { debt ? $0.balance < 0 : $0.balance > 0 }.sorted {
            abs($0.balance) == abs($1.balance) ? ($0.name, $0.id) < ($1.name, $1.id) : abs($0.balance) > abs($1.balance)
        }
        let total = debt ? position.liabilities : position.assets
        guard total > 0 else { return [] }
        let shares = Shares.wholePercents(rows.map { abs($0.balance) })
        return rows.enumerated().map { index, account in
            Slice(account: account, share: shares[index], index: index, fraction: amountValue(abs(account.balance) / total))
        }
    }

    var body: some View {
        let parts = slices
        let focus = parts.first { $0.id == (hovered ?? selected) } ?? parts.first
        let layout = width < 470 ? AnyLayout(VStackLayout(alignment: .center, spacing: Space.x4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: Space.x6))
        if let focus {
            VStack(alignment: .leading, spacing: Space.x3) {
                HStack {
                    Text("Account mix").font(.role(.heading)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if position.assets > 0 && position.liabilities > 0 {
                        Picker("Account mix", selection: $showDebt) {
                            Text("Assets").tag(false)
                            Text("Liabilities").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("balance-mix-side")
                    } else {
                        Caption(debt ? "Liabilities" : "Assets")
                    }
                }
                layout {
                    ring(parts, focus: focus)
                    VStack(alignment: .leading, spacing: Space.x1) {
                        ForEach(expanded ? parts : Array(parts.prefix(5))) { part in
                            balanceRow(part, focused: part.id == focus.id)
                        }
                        if parts.count > 5 {
                            Button(expanded ? "Show fewer" : "Show all \(parts.count) accounts") { expanded.toggle() }
                                .buttonStyle(.pressable).font(.role(.body)).foregroundStyle(Color.accent)
                        }
                    }.frame(maxWidth: .infinity)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: debt) { hovered = nil; selected = nil; expanded = false }
            .onChange(of: currency) { hovered = nil; selected = nil; expanded = false }
        }
    }

    private func ring(_ parts: [Slice], focus: Slice) -> some View {
        let diameter: CGFloat = width < 680 ? 148 : 182
        return Chart(parts) { part in
            SectorMark(angle: .value("Share", part.fraction), innerRadius: .ratio(0.73),
                       outerRadius: .ratio(part.id == focus.id ? 1 : 0.94))
                .foregroundStyle(part.color)
        }
        .chartLegend(.hidden)
        .chartAngleSelection(value: Binding<Double?>(get: { nil }, set: { angle in
            guard let angle else { return }
            var limit = 0.0
            for part in parts {
                limit += part.fraction
                if angle <= limit {
                    selected = part.id
                    if part.index >= 5 { expanded = true }
                    break
                }
            }
        }))
        .overlay {
            VStack(spacing: Space.x1) {
                Text(focus.shareLabel).font(.role(.title)).monospacedDigit()
                Text(focus.account.name).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    .lineLimit(2).multilineTextAlignment(.center)
            }.frame(width: diameter * 0.57).allowsHitTesting(false)
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }

    private func balanceRow(_ part: Slice, focused: Bool) -> some View {
        let amount = position.amount(part.account.balance, currency: currency, estimated: position.estimated.contains(part.id))
        return Button {
            selected = part.id
            open(part.account)
        } label: {
            HStack(spacing: Space.x3) {
                Image(systemName: part.account.kind.ledgerSymbol).font(.role(.heading)).foregroundStyle(part.color)
                    .frame(width: 24)
                VStack(spacing: Space.x2) {
                    HStack(spacing: Space.x2) {
                        Text(part.account.name).font(.role(.bodyStrong)).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(part.shareLabel).font(.role(.caption)).monospacedDigit().foregroundStyle(Color.textSecondary)
                        Text(amount).font(.role(.amountStrong)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    GeometryReader { proxy in
                        Capsule().fill(Color.dataContext).overlay(alignment: .leading) {
                            Capsule().fill(part.color).frame(width: proxy.size.width * CGFloat(part.fraction))
                        }
                    }.frame(height: Space.x1)
                }
                RowDisclosure()
            }
            .padding(Space.x2).contentShape(Rectangle())
            .background(focused ? Color.well : Color.clear, in: RoundedRectangle(cornerRadius: Radius.element))
        }
        .buttonStyle(.row)
        .onHover { over in hovered = over ? part.id : nil }
        .accessibilityLabel("\(part.account.name), \(amount), \(part.shareLabel) of \(debt ? "liabilities" : "assets")")
        .accessibilityIdentifier("balance-share-" + part.account.id)
    }
}
