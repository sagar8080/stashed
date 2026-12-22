import Charts
import FinanceCore
import FinanceIntelligence
import SwiftUI

struct MoneySignals: Sendable {
    let windows: [SpendingWindow]
    let liquid: Decimal
    /// The oldest checking or savings balance used, when every one is recent enough.
    let cashAsOf: Date?
    var currentCash: Bool { cashAsOf != nil }
    let missed: Decimal
    let purchases: [LedgerTransaction]
    let unusual: Set<Date>
    let unusualWithHousing: Set<Date>
    let history: [SpendingPoint]
    let steps: [WorthStep]
    var comparison: (before: SpendingWindow, now: SpendingWindow)? {
        guard history.count > 90, let now = history.last?.window(90), now.spansWindow,
              let before = history[history.count - 91].window(90), before.spansWindow else { return nil }
        return (before, now)
    }
    let shortfalls: [(String, Date)]
    var runway: Decimal? {
        guard currentCash, let daily = windows.first(where: { $0.id == 90 })?.daily, daily > 0 else { return nil }
        return max(0, liquid) / (daily * 30)
    }
    init(analytics: LedgerAnalytics, through end: Date, accounts: [FinancialAccount],
         programs: [CardPreference], forecasts: [CashForecast], feeds: [StatementInterval], evidence: [SpendingPoint]? = nil) {
        let calendar = analytics.calendar
        history = evidence ?? analytics.spendingHistory(through: end, feeds: feeds)
        windows = history.last?.windows ?? []
        steps = analytics.worthMovement(through: end)
        let cash = accounts.filter { [.checking,.savings].contains($0.kind) }
        liquid = cash.reduce(0) { $0 + $1.balance }
        cashAsOf = Self.cashDate(analytics: analytics, accounts: accounts, end: end)
        shortfalls = forecasts.compactMap { forecast in
            guard let date = forecast.shortfallDate,
                  let account = accounts.first(where: { $0.id == forecast.accountID }) else { return nil }
            return (account.name, date)
        }.sorted { $0.1 < $1.1 }
        let start = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: end)) ?? end
        let recent = analytics.recordedExpenses(from: start, through: end)
        let grouped = Dictionary(grouping: programs.compactMap { program in program.accountID.map { ($0,program.rule(analytics.placements)) } }, by: { $0.0 })
        let linked = grouped.compactMapValues { $0.count == 1 ? $0.first?.1 : nil }
        let cards = programs.map { $0.rule(analytics.placements) }
        // Limits can run by quarter or year, so read back to where they began.
        let first = PurchaseOptimizer.historyStart(for: start, cards: cards, calendar: calendar)
        let result = PurchaseOptimizer.comparison(rows: analytics.recordedExpenses(from: first, through: end),
            linked: linked, cards: cards, from: start, through: end, calendar: calendar,
            digits: CurrencyPrecision.digits(analytics.currency))
        missed = result.0
        purchases = result.1
        unusualWithHousing = Self.outliers(recent.filter { $0.amount < 0 }, calendar)
        unusual = Self.outliers(recent.filter { $0.amount < 0 && !CategoryStyle.isHousing($0.category) }, calendar)
    }

    /// The date of the oldest cash balance. Nil when an account has none or one is over 31 days old,
    /// long enough for a monthly statement.
    static func cashDate(analytics: LedgerAnalytics, accounts: [FinancialAccount], end: Date) -> Date? {
        let cash = analytics.snapshot.accounts.filter {
            $0.currency.uppercased() == analytics.currency && [.checking,.savings].contains($0.kind)
        }
        let reports = accounts.filter { [.checking,.savings].contains($0.kind) }
        guard !cash.isEmpty, cash.count == reports.count, let oldest = reports.map(\.asOf).min(),
              let limit = analytics.calendar.date(byAdding: .day, value: -31, to: analytics.calendar.startOfDay(for: end)),
              oldest >= limit else { return nil }
        return oldest
    }

    static func outliers(_ rows: [LedgerTransaction], _ calendar: Calendar) -> Set<Date> {
        let days = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.date) }
            .mapValues { $0.reduce(Decimal.zero) { $0 - $1.amount } }
        let values = days.values.filter { $0 > 0 }.sorted()
        if values.count >= 12 {
            let lower = values[values.count / 4], upper = values[values.count * 3 / 4]
            let threshold = upper + (upper - lower) * 1.5
            return Set(days.filter { $0.value > threshold }.keys)
        } else { return [] }
    }
}

extension PulseContent {
    var safety: some View {
        let signals = report.signals
        let cash = signals.liquid
        return VStack(alignment: .leading, spacing: Space.x4) {
            PulseHeading("How far could my cash go?", info: "All cash at the last 90 days’ spending rate, with no new income. The last figure also reserves your buffers. A dash means there isn’t enough recorded spending.") { show(.charts, 2) }
            HStack {
                VStack(alignment: .leading) {
                    PulseNote("Checking and savings")
                    PulseFigure(value(cash), PS.amount)
                }.pulseTile()
                VStack(alignment: .leading) {
                    PulseNote("Without new income")
                    PulseFigure(signals.runway.map { "~" + $0.formatted(.number.precision(.fractionLength(1))) + " months" } ?? "—", PS.amount)
                }.pulseTile()
                VStack(alignment: .leading) {
                    PulseNote("Left after 180 days")
                    let reserved = report.accounts.filter { [.checking,.savings].contains($0.kind) }.reduce(Decimal.zero) {
                        $0 + report.query.records.cushion(for: $1.id)
                    }
                    let daily = signals.windows.first(where: { $0.id == 90 })?.daily
                    PulseFigure(daily.flatMap { signals.currentCash && $0 > 0 ? "~" + value(cash - reserved - $0 * 180) : nil } ?? "—", PS.amount)
                }.pulseTile()
            }
            PulseNote(signals.cashAsOf.map { "Estimate. Oldest balance " + $0.formatted(date: .abbreviated, time: .omitted) }
                      ?? "Runway needs a balance from the last 31 days for every checking and savings account.")
            ForEach(Array(signals.shortfalls.enumerated()), id: \.offset) { _, pair in
                Label("\(pair.0) could fall below its buffer on \(pair.1.formatted(date: .abbreviated, time: .omitted)).", systemImage: "calendar.badge.exclamationmark")
                    .foregroundStyle(PS.loss)
            }
            PulseHeading("Card rewards", info: "Replays your purchases with your cards’ limits and dates. Refunds reverse the best eligible rate without restoring the limit. Fees and perks are excluded.") { show(.cards) }
            if signals.missed > 0 {
                Button("Explore \(value(signals.missed)) in potential extra rewards") {
                    rows(signals.purchases, "Card comparison over 90 days")
                }.buttonStyle(PulseAction())
            } else {
                Button("Compare card rewards") { show(.cards) }.buttonStyle(PulseAction())
            }
            let bills = report.query.bills.filter { $0.currency.uppercased() == cur }.sorted { $0.monthlyCost > $1.monthlyCost }
            if !bills.isEmpty {
                PulseHeading("Recurring costs to review") { show(.recurring) }
                let subscriptions = bills.filter { BillIncreaseRule.reviewable($0) && SpendingCategory.key($0.category) == "subscriptions" }
                let groups = Dictionary(grouping: subscriptions, by: \.merchantKey)
                let highlights = bills.filter { bill in
                    BillIncreaseRule.increased(bill) || Set((groups[bill.merchantKey] ?? []).map(\.accountID)).count > 1
                }
                ForEach(highlights) { bill in
                    let increase = BillIncreaseRule.increased(bill)
                    let caption = increase ? "Last charge rose from " + value(bill.previousAmount) + " to " + value(bill.amount) : "Recurring on multiple accounts. Check whether both are needed."
                    Button {
                        show(.recurring)
                    } label: {
                        HStack {
                            Text(bill.merchantName).font(PS.strong)
                            PulseNote(caption)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                    }.buttonStyle(.pressable)
                }
                ForEach(bills.filter { !highlights.contains($0) }.prefix(3)) { bill in
                    HStack { Text(bill.merchantName); Spacer(); Text("~" + value(bill.monthlyCost) + " / month").font(PS.strong) }
                }
            }
        }.reportSurface()
    }

    var horizons: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            PulseHeading("Daily spending over time", info: "Refunds reduce spending. Gaps mean some account days are missing or unresolved. Bank history can change after sync.")
            HStack {
                ForEach(report.signals.windows) { window in
                    VStack(alignment: .leading, spacing: Space.x2) {
                        PulseNote("Last \(window.id) days")
                        PulseFigure(window.daily.map(value) ?? "—", PS.amount)
                        PulseNote("\(window.coveredDays) of \(window.id) days covered")
                    }.pulseTile()
                }
            }
            RollingSpending(history: report.signals.history, currency: cur)
            if let pair = report.signals.comparison {
                PulseHeading("Is spending outpacing income?", info: "Change from the previous 90 days.")
                let income = pair.now.income - pair.before.income
                let spending = pair.now.spending - pair.before.spending
                HStack {
                    ForEach(["Income", "Spending", "Amount saved"], id: \.self) { name in
                        let delta = name == "Income" ? income : name == "Spending" ? spending : income - spending
                        VStack(alignment: .leading) {
                            PulseNote(name)
                            PulseFigure((delta > 0 ? "+" : "") + value(delta), PS.amount)
                        }.pulseTile()
                    }
                }
                PulseNote((income < spending ? "Spending grew faster or fell more slowly than income." : "Savings held steady or increased."))
            }
            let months = Array(report.history.dropLast().suffix(12))
            if months.filter(\.hasCashActivity).count > 1 {
                PulseHeading("Spending and savings", info: "Bars show net expenses. Dots show income left after expenses. Only recorded activity in past months is included.")
                Chart(months) { month in
                    if let spending = month.spending, let saved = month.netCashFlow {
                        BarMark(x: .value("Month", month.date, unit: .month), y: .value("Spent", amountValue(spending)))
                            .foregroundStyle(PS.accent.opacity(0.5))
                            .accessibilityLabel("Spent, " + month.date.formatted(.dateTime.month(.wide).year())).accessibilityValue(money(spending, cur, cents: true))
                        PointMark(x: .value("Month", month.date, unit: .month), y: .value("Saved", amountValue(saved)))
                            .foregroundStyle(saved < 0 ? PS.loss : PS.gain)
                            .accessibilityLabel("Left, " + month.date.formatted(.dateTime.month(.wide).year())).accessibilityValue(money(saved, cur, cents: true))
                    }
                }.chartPlotStyle { $0.risesIn(columns: months.count) }
                    .chartReadout(months.compactMap { month -> ChartStop<Date>? in
                        guard let spending = month.spending, let saved = month.netCashFlow else { return nil }
                        // Bars span their month, so the readout sits at the middle of it.
                        return ChartStop(x: Calendar.current.date(byAdding: .day, value: 14, to: month.date) ?? month.date, title: month.date.formatted(.dateTime.month(.wide).year()), lines: [
                            .init(name: "Spent", value: money(spending, cur, cents: true), color: PS.accent),
                            .init(name: "Left", value: money(saved, cur, cents: true), color: saved < 0 ? PS.loss : PS.gain, y: amountValue(saved))])
                    })
                    .frame(height: 180)
            }
        }.reportSurface()
    }

    @ViewBuilder var worthBridge: some View {
        if report.signals.steps.isEmpty {
            VStack(alignment: .leading) {
                PulseHeading("Net worth movement") { show(.accounts) }
                PulseNote("Compare once each account has a balance in this month and the previous one.")
            }.reportSurface()
        } else {
            WorthBridge(steps: report.signals.steps, currency: cur) { step in
                if step.entries.isEmpty { show(.accounts) } else { rows(step.entries, step.id) }
            }
        }
    }
}

private struct WorthBridge: View {
    let steps: [WorthStep]
    let currency: String
    let open: (WorthStep) -> Void
    @State private var focus: String?
    var body: some View {
        let selected = steps.first(where: { $0.id == focus }) ?? steps[steps.count - 1]
        let levels = steps.dropLast().reduce(into: [Decimal.zero]) { $0.append(($0.last ?? 0) + $1.amount) } + [Decimal.zero]
        VStack(alignment: .leading, spacing: Space.x3) {
            PulseHeading("What changed in net worth?", info: "Each account uses its own two report dates. Unreconciled amounts are differences between reported changes and visible entries.")
            Chart(steps.indices, id: \.self) { i in
                BarMark(x: .value("Step", steps[i].id), yStart: .value("From", amountValue(levels[i])),
                        yEnd: .value("To", amountValue(levels[i + 1])))
                    .foregroundStyle(i == 0 || i == steps.count - 1 ? PS.accent : steps[i].amount < 0 ? PS.peach : PS.sea)
                    .opacity(focus == nil || focus == steps[i].id ? 1 : 0.55)
                    .accessibilityValue(money(steps[i].amount, currency, cents: true))
            }.chartXSelection(value: $focus).chartPlotStyle { $0.risesIn(columns: steps.count) }.motion(.state, value: focus).frame(height: 220)
            HStack {
                Picker("Change", selection: Binding(get: { selected.id }, set: { focus = $0 })) {
                    ForEach(steps) { Text($0.id).tag($0.id) }
                }.frame(maxWidth: 300)
                Text(money(selected.amount, currency, cents: true)).font(PS.strong)
                Spacer()
                Button(selected.entries.isEmpty ? "View balances" : "View transactions") { open(selected) }.buttonStyle(PulseAction())
            }
        }.reportSurface()
    }
}

private struct RollingSpending: View {
    let history: [SpendingPoint]
    let currency: String
    @State private var date: Date?
    var body: some View {
        let day = date.flatMap { date in history.min { abs($0.id.timeIntervalSince(date)) < abs($1.id.timeIntervalSince(date)) } } ?? history.last
        VStack(alignment: .leading, spacing: Space.x2) {
            Chart {
                ForEach([30,90,365], id: \.self) { length in
                    ForEach(series(length), id: \.id) { dot in
                        LineMark(x: .value("Date", dot.id), y: .value("Daily average", dot.value),
                                 series: .value("Window", dot.segment))
                            .foregroundStyle(color(length))
                    }
                }
                if let day {
                    RuleMark(x: .value("Day", day.id)).foregroundStyle(PS.secondary.opacity(0.4))
                }
            }.chartXSelection(value: $date).chartPlotStyle { $0.wipesIn() }.frame(height: 200)
            if let day {
                HStack(spacing: Space.x4) {
                    Text(day.id.formatted(date: .abbreviated, time: .omitted))
                    ForEach(day.windows) { window in
                        Label("\(window.id)d  " + (window.daily.map { money($0, currency, cents: true) } ?? "—"), systemImage: "circle.fill")
                            .foregroundStyle(color(window.id))
                    }
                }.font(PS.small)
            }
        }
    }
    func color(_ length: Int) -> Color { length == 30 ? PS.accent : length == 90 ? PS.sea : PS.peach }
    struct Dot { let id: Date; let segment: String; let value: Double }
    func series(_ length: Int) -> [Dot] {
        var group = 0
        return history.compactMap { point in
            guard let daily = point.window(length)?.daily else { group += 1; return nil }
            return Dot(id: point.id, segment: "\(length)-\(group)", value: amountValue(daily))
        }
    }
}
