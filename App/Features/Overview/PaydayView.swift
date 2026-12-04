import SwiftUI
import FinanceCore
import FinanceIntelligence

/// How low each cash account may get before the next pay. Every figure comes from code: the
/// balance, the pay schedule, the bills due first and the range of a normal week's spending.
/// It's an estimate, so it shows as a range and says how it was worked out.
struct PaydayView: View {
    let state: AppState
    let forecasts: [PaydayForecast]
    @State private var expanded: String?

    var body: some View {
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
                    Text("Lowest on \(day(forecast.lowestDate)), the day before pay from \(forecast.pay.merchant) on \(day(forecast.pay.nextDate)).")
                        .font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(2)
                }
                Spacer(minLength: Space.x2)
                VStack(alignment: .trailing, spacing: Space.x1) {
                    Caption("About")
                    Text(range(forecast.lowest, currency)).font(.role(.amount))
                        .foregroundStyle(forecast.lowest.lowerBound < 0 ? Color.loss : Color.text)
                }
                Image(systemName: expanded == forecast.id ? "chevron.up" : "chevron.down").font(.role(.caption))
                    .foregroundStyle(.textSecondary).accessibilityHidden(true)
            }
            .padding(.vertical, Space.x3).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows how this estimate is worked out")
    }

    private func breakdown(_ forecast: PaydayForecast) -> some View {
        let currency = currency(of: forecast)
        let spending = forecast.dailySpending.lowerBound * Decimal(forecast.days)...forecast.dailySpending.upperBound * Decimal(forecast.days)
        return VStack(alignment: .leading, spacing: Space.x2) {
            line("Balance on \(day(forecast.balanceDate))", money(forecast.balance, currency, cents: true))
            line(forecast.bills.isEmpty ? "No bills due before payday" : "\(AppState.count(forecast.bills.count, "bill")) before payday",
                 forecast.bills.isEmpty ? "" : signedMoney(-forecast.billsTotal, currency, cents: true))
            ForEach(Array(forecast.bills.enumerated()), id: \.offset) { _, bill in
                line("\(day(bill.date)), \(bill.payment.merchantName)", money(bill.payment.amount, currency, cents: true), indent: true)
            }
            line("Spending, \(AppState.count(forecast.days, "day")) at \(range(forecast.dailySpending, currency)) a day", "−" + range(spending, currency))
            Rule()
            line("Lowest before pay", "About " + range(forecast.lowest, currency))
            Text("A normal day’s spending is taken from your last 13 weeks on this account, leaving out bills and transfers. Pay is the smallest of the last \(forecast.pay.evidence.count) payments, every \(forecast.pay.interval) days.")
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
        let low = money(values.lowerBound, currency), high = money(values.upperBound, currency)
        return low == high ? low : low + " to " + high
    }

    private func currency(of forecast: PaydayForecast) -> String {
        state.snapshot.accounts.first { $0.id == forecast.accountID }?.currency.uppercased() ?? state.currency
    }

    private func accountName(_ id: String) -> String {
        state.snapshot.accounts.first { $0.id == id }?.name ?? "Account"
    }

    private func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
}
