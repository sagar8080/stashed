import SwiftUI
import FinanceCore
import FinanceIntelligence

/// How low each cash account may get before the next pay. Every figure comes from code: the
/// balance, the pay schedule, the bills due first and the range of a normal week's spending.
/// It's an estimate, so it shows as a range and says how it was worked out.
struct PaydayView: View {
    let state: AppState
    @State private var expanded: String?
    @State private var result: (query: Request, forecasts: [PaydayForecast])?

    private struct Request: Equatable, Sendable {
        let session: UInt64
        let revision: UInt64
        let currency: String
        let through: Date
        let excluded: Set<String>
    }

    private var request: Request {
        Request(session: state.session, revision: state.ledgerRevision, currency: state.currency,
                through: state.throughToday, excluded: state.reviewDecisions.notBills)
    }

    var body: some View {
        let query = request
        VStack(spacing: 0) {
            if let result, result.query == query, !result.forecasts.isEmpty {
                panel(result.forecasts)
            }
        }
        .task(id: query) {
            // Reuse the workspace's prepared schedules. Reading watchedLedger on a cache
            // miss would run every watch and problem check on the main actor.
            let calendar = Calendar.current
            guard state.isReady, !state.isLocked, query == request,
                  let watched = state.watched, watched.revision == query.revision,
                  watched.through == query.through else { return }
            let rows = state.snapshot, recurring = watched.recurring
            guard let forecasts = try? await state.screenReport(for: query, build: {
                let analytics = LedgerAnalytics(snapshot: rows, currency: query.currency, calendar: calendar)
                let bills = recurring.filter { !query.excluded.contains($0.id) }
                try Task.checkCancellation()
                return ForecastContext(analytics: analytics, bills: bills, through: query.through).paydayForecasts
            }), state.isReady, !state.isLocked, query == request else { return }
            result = (query, forecasts)
        }
    }

    private func panel(_ forecasts: [PaydayForecast]) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("Until payday",
                          detail: "An estimate from your balance, pay schedule, bills and a normal week’s spending. It updates as transactions arrive.")
            VStack(spacing: 0) {
                ForEach(forecasts) { forecast in
                    row(forecast)
                    if expanded == forecast.id { breakdown(forecast) }
                    Rule()
                }
            }
        }
        .padding(.vertical, Space.x5)
        .accessibilityIdentifier("overview-payday")
    }

    private func row(_ forecast: PaydayForecast) -> some View {
        let currency = currency(of: forecast)
        return Button { expanded = expanded == forecast.id ? nil : forecast.id } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.x4) {
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(accountName(forecast.accountID)).font(.role(.bodyStrong)).lineLimit(1)
                    Text("Balance through \(day(forecast.lowestDate)), before pay from \(forecast.pay.merchant) on \(day(forecast.pay.nextDate)).")
                        .font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(2)
                }
                Spacer(minLength: Space.x2)
                VStack(alignment: .trailing, spacing: Space.x1) {
                    Caption("Estimate")
                    Text(range(forecast.lowest, currency)).font(.role(.amount))
                        .foregroundStyle(forecast.lowest.lowerBound < 0 ? Color.loss : Color.text)
                }
                Image(systemName: expanded == forecast.id ? "chevron.up" : "chevron.down").font(.role(.caption))
                    .foregroundStyle(.textSecondary).accessibilityHidden(true)
            }
            .padding(.vertical, Space.x3).contentShape(Rectangle())
        }
        .buttonStyle(.row)
        .accessibilityHint("Shows how this estimate is worked out")
    }

    private func breakdown(_ forecast: PaydayForecast) -> some View {
        let currency = currency(of: forecast)
        let spending = forecast.dailySpending.lowerBound * Decimal(forecast.days)...forecast.dailySpending.upperBound * Decimal(forecast.days)
        return VStack(alignment: .leading, spacing: Space.x2) {
            if let from = forecast.estimatedFrom {
                line("Balance today, estimated from records ending \(day(from))", "~" + money(forecast.balance, currency, cents: true))
            } else {
                line("Balance on \(day(forecast.balanceDate))", money(forecast.balance, currency, cents: true))
            }
            line(forecast.bills.isEmpty ? "No payments due before payday" : "\(AppState.count(forecast.bills.count, "payment")) before payday",
                 forecast.bills.isEmpty ? "" : signedMoney(-forecast.billsTotal, currency, cents: true))
            ForEach(Array(forecast.bills.enumerated()), id: \.offset) { _, bill in
                let name = SpendingCategory.isSavingsTransfer(bill.payment.category) ? "To savings" : bill.payment.merchantName
                line("\(day(bill.date)), \(name)", money(bill.payment.amount, currency, cents: true), indent: true)
            }
            if forecast.debtPayments > 0 {
                line("Card and loan payments, from the last three", "~" + signedMoney(-forecast.debtPayments, currency, cents: true))
            }
            line("Spending, \(AppState.count(forecast.days, "day")) at \(range(forecast.dailySpending, currency)) a day", "less " + range(spending, currency))
            Rule()
            line("Lowest before pay", range(forecast.lowest, currency))
            let cadence = forecast.pay.monthDays.isEmpty ? "every \(forecast.pay.interval) days" :
                (forecast.pay.monthDays.count == 2 ? "twice a month" : "monthly")
            Text("Daily spending uses the last 13 weeks on this account, excluding bills and transfers. Expected pay is the smallest of the last \(forecast.pay.evidence.count) deposits, \(cadence).")
                .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let latest = forecast.pay.evidence.first {
                LedgerLink(title: "Open the pay transactions") { state.openLedger(transaction: latest) }
            }
        }
        .padding(.leading, Space.x4).padding(.bottom, Space.x4)
    }

    private func line(_ label: String, _ value: String, indent: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.role(indent ? .caption : .body)).foregroundStyle(indent ? Color.textSecondary : Color.text)
            Spacer(minLength: Space.x2)
            Text(value).font(.role(indent ? .caption : .amount)).foregroundStyle(indent ? Color.textSecondary : Color.text)
        }
        .padding(.leading, indent ? Space.x4 : 0)
    }

    private func range(_ values: ClosedRange<Decimal>, _ currency: String) -> String {
        // An estimate, so each end carries a tilde; "between" keeps a negative low end from reading as a dash.
        let low = money(CashForecaster.cents(values.lowerBound), currency), high = money(CashForecaster.cents(values.upperBound), currency)
        return low == high ? "~" + low : "between ~" + low + " and ~" + high
    }

    private func currency(of forecast: PaydayForecast) -> String {
        state.snapshot.accounts.first { $0.id == forecast.accountID }?.currency.uppercased() ?? state.currency
    }

    private func accountName(_ id: String) -> String {
        state.snapshot.accounts.first { $0.id == id }?.name ?? "Account"
    }

    private func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
}
