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
        let payments = state.recurring(asOf: state.periodEnd)
        VStack(alignment: .leading, spacing: 18) {
            if let first = payments.first, let anchor = calendar.dateInterval(of: .month, for: first.nextDate)?.start,
               let month = calendar.date(byAdding: .month, value: monthOffset, to: anchor),
               let interval = calendar.dateInterval(of: .month, for: month) {
                let charges = occurrences(payments, interval: interval)
                let estimated = charges.reduce(Decimal.zero) { $0 + $1.payment.amount }
                HStack(alignment: .bottom, spacing: Space.x10) {
                    Figure(label: "Expected in " + month.formatted(.dateTime.month(.wide)), value: money(estimated, state.currency))
                    Figure(label: "Expected payments", value: String(charges.count))
                    Figure(label: "Detected schedules", value: String(payments.count))
                    Spacer(minLength: 0)
                }.padding(.vertical, Space.x1)
                Rule()
                paymentCalendar(month: month, charges: charges)
                agenda(charges)
            } else {
                EmptyMessage(symbol: "calendar.badge.clock", title: "No recurring payments detected",
                             detail: "A schedule appears after at least three similarly timed charges from the same merchant on one account.")
                LedgerLink(title: "View this month’s transactions") { state.openLedger(month: state.selectionDate) }
            }
            let hidden = state.setAsideRecurringCount
            if hidden > 0 {
                HStack(spacing: Space.x2) {
                    Text("\(AppState.count(hidden, "schedule")) you set aside in Review \(hidden == 1 ? "is" : "are") hidden.")
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    Button("Show Again") { state.restoreSetAsideRecurring() }.buttonStyle(.plain).font(.role(.caption))
                        .foregroundStyle(Color.accent).accessibilityIdentifier("recurring-restore")
                }
            }
        }.foregroundStyle(Color.text)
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
                    Text("Payment forecast").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    Text(month.formatted(.dateTime.month(.wide).year())).font(.role(.heading))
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
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        .padding(.leading, 8).frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
                }
                ForEach(0..<offset, id: \.self) { _ in
                    Color.clear.frame(height: 43).overlay(alignment: .top) { Rule() }
                }
                ForEach(0..<dayCount, id: \.self) { index in
                    if let date = calendar.date(byAdding: .day, value: index, to: month) {
                        let dues = byDay[date] ?? []
                        let amount = dues.reduce(Decimal.zero) { $0 + $1.payment.amount }
                        let selected = selectedDay == date
                        Button { selectedDay = selected ? nil : date; evidenceID = nil } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(index + 1)).font(.role(.caption)).fontWeight(dues.isEmpty ? .regular : .semibold).monospacedDigit()
                                if !dues.isEmpty {
                                    Text(money(amount, state.currency, cents: true)).font(.role(.caption)).monospacedDigit()
                                        .lineLimit(1).minimumScaleFactor(0.65)
                                }
                            }.foregroundStyle(selected || !dues.isEmpty ? Color.accent : Color.textSecondary)
                             .padding(.top, 5).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 43, maxHeight: 43, alignment: .topLeading)
                             .background(selected ? Color.accent.opacity(0.08) : Color.clear)
                             .overlay(alignment: .top) { Rule() }
                             .overlay(alignment: .topLeading) {
                                 if selected { Rectangle().fill(Color.accent).frame(height: 2) }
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
                    .font(.role(.heading))
                Spacer()
                if selectedDay != nil {
                    Button("Show month") { selectedDay = nil; evidenceID = nil }.buttonStyle(.plain)
                        .foregroundStyle(Color.accent).accessibilityIdentifier("recurring-show-month")
                }
            }.padding(.bottom, 10)
            Rule()
            if filtered.isEmpty {
                Text("No payments expected in this period.").font(.role(.body)).foregroundStyle(Color.textSecondary).padding(.vertical, 9)
            }
            ForEach(filtered) { charge in
                chargeRow(charge)
                Rule()
            }
        }
    }

    @ViewBuilder private func chargeRow(_ charge: ExpectedCharge) -> some View {
        let payment = charge.payment
        Button { evidenceID = evidenceID == charge.id ? nil : charge.id } label: {
            HStack(spacing: 10) {
                Text(charge.date.formatted(.dateTime.month(.abbreviated).day())).font(.role(.caption))
                    .monospacedDigit().foregroundStyle(Color.textSecondary).frame(width: 44, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(payment.merchantName).font(.role(.bodyStrong))
                    Text("\(payment.frequency.rawValue.capitalized), \(payment.category)").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                Text(money(payment.amount, state.currency, cents: true)).fontWeight(.semibold).monospacedDigit()
                Image(systemName: evidenceID == charge.id ? "chevron.up" : "chevron.down").font(.role(.caption))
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
            Caption("Recent posted charges")
            ForEach(rows.prefix(3)) { row in
                Button { state.openLedger(transaction: row) } label: {
                    HStack {
                        Text(row.date.formatted(date: .abbreviated, time: .omitted))
                        Spacer()
                        Text(money(row.amount, state.currency, cents: true)).monospacedDigit()
                        RowDisclosure()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).font(.role(.body)).accessibilityIdentifier("recurring-evidence-" + row.id)
            }
            if let latest = rows.first {
                LedgerLink(title: "Open merchant ledger") {
                    state.openLedger(accountID: payment.accountID, merchant: payment.merchant, month: latest.date)
                }.accessibilityIdentifier("recurring-open-ledger")
            }
        }.padding(.leading, 10).padding(.vertical, 4)
         .overlay(alignment: .leading) { Rectangle().fill(Color.rule).frame(width: 2) }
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
