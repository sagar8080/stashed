import FinanceCore
import SwiftUI

private struct ExpectedCharge: Identifiable {
    let payment: RecurringPayment
    let date: Date
    var id: String { payment.id + "|" + String(date.timeIntervalSinceReferenceDate) }
}

struct RecurringView: View {
    let state: AppState
    @State private var monthOffset = 0
    @State private var selectedDay: Date?
    @State private var evidenceID: String?
    private let calendar = Calendar.current
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    var body: some View {
        let payments = state.analytics.recurring(asOf: state.periodEnd)
        VStack(alignment: .leading, spacing: 18) {
            if let first = payments.first, let anchor = calendar.dateInterval(of: .month, for: first.nextDate)?.start,
               let month = calendar.date(byAdding: .month, value: monthOffset, to: anchor),
               let interval = calendar.dateInterval(of: .month, for: month) {
                let charges = occurrences(payments, interval: interval)
                let estimated = charges.reduce(Decimal.zero) { $0 + $1.payment.amount }
                HStack(spacing: 14) {
                    FinanceFigure(label: "Expected in " + month.formatted(.dateTime.month(.wide)), amount: money(estimated, state.currency, cents: true))
                    FinanceFigure(label: "Expected payments", amount: String(charges.count))
                    FinanceFigure(label: "Detected schedules", amount: String(payments.count))
                }.padding(.vertical, 4)
                FeatureRule()
                paymentCalendar(month: month, charges: charges)
                agenda(charges)
            } else {
                EmptyMessage(symbol: "calendar.badge.clock", title: "No recurring payments detected",
                             detail: "A schedule appears after at least three similarly timed charges from the same merchant on one account.")
                LedgerLink(title: "View this month’s transactions") { state.openLedger(month: state.selectionDate) }
            }
        }.foregroundStyle(OverviewStyle.ink)
        .onChange(of: state.selectionDate) { reset() }
        .onChange(of: state.currency) { reset() }
        .onChange(of: state.isSample) { reset() }
    }

    private func reset() { monthOffset = 0; selectedDay = nil; evidenceID = nil }

    private func paymentCalendar(month: Date, charges: [ExpectedCharge]) -> some View {
        let byDay = Dictionary(grouping: charges) { calendar.startOfDay(for: $0.date) }
        let offset = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let dayCount = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Payment forecast").font(.system(size: 11, weight: .medium)).foregroundStyle(OverviewStyle.muted)
                    Text(month.formatted(.dateTime.month(.wide).year())).font(.system(size: 18, weight: .semibold))
                        .accessibilityIdentifier("recurring-calendar-month")
                }
                Spacer()
                Button { monthOffset -= 1; selectedDay = nil; evidenceID = nil } label: { Image(systemName: "chevron.left") }
                    .disabled(month <= (calendar.dateInterval(of: .month, for: state.periodEnd)?.start ?? month))
                    .accessibilityLabel("Previous forecast month").accessibilityIdentifier("recurring-previous")
                Button { monthOffset += 1; selectedDay = nil; evidenceID = nil } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Next forecast month").accessibilityIdentifier("recurring-next")
            }
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(0..<7, id: \.self) { pos in
                    Text(calendar.shortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + pos) % 7])
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(OverviewStyle.muted)
                        .padding(.leading, 8).frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
                }
                ForEach(0..<offset, id: \.self) { _ in
                    Color.clear.frame(height: 43).overlay(alignment: .top) { FeatureRule() }
                }
                ForEach(0..<dayCount, id: \.self) { index in
                    if let date = calendar.date(byAdding: .day, value: index, to: month) {
                        let dues = byDay[date] ?? []
                        let amount = dues.reduce(Decimal.zero) { $0 + $1.payment.amount }
                        let selected = selectedDay == date
                        Button { selectedDay = selected ? nil : date; evidenceID = nil } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(index + 1)).font(.system(size: 11, weight: dues.isEmpty ? .regular : .semibold)).monospacedDigit()
                                if !dues.isEmpty {
                                    Text(money(amount, state.currency, cents: true)).font(.system(size: 10, weight: .semibold)).monospacedDigit()
                                        .lineLimit(1).minimumScaleFactor(0.65)
                                }
                            }.foregroundStyle(selected || !dues.isEmpty ? OverviewStyle.accent : OverviewStyle.muted)
                             .padding(.top, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 43, maxHeight: 43, alignment: .topLeading)
                             .background(selected ? OverviewStyle.accent.opacity(0.08) : Color.clear)
                             .overlay(alignment: .top) { FeatureRule() }
                             .overlay(alignment: .topLeading) {
                                 if selected { Rectangle().fill(OverviewStyle.accent).frame(height: 2) }
                             }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                         .accessibilityIdentifier("recurring-day-" + String(index + 1))
                         .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
                         .accessibilityValue("\(dues.count) expected, \(money(amount, state.currency, cents: true))")
                         .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func agenda(_ charges: [ExpectedCharge]) -> some View {
        let filtered = selectedDay.map { selected in charges.filter { calendar.isDate($0.date, inSameDayAs: selected) } } ?? charges
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(selectedDay?.formatted(.dateTime.month(.wide).day()) ?? "Expected payments")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                if selectedDay != nil {
                    Button("Show month") { selectedDay = nil; evidenceID = nil }.buttonStyle(.plain)
                        .foregroundStyle(OverviewStyle.accent).accessibilityIdentifier("recurring-show-month")
                }
            }.padding(.bottom, 10)
            FeatureRule()
            if filtered.isEmpty {
                Text("No payments expected in this period.").font(.callout).foregroundStyle(OverviewStyle.muted).padding(.vertical, 9)
            }
            ForEach(filtered) { charge in
                chargeRow(charge)
                FeatureRule()
            }
        }
    }

    @ViewBuilder private func chargeRow(_ charge: ExpectedCharge) -> some View {
        let payment = charge.payment
        Button { evidenceID = evidenceID == charge.id ? nil : charge.id } label: {
            HStack(spacing: 10) {
                Text(charge.date.formatted(.dateTime.month(.abbreviated).day())).font(.system(size: 11, weight: .medium))
                    .monospacedDigit().foregroundStyle(OverviewStyle.muted).frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(payment.merchant).font(.system(size: 14, weight: .semibold))
                    Text("\(payment.frequency.rawValue.capitalized) · \(payment.category)").font(.caption).foregroundStyle(OverviewStyle.muted)
                }
                Spacer()
                Text(money(payment.amount, state.currency, cents: true)).fontWeight(.semibold).monospacedDigit()
                Image(systemName: evidenceID == charge.id ? "chevron.up" : "chevron.down").font(.caption)
            }.contentShape(Rectangle()).padding(.vertical, 9)
        }.buttonStyle(.plain).accessibilityIdentifier("recurring-charge-" + payment.merchant)
         .accessibilityHint("Shows the posted charges behind this estimate")
        if evidenceID == charge.id { evidence(payment) }
    }

    private func evidence(_ payment: RecurringPayment) -> some View {
        let name = payment.merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = state.snapshot.transactions.filter { row in
            row.accountID == payment.accountID && row.merchant.trimmingCharacters(in: .whitespacesAndNewlines).localizedCaseInsensitiveCompare(name) == .orderedSame &&
            row.date <= state.periodEnd && row.amount < 0 && !row.isPending && !SpendingCategory.isTransfer(row.category)
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        return VStack(alignment: .leading, spacing: 9) {
            OverviewCaption(title: "Recent posted charges")
            ForEach(rows.prefix(3)) { row in
                Button { state.openLedger(transaction: row) } label: {
                    HStack {
                        Text(row.date.formatted(date: .abbreviated, time: .omitted))
                        Spacer()
                        Text(money(row.amount, state.currency, cents: true)).monospacedDigit()
                        Image(systemName: "arrow.up.right").font(.system(size: 9))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).font(.callout).accessibilityIdentifier("recurring-evidence-" + row.id)
            }
            if let latest = rows.first {
                LedgerLink(title: "Open merchant ledger") {
                    state.openLedger(accountID: payment.accountID, merchant: payment.merchant, month: latest.date)
                }.accessibilityIdentifier("recurring-open-ledger")
            }
        }.padding(.leading, 10).padding(.vertical, 4)
         .overlay(alignment: .leading) { Rectangle().fill(OverviewStyle.rule).frame(width: 2) }
         .padding(.leading, 54).padding(.bottom, 12)
    }

    private func occurrences(_ payments: [RecurringPayment], interval: DateInterval) -> [ExpectedCharge] {
        var result: [ExpectedCharge] = []
        for payment in payments {
            var next = payment.nextDate
            while next < interval.end {
                if next >= interval.start { result.append(ExpectedCharge(payment: payment, date: next)) }
                guard let following = payment.following(next, calendar: calendar), following > next else { break }
                next = following
            }
        }
        return result.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }
}
