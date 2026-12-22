import Charts
import FinanceCore
import FinanceIntegrations
import SwiftUI
import UniformTypeIdentifiers

struct SaleCost: View {
    let state: AppState
    let event: InvestmentEvent
    @State private var cost = ""
    var body: some View {
        if let basis = state.records.saleBasis[event.id] {
            Button("Cost " + money(basis, event.currency, cents: true) + " ×") {
                state.updateRecords { $0.saleBasis[event.id] = nil }
            }.help("Remove the brokerage cost basis for this sale")
        } else {
            TextField("Broker cost basis", text: $cost).accessibilityLabel("Broker cost basis").frame(width: 145)
            let parsed = parsedMoney(cost, currency: event.currency)
            Button("Confirm") {
                if let parsed, parsed >= 0 { state.updateRecords { $0.saleBasis[event.id] = parsed } }
            }.disabled((parsed ?? -1) < 0)
        }
    }
}

struct PerformancePanel: View {
    let state: AppState
    let report: PulseReport
    let account: FinancialAccount
    let positions: [Position]
    @State private var selection: Date?
    @State private var symbol = ""
    @State private var key = ""
    @State private var importing = false
    @State private var busy = false
    @State private var failed = false
    @State private var task: Task<Void,Never>?
    var market: MarketHistory? {
        guard let data = state.records.markets[account.id], data.currency == report.currency else { return nil }
        return data
    }
    func amount(_ n: Decimal) -> String { money(n, report.currency, cents: true) }
    func percent(_ n: Decimal?) -> String { n?.formatted(.percent.precision(.fractionLength(2))) ?? "—" }

    private func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

    /// Always holds zero, and stays a real range when every return is zero.
    private func scale(_ periods: [InvestmentPeriod]) -> ClosedRange<Double> {
        let rates = periods.flatMap { [$0.returnRate(calendar: .current), market?.returnRate(from: $0.start.date, to: $0.id, calendar: .current)] }
            .compactMap { $0.map { amountValue($0 * 100) } }
        let low = min(0, rates.min() ?? 0), high = max(0, rates.max() ?? 0), room = max((high - low) * 0.1, high == low ? 1 : 0)
        return (low < 0 || high == low ? low - room : 0)...(high > 0 || high == low ? high + room : 0)
    }

    var body: some View {
        let periods = report.performance[account.id] ?? []
        VStack(alignment: .leading, spacing: Space.x3) {
            PulseHeading("Investment performance", info: "Bars estimate returns with Modified Dietz, weighting recorded transfers by days invested. A dot on the line is a return of zero. Missing transfers can distort returns. Unresolved entries suppress the estimate. Diamonds show price changes between matching dates only, excluding dividends and split adjustments.")
            if let current = selection.flatMap({ date in periods.min { abs($0.id.timeIntervalSince(date)) < abs($1.id.timeIntervalSince(date)) } }) ?? periods.last {
                Chart(periods) { period in
                    if let rate = period.returnRate(calendar: .current) {
                        BarMark(x: .value("Date", period.id), y: .value("Return (%)", amountValue(rate * 100)))
                            .foregroundStyle(PS.accent.opacity(current.id == period.id ? 1 : 0.35)).cornerRadius(Radius.inner)
                            .accessibilityLabel(day(period.id)).accessibilityValue("Estimated return " + percent(rate))
                        // A return of exactly zero has no bar to draw, so it gets a point on the line.
                        if rate == 0 {
                            PointMark(x: .value("Date", period.id), y: .value("Return (%)", 0.0))
                                .foregroundStyle(PS.accent.opacity(current.id == period.id ? 1 : 0.35)).accessibilityHidden(true)
                        }
                    }
                    if let rate = market?.returnRate(from: period.start.date, to: period.id, calendar: .current) {
                        PointMark(x: .value("Date", period.id), y: .value("Price change (%)", amountValue(rate * 100)))
                            .symbol(.diamond).foregroundStyle(PS.peach)
                            .accessibilityLabel("Price change, " + day(period.id)).accessibilityValue(percent(rate))
                    }
                    RuleMark(y: .value("Return (%)", 0.0)).foregroundStyle(PS.rule).lineStyle(StrokeStyle(lineWidth: Metrics.hairline)).accessibilityHidden(true)
                }
                .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { tick in
                    AxisGridLine().foregroundStyle(Color.rule)
                    if let value = tick.as(Double.self) { AxisValueLabel { Text(value.formatted(.number.precision(.fractionLength(0...1))) + "%") } }
                } }
                .chartYScale(domain: scale(periods)).chartPlotStyle { $0.risesIn(columns: periods.count) }.motion(.value, value: account.id).frame(height: 185).chartXSelection(value: $selection)
                HStack {
                    Picker("Period ending", selection: Binding(get: { current.id }, set: { selection = $0 })) {
                        ForEach(periods) { Text(day($0.id)).tag($0.id) }
                    }.frame(maxWidth: 290)
                    Spacer()
                    Text("Estimated return  " + percent(current.returnRate(calendar: .current))).font(PS.strong)
                    if let market {
                        Text(market.symbol + "  " + percent(market.returnRate(from: current.start.date, to: current.id, calendar: .current))).font(PS.strong)
                    }
                }
                PulseNote("Since " + current.start.date.formatted(date: .abbreviated, time: .omitted) + "    Balance change  " + amount(current.change) + "    Net transfers  " + amount(current.capital))
                if !current.flows.isEmpty {
                    Button("Review transfers") {
                        state.openLedger(selection: LedgerSelection(label: "Investment transfers", rows: current.flows), allTime: true)
                    }.buttonStyle(PulseAction())
                }
            } else {
                PulseNote("Returns need two monthly balance reports. You can track a benchmark or check a holding’s price now.")
            }
            if let market, let quote = market.prices.last {
                HStack {
                    Text(market.symbol + "  " + amount(quote.price)).font(PS.heading)
                    PulseNote(market.source + " / " + quote.date.formatted(date: .abbreviated, time: .omitted))
                    Spacer()
                    Button("Remove prices") { state.updateRecords { $0.markets[account.id] = nil } }
                }
                Chart(market.prices) { item in
                    LineMark(x: .value("Date", item.date), y: .value("Close", amountValue(item.price))).foregroundStyle(PS.sea)
                }.chartPlotStyle { $0.wipesIn() }
                    .chartReadout(market.prices.map { ChartStop(x: $0.date, title: $0.date.formatted(date: .abbreviated, time: .omitted),
                        lines: [.init(name: market.symbol, value: amount($0.price), color: PS.sea, y: amountValue($0.price))]) })
                    .frame(height: 110)
                if let holding = positions.first(where: { !$0.linked && $0.symbol.uppercased() == market.symbol }),
                   Calendar.current.compare(quote.date, to: holding.date, toGranularity: .day) != .orderedAscending,
                   let revised = Position(id: holding.id, accountID: account.id, symbol: holding.symbol, currency: report.currency,
                                          units: holding.units, price: quote.price, basis: holding.basis, date: quote.date) {
                    Button("Use this close for my manual holding") {
                        state.updateRecords { book in
                            if let i = book.positions.firstIndex(of: holding) { book.positions[i] = revised }
                        }
                    }.buttonStyle(PulseAction())
                }
            }
            DisclosureGroup("Compare a benchmark or check a closing price") {
                VStack(alignment: .leading, spacing: Space.x3) {
                    PulseNote("One series per account. A new series replaces the previous one. Import a CSV with date,symbol,currency,close and dates like 2025-01-31.")
                    Button("Import prices") { importing = true }
                    if report.currency == "USD" {
                        PulseNote("For US listings quoted in USD only. Fetch sends the ticker and your key to Alpha Vantage once. Stashed saves closing prices locally and discards the key.")
                        HStack {
                            TextField("US ticker", text: $symbol).accessibilityLabel("US ticker")
                            SecureField("Alpha Vantage key", text: $key)
                            Button("Fetch daily closes") {
                                let ticker = symbol.uppercased(), secret = key
                                key = ""
                                load { try await MarketHistory.usDaily(symbol: ticker, key: secret) }
                            }.disabled(key.isEmpty || symbol.isEmpty)
                        }
                    }
                }.disabled(busy)
            }
            if busy { ProgressView() }
            if failed { PulseNote("Prices unavailable. Check the file, ticker or provider access. Your previous series is unchanged.") }
        }.reportSurface()
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText]) { result in
            guard case .success(let url) = result else { return }
            let currency = report.currency
            load {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw MarketHistory.Failure.invalid }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                return try MarketHistory.csv(handle.read(upToCount: 1_000_001) ?? Data(), currency: currency)
            }
        }.onDisappear { task?.cancel(); key = "" }
    }
    func load(_ operation: @escaping @Sendable () async throws -> MarketHistory) {
        let session = state.session
        busy = true
        failed = false
        task = Task {
            defer { busy = false }
            let work = Task.detached(priority: .userInitiated, operation: operation)
            do {
                let series = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                try Task.checkCancellation()
                guard session == state.session, state.currency == series.currency,
                      state.snapshot.accounts.contains(where: { $0.id == account.id }) else { return }
                failed = !state.updateRecords { $0.markets[account.id] = series }
            } catch { failed = !Task.isCancelled }
        }
    }
}
