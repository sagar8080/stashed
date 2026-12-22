import Charts
import FinanceCore
import FinanceIntelligence
import SwiftUI

private struct SubscriptionInput: Equatable, Sendable {
    let payments: [RecurringPayment]
    let book: SubscriptionBook
}

/// What subscriptions cost over a year, which ones rose, and whether a cancelled one still charges.
/// When each is due belongs to Recurring.
struct SubscriptionsView: View {
    let state: AppState
    @State var opened: String?
    @State private var showsBills = false

    var body: some View {
        if state.reviewIsPrepared {
            let input = SubscriptionInput(payments: state.recurring(asOf: state.throughToday), book: state.subscriptions)
            MonthlyReport(state: state, input: input, currentMonth: true, keepsWhileUpdating: true) { analytics, _, through, input -> SubscriptionReport in
                let currency = analytics.currency
                return SubscriptionReport(payments: input.payments, cancelled: input.book.cancelled.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame },
                                          kinds: input.book.kinds, rows: analytics.snapshot.transactions, through: through, calendar: analytics.calendar)
            } content: { report in
                VStack(alignment: .leading, spacing: PS.gap) {
                    if report.subscriptions.isEmpty {
                        EmptyMessage(symbol: "play.square.stack", title: "No subscriptions found",
                                     detail: "Stashed looks for the same merchant charging one account at a steady pace.").reportSurface()
                    } else {
                        totals(report).leadSurface()
                        list(report).reportSurface()
                    }
                    if !report.cancelled.isEmpty { cancelled(report).reportSurface() }
                    if !report.bills.isEmpty { bills(report).reportSurface() }
                }
            }
            .onChange(of: state.currency) { opened = nil }
        } else {
            ProgressView("Checking recurring payments").frame(maxWidth: .infinity).padding(Space.x6)
        }
    }

    private func amount(_ value: Decimal) -> String { money(value, state.currency, cents: true) }
    private func day(_ date: Date) -> String {
        date.formatted(Calendar.current.isDate(date, equalTo: state.reference, toGranularity: .year) ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    // MARK: What it adds up to

    private func totals(_ report: SubscriptionReport) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: Space.x10) { figures(report); MonthlyCharges(report: report, state: state).frame(minWidth: 320) }
            VStack(alignment: .leading, spacing: Space.x6) { figures(report); MonthlyCharges(report: report, state: state) }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("subscription-totals")
    }

    private func figures(_ report: SubscriptionReport) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Figure(label: "Subscriptions for a year", value: "~" + amount(report.yearly), lead: true, identifier: "subscription-year")
            HStack(alignment: .top, spacing: Space.x8) {
                Figure(label: "A month", value: "~" + amount(report.yearly / 12))
                Figure(label: "Subscriptions", value: String(report.subscriptions.count))
                if report.risen > 0 { Figure(label: "Added by price rises", value: "~" + amount(report.risen) + " a year", identifier: "subscription-risen") }
            }
        }.fixedSize()
    }

    // MARK: Each one

    private func list(_ report: SubscriptionReport) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("What you pay for", info: "Each price is the latest posted charge, repeated for a year. The bars are the charges themselves.")
            VStack(spacing: 0) {
                Rule()
                ForEach(report.subscriptions) { item in
                    row(item)
                    if opened == item.id { detail(item) }
                    Rule()
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("subscription-list")
    }

    private func row(_ item: Subscription) -> some View {
        let payment = item.payment
        return Button { opened = opened == item.id ? nil : item.id } label: {
            HStack(spacing: Space.x3) {
                MerchantMark(name: payment.merchantName, category: payment.category)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(payment.merchantName).font(.role(.bodyStrong))
                    HStack(spacing: Space.x2) {
                        Caption(amount(payment.amount) + " " + payment.frequency.phrase)
                        if let rise = item.rise { Text("Up \(amount(rise.to - rise.from)) on \(day(rise.on))").font(.role(.caption)).foregroundStyle(Color.loss) }
                    }
                }
                Spacer(minLength: Space.x3)
                MiniBars(values: item.charges.suffix(12).map(\.amount), tint: .category(payment.category)).frame(width: 120, height: 26)
                Text("~" + amount(item.yearly)).font(.role(.amountStrong)).frame(minWidth: 104, alignment: .trailing)
                Image(systemName: opened == item.id ? "chevron.up" : "chevron.down").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }.padding(.vertical, Space.x3).contentShape(Rectangle())
        }
        .buttonStyle(.row).accessibilityElement(children: .combine)
        .accessibilityLabel("\(payment.merchantName), \(amount(payment.amount)) \(payment.frequency.phrase), about \(amount(item.yearly)) a year"
                            + (item.rise.map { ", up \(amount($0.to - $0.from)) on \(day($0.on))" } ?? ""))
        .accessibilityHint("Shows its price history").accessibilityIdentifier("subscription-" + payment.merchant)
    }

    private func detail(_ item: Subscription) -> some View {
        let year = Calendar.current.date(byAdding: .year, value: -1, to: state.throughToday) ?? state.throughToday
        let recent = item.charges.filter { $0.date > year }
        return VStack(alignment: .leading, spacing: Space.x4) {
            PriceHistory(item: item, currency: state.currency)
            HStack(spacing: Space.x3) {
                Button {
                    state.openLedger(selection: LedgerSelection(label: item.payment.merchantName + ", last 12 months", rows: recent), allTime: true)
                } label: {
                    HStack(spacing: Space.x1) {
                        Text("\(amount(recent.reduce(0) { $0 - $1.amount })) charged in the last 12 months").font(.role(.body)); RowDisclosure()
                    }.contentShape(Rectangle())
                }.buttonStyle(.row).accessibilityIdentifier("subscription-charges")
                Spacer(minLength: Space.x3)
                Button("It’s a bill") { opened = nil; state.setSubscription(item.id, to: false) }.accessibilityIdentifier("subscription-is-bill")
                Button("I cancelled this") { opened = nil; state.announce(state.markCancelled(item.payment)) }.accessibilityIdentifier("subscription-cancelled")
                InfoSign("Cancel with \(item.payment.merchantName) first. Stashed can’t cancel anything for you. It watches this account and tells you if a later charge posts.", about: "cancelling")
            }.controlSize(.small)
        }.padding(.leading, Space.x12).padding(.bottom, Space.x5)
    }

    // MARK: Cancelled

    private func cancelled(_ report: SubscriptionReport) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Cancelled", info: "You told Stashed you cancelled these. A later charge from the same merchant on the same account shows here and in Review.")
            VStack(spacing: 0) {
                Rule()
                ForEach(report.cancelled) { item in
                    let plan = item.subscription
                    HStack(spacing: Space.x3) {
                        MerchantMark(name: plan.merchantName, category: plan.category)
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(plan.merchantName).font(.role(.bodyStrong))
                            Caption("Cancelled \(day(plan.on)), was ~\(amount(plan.amount * plan.perYear)) a year")
                        }
                        Spacer(minLength: Space.x3)
                        if let charge = item.later.first {
                            StatusLabel("Charged \(amount(-charge.amount)) on \(day(charge.date))", .attention)
                            Button("Show") { state.openLedger(selection: LedgerSelection(label: plan.merchantName + " after cancelling", rows: item.later), allTime: true) }
                                .accessibilityIdentifier("subscription-later")
                        } else if item.hasNewerRecords { StatusLabel("No charge since", .positive) } else { Caption("No newer records yet") }
                        Button("I still have it") { state.restoreSubscription(plan.id) }.accessibilityIdentifier("subscription-restore")
                    }.controlSize(.small).padding(.vertical, Space.x3).accessibilityElement(children: .contain)
                    Rule()
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("subscription-cancelled-list")
    }

    // MARK: Bills

    private func bills(_ report: SubscriptionReport) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Button { showsBills.toggle() } label: {
                HStack {
                    Text("\(AppState.count(report.bills.count, "recurring charge")) counted as \(report.bills.count == 1 ? "a bill" : "bills")").font(.role(.bodyStrong))
                    Spacer()
                    Image(systemName: showsBills ? "chevron.up" : "chevron.down").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.row).accessibilityIdentifier("subscription-bills")
            if showsBills {
                VStack(spacing: 0) {
                    ForEach(report.bills) { payment in
                        Rule()
                        HStack(spacing: Space.x3) {
                            MerchantMark(name: payment.merchantName, category: payment.category, size: 24, showsCategory: false)
                            Text(payment.merchantName)
                            Caption(payment.category)
                            Spacer(minLength: Space.x3)
                            Button("It’s a subscription") { state.setSubscription(payment.id, to: true) }.controlSize(.small)
                                .accessibilityLabel(payment.merchantName + " is a subscription").accessibilityIdentifier("subscription-add-" + payment.merchant)
                        }.padding(.vertical, Space.x2)
                    }
                }
            }
        }
    }
}

private extension PaymentFrequency {
    var phrase: String {
        switch self {
        case .weekly: "a week"
        case .fortnightly: "every two weeks"
        case .semimonthly: "twice a month"
        case .monthly: "a month"
        case .quarterly: "a quarter"
        case .annually: "a year"
        }
    }
}

/// What today's subscriptions charged in each of the last 12 months.
private struct MonthlyCharges: View {
    let report: SubscriptionReport
    let state: AppState

    private var months: [(month: Date, amount: Decimal)] {
        let calendar = Calendar.current
        guard let current = calendar.dateInterval(of: .month, for: state.throughToday)?.start else { return [] }
        let byMonth = Dictionary(grouping: report.subscriptions.flatMap(\.charges)) { calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
        let first = byMonth.keys.min() ?? current
        return (0..<12).reversed().compactMap { calendar.date(byAdding: .month, value: -$0, to: current) }.filter { $0 >= first }
            .map { ($0, (byMonth[$0] ?? []).reduce(0) { $0 - $1.amount }) }
    }

    private func title(_ month: Date) -> String {
        month.formatted(.dateTime.month(.wide).year()) + (month == months.last?.month ? " so far" : "")
    }

    var body: some View {
        let months = months
        VStack(alignment: .leading, spacing: Space.x2) {
            Caption("Charged each month")
            Chart(months, id: \.month) { item in
                BarMark(x: .value("Month", item.month, unit: .month), y: .value("Charged", amountValue(item.amount)), width: .ratio(0.6))
                    .foregroundStyle(PS.bright.opacity(item.month == months.last?.month ? 0.55 : 0.9)).cornerRadius(Radius.inner)
                    .accessibilityLabel(title(item.month)).accessibilityValue(money(item.amount, state.currency, cents: true))
            }
            .chartYAxis(.hidden)
            .chartXAxis { AxisMarks(values: .stride(by: .month, count: max(1, months.count / 6))) { AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true).foregroundStyle(PS.bright.opacity(0.7)) } }
            .chartReadout(months.map { item in
                ChartStop(x: item.month, title: title(item.month),
                          lines: [.init(name: "Charged", value: money(item.amount, state.currency, cents: true), color: PS.bright)])
            })
            .frame(height: 120).growsIn(from: .bottom)
            .accessibilityLabel("Subscription charges each month")
        }
    }
}

/// Every charge at its real price and date.
private struct PriceHistory: View {
    let item: Subscription
    let currency: String

    var body: some View {
        let charges = Array(item.charges.suffix(24)), tint = Color.category(item.payment.category)
        Chart {
            ForEach(charges) { row in
                LineMark(x: .value("Date", row.date), y: .value("Price", amountValue(-row.amount))).interpolationMethod(.stepEnd).foregroundStyle(tint).accessibilityHidden(true)
                PointMark(x: .value("Date", row.date), y: .value("Price", amountValue(-row.amount))).symbolSize(26).foregroundStyle(tint)
                    .accessibilityLabel(row.date.formatted(date: .abbreviated, time: .omitted)).accessibilityValue(money(-row.amount, currency, cents: true))
            }
            if let rise = item.rise, let first = charges.first, rise.on >= first.date {
                RuleMark(x: .value("Rise", rise.on)).foregroundStyle(Color.loss.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])).accessibilityHidden(true)
            }
        }
        .chartYScale(domain: 0...(charges.map { amountValue(-$0.amount) }.max() ?? 1) * 1.2)
        .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
            AxisGridLine().foregroundStyle(Color.rule)
            AxisValueLabel { if let number = value.as(Double.self) { Text(money(Decimal(number), currency)) } }
        } }
        .chartReadout(charges.map { row in
            ChartStop(x: row.date, title: row.date.formatted(date: .abbreviated, time: .omitted),
                      lines: [.init(name: "Charged", value: money(-row.amount, currency, cents: true), color: tint, y: amountValue(-row.amount))])
        })
        .frame(height: 130).wipesIn()
        .accessibilityLabel("Price history for " + item.payment.merchantName)
    }
}
