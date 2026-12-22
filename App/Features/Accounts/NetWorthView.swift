import Charts
import FinanceCore
import SwiftUI

private struct WorthReading: Sendable, Identifiable {
    let date: Date
    let position: BalancePosition
    /// A latest-balance snapshot with older or missing accounts is useful, but is never a historical point.
    let total: Decimal?
    var id: Date { date }
    var estimated: Bool { !position.estimated.isEmpty }
}

private struct WorthHistoryChart: View {
    let readings: [WorthReading]
    let focus: Date
    let currency: String
    let select: (Date) -> Void
    @State private var labelWidth: CGFloat = 0
    @State private var compact = false

    private struct Slot: Identifiable {
        let id: Int
        let date: Date
        let value: Decimal?
        let estimated: Bool
        let series: Int
    }

    /// The x axis is calendar time. Skip missing observations and begin a separate series after a gap.
    private var slots: [Slot] {
        guard let first = readings.first?.date, let last = readings.last?.date else { return [] }
        let calendar = Calendar.current
        let count = calendar.dateComponents([.month], from: first, to: last).month ?? 0
        var series = 0
        return (0...max(count, 0)).compactMap { index in
            guard let date = calendar.date(byAdding: .month, value: index, to: first) else { return nil }
            let entry = readings.first { $0.date == date }
            if entry?.total == nil { series += 1 }
            return Slot(id: index, date: date, value: entry?.total, estimated: entry?.estimated ?? false, series: series)
        }
    }

    var body: some View {
        let slots = self.slots
        let values = slots.compactMap(\.value)
        let bottom = values.min() ?? 0, top = values.max() ?? 0
        let low = amountValue(bottom), high = amountValue(top)
        let pad = high > low ? (high - low) * 0.18 : max(abs(high) * 0.02, 1)
        let ticks = Set([bottom, CurrencyPrecision.rounded((bottom + top) / 2, currency: currency), top]).sorted()
        let compactTicks = Set(ticks.map { axisMoney($0, currency) }).count == ticks.count
        VStack(alignment: .leading, spacing: Space.x2) {
            Chart {
                ForEach(slots) { slot in
                    if let value = slot.value {
                        let x = Double(slot.id)
                        AreaMark(x: .value("Month", x), yStart: .value("Floor", low - pad),
                                 yEnd: .value("Net worth", amountValue(value)), series: .value("Run", slot.series))
                            .foregroundStyle(Color.accent.fade)
                        LineMark(x: .value("Month", x), y: .value("Net worth", amountValue(value)),
                                 series: .value("Run", slot.series))
                            .foregroundStyle(Color.accent).lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        if slot.date == focus {
                            RuleMark(x: .value("Selected month", x))
                                .foregroundStyle(PS.bright.opacity(0.35)).lineStyle(StrokeStyle(dash: [3, 4]))
                        }
                        PointMark(x: .value("Month", x), y: .value("Net worth", amountValue(value)))
                            .symbol(slot.estimated ? .diamond : .circle)
                            .symbolSize(slot.date == focus ? 82 : 30)
                            .foregroundStyle(Color.accent)
                    }
                }
            }
            .chartYScale(domain: (low - pad)...(high + pad))
            .chartXScale(domain: -0.5...(Double(slots.count) - 0.5), range: .plotDimension(startPadding: 0, endPadding: 0))
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: ticks.map(amountValue)) { tick in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: Metrics.hairline, dash: [3, 4])).foregroundStyle(PS.leadRule)
                    if let value = tick.as(Double.self) {
                        AxisValueLabel {
                            Text(compactTicks ? axisMoney(Decimal(value), currency) : money(Decimal(value), currency, cents: true))
                                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }
                    }
                }
            }
            // A passive pointer crossing the plot (including on navigation)
            // must never change the month shown in the headline or account mix.
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle()).onTapGesture { location in
                        guard let frame = proxy.plotFrame, geometry[frame].contains(location),
                              let x: Double = proxy.value(atX: location.x - geometry[frame].minX), x.isFinite else { return }
                        let index = Int(x.rounded())
                        guard slots.indices.contains(index), slots[index].value != nil else { return }
                        select(slots[index].date)
                    }
                }
            }
            .chartBackground { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let plot = geometry[anchor]
                        Color.clear.onChange(of: plot, initial: true) {
                            labelWidth = max(0, geometry.size.width - plot.maxX)
                            compact = plot.width / CGFloat(max(1, slots.count)) < 35
                        }
                    }
                }
            }
            .chartPlotStyle { $0.wipesIn() }
            .chartReadout(slots.compactMap { slot in
                slot.value.map { ChartStop(x: Double(slot.id), title: slot.date.formatted(.dateTime.month(.wide).year()),
                    lines: [.init(name: slot.estimated ? "Estimated" : "Net worth", value: money($0, currency, cents: true), color: .accent, y: amountValue($0))]) }
            })
            .motion(.state, value: focus)
            .accessibilityHidden(true).frame(height: 182)
            HStack(spacing: 0) {
                ForEach(slots) { slot in
                    let active = slot.date == focus && slot.value != nil
                    Button { select(slot.date) } label: {
                        Text(slot.date.formatted(compact ? .dateTime.month(.narrow) : .dateTime.month(.abbreviated)))
                            .font(.role(.caption)).fontWeight(active ? .semibold : .regular)
                            .foregroundStyle(active ? Color.accent : Color.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: Metrics.minimumTarget)
                            .background(active ? PS.glass : Color.clear, in: RoundedRectangle(cornerRadius: Radius.inner))
                            .contentShape(Rectangle())
                    }.buttonStyle(.row).disabled(slot.value == nil)
                        .accessibilityLabel(slot.date.formatted(.dateTime.month(.wide).year()))
                        .accessibilityValue(slot.value.map { (slot.estimated ? "Estimated " : "") + money($0, currency, cents: true) } ?? "No complete balance")
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("worth-month-" + String(Calendar.current.component(.month, from: slot.date)))
                }
            }.padding(.trailing, labelWidth)
            if slots.contains(where: { $0.value == nil }) { Caption("Gaps mark months without balances for every account.") }
        }
    }
}

private struct WorthReport: Sendable {
    let readings: [WorthReading]

    init(source: LedgerSnapshot, shown: LedgerSnapshot, query: BalanceQuery) {
        let accounts = shown.accounts.filter { $0.currency.uppercased() == query.currency }
        let names = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Keep every imported posting, including hidden rows, but only for accounts the person owns.
        var raw = source
        raw.accounts = source.accounts.filter { names[$0.id] != nil }
        let journey = BalanceJourney(snapshot: raw, currency: query.currency, through: query.through,
                                     connectedSince: query.connected, calendar: query.calendar)
        var result: [WorthReading] = []
        for date in journey.months {
            guard let total = journey.total(in: date) else { continue }
            let values = journey.balances(in: date).compactMap { point -> FinancialAccount? in
                guard var account = names[point.accountID] else { return nil }
                account.balance = point.amount
                account.asOf = point.date
                return account
            }
            guard values.count == accounts.count else { continue }
            let position = BalancePosition(accounts: values, all: accounts, estimated: journey.estimatedIDs(in: date), through: date)
            result.append(WorthReading(date: date, position: position, total: total))
        }
        let reported = LedgerAnalytics(snapshot: shown, currency: query.currency, calendar: query.calendar)
            .reportedAccounts(asOf: query.through)
        let latest = BalancePosition(accounts: reported, all: accounts, through: query.through)
        if !reported.isEmpty, let month = query.calendar.dateInterval(of: .month, for: latest.asOf)?.start,
           result.last?.date != month {
            result.append(WorthReading(date: month, position: latest, total: nil))
        }
        readings = result
    }
}

struct BalanceQuery: Equatable, Sendable {
    let session: UInt64
    let revision: UInt64
    let currency: String
    let through: Date
    let connected: [String: Date]
    let calendar: Calendar

    @MainActor init(_ state: AppState) {
        session = state.session
        revision = state.ledgerRevision
        currency = state.currency.uppercased()
        through = state.throughToday
        connected = state.bankHistoryStart
        calendar = .current
    }
}

struct NetWorthView: View {
    let state: AppState
    @State private var loaded: BalanceQuery?
    @State private var report: WorthReport?

    var body: some View {
        let query = BalanceQuery(state)
        Group {
            if loaded != query {
                ProgressView("Preparing balances").frame(maxWidth: .infinity).padding(Space.x8)
            } else if report == nil {
                Label("Couldn’t prepare balances. Reopen Accounts to try again.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color.attention)
            } else if let report, !report.readings.isEmpty {
                WorthExplorer(state: state, readings: report.readings, currency: query.currency)
            } else {
                EmptyMessage(symbol: "chart.line.uptrend.xyaxis", title: "No balance reports yet",
                             detail: "Add a balance or connect an account to see your net worth in \(query.currency).") {
                    Button("Add account") { state.add() }.buttonStyle(PulseAction(primary: true))
                }
            }
        }
        .foregroundStyle(Color.text)
        .task(id: query) {
            let source = state.rawSnapshot, shown = state.snapshot
            let value = try? await state.screenReport(for: query) {
                WorthReport(source: source, shown: shown, query: query)
            }
            guard !Task.isCancelled, !state.isLocked, state.isReady, BalanceQuery(state) == query else { return }
            report = value
            loaded = query
        }
    }
}

private struct WorthExplorer: View {
    let state: AppState
    let readings: [WorthReading]
    let currency: String
    @State private var focus: Date?
    @State private var end: Date?
    @State private var length = 12
    @State private var details = false
    private let calendar = Calendar.current

    var body: some View {
        if let latest = readings.last {
            let index = readings.firstIndex { $0.date == focus } ?? readings.count - 1
            let current = readings[index]
            let window = visible(through: end ?? latest.date)
            VStack(alignment: .leading, spacing: PS.gap) {
                VStack(alignment: .leading, spacing: Space.x5) {
                controls(index: index)
                heading(index: index)
                let plotting = window.compactMap(\.total).count > 1
                if plotting {
                    WorthHistoryChart(readings: window, focus: current.date, currency: currency, select: select)
                }
                if (plotting && window.contains(where: \.estimated)) || current.estimated {
                    Label("~ Estimated" + (plotting ? ". Diamonds mark estimated months." : ""),
                          systemImage: "diamond").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                }.leadSurface()
                VStack(alignment: .leading, spacing: Space.x5) {
                if current.position.assets > 0 || current.position.liabilities > 0 {
                    BalanceComposition(position: current.position, currency: currency) { account in
                        state.openLedger(accountID: account.id, month: account.asOf)
                    }.accessibilityIdentifier("worth-composition")
                } else {
                    Caption(current.total == nil ? "Some balances are still missing." : "All reported accounts have zero balances.")
                }
                DisclosureGroup(isExpanded: $details) {
                    breakdown(current)
                } label: {
                    Text("Balance details").font(.role(.bodyStrong))
                    Spacer()
                    Caption("\(current.position.accounts.count) of \(current.position.accounts.count + current.position.missing.count) accounts")
                }.accessibilityIdentifier("worth-details")
                }.reportSurface()
            }
        }
    }

    @ViewBuilder private func heading(index: Int) -> some View {
        let reading = readings[index]
        if index > 0, let amount = reading.total, let previous = readings[index - 1].total,
           calendar.date(byAdding: .month, value: 1, to: readings[index - 1].date) == reading.date {
            let prior = readings[index - 1]
            let delta = amount - previous
            let change = (prior.estimated || reading.estimated ? "~" : "") + signedMoney(delta, currency, cents: true)
                + " since " + prior.position.asOf.formatted(.dateTime.month(.abbreviated).day().year())
            BalanceHeadline(position: reading.position, currency: currency, title: "Net worth", change: change,
                            tint: .change(delta), identifier: "worth-selected-value")
        } else {
            BalanceHeadline(position: reading.position, currency: currency, title: "Net worth", identifier: "worth-selected-value")
        }
    }

    @ViewBuilder private func controls(index: Int) -> some View {
        let date = readings[index].date
        HStack(spacing: Space.x2) {
            if readings.count == 1 {
                Label(date.formatted(.dateTime.month(.wide).year()), systemImage: "calendar")
                    .font(.role(.bodyStrong)).accessibilityIdentifier("worth-month-" + String(calendar.component(.month, from: date)))
            } else {
                HStack(spacing: Space.x1) {
                    step(index: index, offset: -1)
                    Menu {
                        ForEach(readings.reversed()) { entry in
                            Button(entry.date.formatted(.dateTime.month(.wide).year())) { select(entry.date) }
                        }
                    } label: {
                        Label(date.formatted(.dateTime.month(.wide).year()), systemImage: "calendar")
                    }
                    .fixedSize()
                    .accessibilityLabel("Select month").accessibilityValue(date.formatted(.dateTime.month(.wide).year()))
                    .accessibilityIdentifier("month")
                    step(index: index, offset: 1)
                }
            }
            if index < readings.count - 1 {
                Button("Latest") { focus = nil; end = nil }.buttonStyle(.pressable).foregroundStyle(Color.accent)
            }
            Spacer(minLength: 0)
            if readings.count > 1 {
                Picker("History range", selection: $length) {
                    Text("3M").tag(3).accessibilityLabel("3 months")
                    Text("6M").tag(6).accessibilityLabel("6 months")
                    Text("1Y").tag(12).accessibilityLabel("1 year")
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .accessibilityIdentifier("worth-history-range")
                    .onChange(of: length) { end = date }
            }
        }
    }

    private func step(index: Int, offset: Int) -> some View {
        Button {
            if readings.indices.contains(index + offset) { select(readings[index + offset].date) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).contentShape(Rectangle())
        }.buttonStyle(.borderless).disabled(!readings.indices.contains(index + offset))
            .accessibilityLabel(offset < 0 ? "Previous available month" : "Next available month")
            .accessibilityIdentifier(offset < 0 ? "month-previous" : "month-next")
    }

    private func select(_ month: Date) {
        guard let latest = readings.last else { return }
        if !visible(through: end ?? latest.date).contains(where: { $0.date == month }) { end = month }
        focus = month
    }

    private func visible(through end: Date) -> [WorthReading] {
        let start = calendar.date(byAdding: .month, value: 1 - length, to: end) ?? end
        return readings.filter { $0.date >= start && $0.date <= end }
    }

    private func breakdown(_ reading: WorthReading) -> some View {
        let position = reading.position
        let accounts = (position.accounts + position.missing).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        let missing = Set(position.missing.map(\.id))
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(accounts) { account in
                Rule()
                Button { state.openLedger(accountID: account.id, month: missing.contains(account.id) ? reading.date : account.asOf) } label: {
                    HStack(spacing: Space.x3) {
                        Image(systemName: account.kind.ledgerSymbol).foregroundStyle(Color.textSecondary).frame(width: 22)
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Text(account.name).font(.role(.bodyStrong)).lineLimit(1)
                            if !account.institution.isEmpty { Caption(account.institution) }
                        }
                        Spacer()
                        if missing.contains(account.id) {
                            Caption("No report")
                        } else {
                            let isEstimate = position.estimated.contains(account.id)
                            VStack(alignment: .trailing, spacing: Space.x1) {
                                Text(position.amount(account.balance, currency: currency, estimated: isEstimate)).font(.role(.amountStrong))
                                Caption((isEstimate ? "Estimated " : "Reported ") + account.asOf.formatted(date: .abbreviated, time: .omitted))
                            }
                        }
                        RowDisclosure()
                    }.padding(.vertical, Space.x2).contentShape(Rectangle())
                }.buttonStyle(.row).accessibilityIdentifier("worth-account-" + account.id)
            }
        }.padding(.top, Space.x2)
    }
}
