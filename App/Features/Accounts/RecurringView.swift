import FinanceCore
import SwiftUI

private struct ExpectedCharge: Identifiable {
    let payment: RecurringPayment
    let date: Date
    var id: String { payment.id + "|" + String(date.timeIntervalSinceReferenceDate) }
}

struct RecurringView: View {
    let state: AppState
    @State private var selectedMonth: Date?
    @State private var selectedDay: Date?
    @State private var evidenceID: String?
    private let calendar = Calendar.current
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    var body: some View {
        Group {
            if state.reviewIsPrepared { schedule }
            else { ProgressView("Checking recurring payments").frame(maxWidth: .infinity).padding(Space.x6) }
        }
        .onChange(of: state.currency) { reset() }
        .onChange(of: state.isSample) { reset() }
    }

    @ViewBuilder private var schedule: some View {
        let payments = state.recurring(asOf: state.throughToday)
        let current = calendar.dateInterval(of: .month, for: state.reference)?.start ?? state.reference
        let anchor = selectedMonth ?? payments.map(\.nextDate).min() ?? current
        let month = calendar.dateInterval(of: .month, for: max(current, anchor))?.start ?? current
        VStack(alignment: .leading, spacing: Space.x5) {
            ScreenHeader(Destination.recurring.rawValue, subtitle: Destination.recurring.subtitle) {
                if !payments.isEmpty {
                    let months = (0...12).reversed().compactMap { calendar.date(byAdding: .month, value: $0, to: current) }
                    PeriodControl(month: Binding(get: { month }, set: { selectedMonth = $0 }), months: months, latest: months.first ?? current)
                }
            }
            VStack(alignment: .leading, spacing: PS.gap) {
                if !payments.isEmpty, let interval = calendar.dateInterval(of: .month, for: month) {
                    let charges = occurrences(payments, interval: interval)
                    let estimated = charges.reduce(Decimal.zero) { $0 + $1.payment.amount }
                    HStack(alignment: .bottom, spacing: Space.x10) {
                        // In the month under way only what is still to come is counted; what was already charged is in the ledger.
                        Figure(label: (month == current ? "Still expected in " : "Expected in ") + month.formatted(.dateTime.month(.wide)),
                               value: "~" + money(estimated, state.currency))
                        Figure(label: month == current ? "Payments to come" : "Expected payments", value: String(charges.count))
                        Figure(label: "Detected schedules", value: String(payments.count))
                        Spacer(minLength: 0)
                    }.padding(.vertical, Space.x1)
                    commitments(charges, total: estimated)
                    if month == current { renewals }
                    Rule()
                    paymentCalendar(month: month, charges: charges)
                    agenda(charges)
                } else {
                    EmptyMessage(symbol: "calendar.badge.clock", title: "No recurring payments detected",
                                 detail: "Stashed looks for charges from the same merchant on one account that repeat on a consistent schedule.")
                    LedgerLink(title: "View this month’s transactions") { state.openLedger(month: state.reference) }
                }
                let hidden = state.setAsideRecurringCount
                if hidden > 0 {
                    HStack(spacing: Space.x2) {
                        Text("\(AppState.count(hidden, "schedule")) you set aside in Review \(hidden == 1 ? "is" : "are") hidden.")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        Button("Show Again") { state.restoreSetAsideRecurring() }.buttonStyle(.pressable).font(.role(.caption))
                            .foregroundStyle(Color.accent).accessibilityIdentifier("recurring-restore")
                    }
                }
            }.reportSurface()
        }.foregroundStyle(PS.ink)
        .onChange(of: month) { selectedDay = nil; evidenceID = nil }
    }

    /// Yearly and quarterly charges are the easiest to forget, so the next 30 days of them lead the calendar.
    @ViewBuilder private var renewals: some View {
        let due = state.upcomingRenewals
        if !due.isEmpty {
            VStack(alignment: .leading, spacing: Space.x2) {
                Text("Renewing in the next 30 days").font(.role(.bodyStrong))
                ForEach(due) { payment in
                    HStack {
                        MerchantMark(name: payment.merchantName, category: payment.category)
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(payment.merchantName)
                            Caption(payment.frequency.rawValue.capitalized + ", " + payment.nextDate.formatted(.dateTime.month(.abbreviated).day()))
                        }
                        Spacer()
                        Text("~" + money(payment.amount, payment.currency, cents: true)).font(.role(.amount))
                    }.accessibilityElement(children: .combine)
                }
            }.accessibilityElement(children: .contain).accessibilityIdentifier("recurring-renewals")
        }
    }

    private func reset() { selectedMonth = nil; selectedDay = nil; evidenceID = nil }

    /// The month's expected payments split by category, and how much of a usual month's income they take.
    @ViewBuilder private func commitments(_ charges: [ExpectedCharge], total: Decimal) -> some View {
        let byCategory = Dictionary(grouping: charges) { $0.payment.category }
            .map { (name: $0.key, amount: $0.value.reduce(Decimal.zero) { $0 + $1.payment.amount }) }
            .sorted { $0.amount != $1.amount ? $0.amount > $1.amount : $0.name < $1.name }
        // Against the last whole month's income: this month's is not all in yet.
        let whole = calendar.dateInterval(of: .month, for: state.reference).flatMap { calendar.date(byAdding: .month, value: -1, to: $0.start) }
        let incomeMonth = whole ?? state.reference
        let income = state.watchedLedger.priorIncome[state.currency.uppercased()] ?? 0
        if total > 0, !byCategory.isEmpty {
            VStack(alignment: .leading, spacing: Space.x2) {
                Text(income > 0
                     ? "These payments come to " + (total / income).formatted(.percent.precision(.fractionLength(0))) + " of " +
                       incomeMonth.formatted(.dateTime.month(.wide)) + "’s income of " + money(income, state.currency) + "."
                     : (byCategory[0].name + " is the largest expected payment group."))
                    .font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                if income > 0 {
                    Meter(fraction: amountValue(total / income), tint: .accent)
                }
                ShareBar(segments: byCategory.map { ShareSegment(name: $0.name, amount: $0.amount, color: .category($0.name)) },
                         currency: state.currency, columns: min(2, byCategory.count))
            }.accessibilityIdentifier("recurring-commitments")
        }
    }

    private func paymentCalendar(month: Date, charges: [ExpectedCharge]) -> some View {
        let cellHeight = Metrics.minimumTarget + Space.x4
        let byDay = Dictionary(grouping: charges) { calendar.startOfDay(for: $0.date) }
        let offset = (calendar.component(.weekday, from: month) - calendar.firstWeekday + 7) % 7
        let dayCount = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        return VStack(alignment: .leading, spacing: Space.x3) {
            Text(month.formatted(.dateTime.month(.wide).year())).font(.role(.heading))
                .accessibilityIdentifier("recurring-calendar-month")
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(0..<7, id: \.self) { pos in
                    Text(calendar.shortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + pos) % 7])
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        .padding(.leading, Space.x2).frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
                }
                ForEach(0..<offset, id: \.self) { _ in
                    Color.clear.frame(height: cellHeight).overlay(alignment: .top) { Rule() }
                }
                ForEach(0..<dayCount, id: \.self) { index in
                    if let date = calendar.date(byAdding: .day, value: index, to: month) {
                        let dues = byDay[date] ?? []
                        let amount = dues.reduce(Decimal.zero) { $0 + $1.payment.amount }
                        let selected = selectedDay == date
                        Button { selectedDay = selected ? nil : date; evidenceID = nil } label: {
                            VStack(alignment: .leading, spacing: Space.x1) {
                                Text(String(index + 1)).font(.role(.caption)).fontWeight(dues.isEmpty ? .regular : .semibold).monospacedDigit()
                                if !dues.isEmpty {
                                    Text("~" + money(amount, state.currency, cents: true)).font(.role(.caption)).monospacedDigit()
                                        .lineLimit(1).minimumScaleFactor(0.65)
                                }
                            }.foregroundStyle(selected || !dues.isEmpty ? Color.accent : Color.textSecondary)
                             .padding(.top, Space.x1).padding(.horizontal, Space.x2).frame(maxWidth: .infinity, minHeight: cellHeight, maxHeight: cellHeight, alignment: .topLeading)
                             .background(selected ? Color.accentWash : Color.clear)
                             .overlay(alignment: .top) { Rule() }
                             .overlay(alignment: .topLeading) {
                                 if selected { Rectangle().fill(Color.accent).frame(height: 2) }
                             }.contentShape(Rectangle())
                        }.buttonStyle(.row)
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
                    Button("Show month") { selectedDay = nil; evidenceID = nil }.buttonStyle(.pressable)
                        .foregroundStyle(Color.accent).accessibilityIdentifier("recurring-show-month")
                }
            }.padding(.bottom, Space.x3)
            Rule()
            if filtered.isEmpty {
                Text("No payments expected in this period.").font(.role(.body)).foregroundStyle(Color.textSecondary).padding(.vertical, Space.x2)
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
            HStack(spacing: Space.x3) {
                Text(charge.date.formatted(.dateTime.month(.abbreviated).day())).font(.role(.caption))
                    .monospacedDigit().foregroundStyle(Color.textSecondary).frame(width: 44, alignment: .leading)
                MerchantMark(name: payment.merchantName, category: payment.category)
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(payment.merchantName).font(.role(.bodyStrong))
                    Text("\(payment.frequency.rawValue.capitalized), \(payment.category)").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                // What the last charge was: an expectation, so it carries a tilde.
                Text("~" + money(payment.amount, state.currency, cents: true)).fontWeight(.semibold).monospacedDigit()
                Image(systemName: evidenceID == charge.id ? "chevron.up" : "chevron.down").font(.role(.caption))
            }.contentShape(Rectangle()).padding(.vertical, Space.x2)
        }.buttonStyle(.row).accessibilityIdentifier("recurring-charge-" + payment.merchant)
         .accessibilityHint("Shows the posted charges behind this estimate")
        if evidenceID == charge.id {
            if state.personalReady { PaymentDateActions(state: state, date: charge.date) }
            evidence(payment)
        }
    }

    private func evidence(_ payment: RecurringPayment) -> some View {
        let name = payment.merchantKey
        let rows = state.snapshot.transactions.filter { row in
            row.accountID == payment.accountID && row.merchantMatchKey == name &&
            row.date <= state.throughToday && row.amount < 0 && !row.isPending && row.contributesToEarningsOrSpending
        }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        return VStack(alignment: .leading, spacing: Space.x2) {
            Caption("Recent posted charges")
            ForEach(rows.prefix(payment.occurrences)) { row in
                Button { state.openLedger(transaction: row) } label: {
                    HStack {
                        Text(row.date.formatted(date: .abbreviated, time: .omitted))
                        Spacer()
                        Text(money(row.amount, state.currency, cents: true)).monospacedDigit()
                        RowDisclosure()
                    }.contentShape(Rectangle())
                }.buttonStyle(.row).font(.role(.body)).accessibilityIdentifier("recurring-evidence-" + row.id)
            }
            if let latest = rows.first {
                LedgerLink(title: "View merchant transactions") {
                    state.openLedger(accountID: payment.accountID, merchant: payment.merchant, month: latest.date)
                }.accessibilityIdentifier("recurring-open-ledger")
            }
        }.padding(.leading, Space.x3).padding(.vertical, Space.x1)
         .overlay(alignment: .leading) { Rectangle().fill(Color.rule).frame(width: 2) }
         .padding(.leading, Space.x12).padding(.bottom, Space.x3)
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
