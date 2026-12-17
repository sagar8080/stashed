import Foundation
import FinanceCore

/// Pay that arrives on a schedule into one account, found from the ledger.
public struct IncomeSeries: Equatable, Sendable {
    public let merchant: String
    public let accountID: String
    /// The smallest of the recent payments, so the forecast doesn't count on a good month.
    public let amount: Decimal
    /// Days between payments, the median of the recent gaps.
    public let interval: Int
    public let nextDate: Date
    /// Fixed calendar days for monthly and twice-monthly pay. Empty for a fixed day interval.
    public let monthDays: [Int]
    /// The payments the schedule comes from, newest first.
    public let evidence: [LedgerTransaction]
}

/// How low one cash account may get before the next pay arrives. Computed in code from the
/// balance, the pay schedule, the bills due before payday and typical spending.
public struct PaydayForecast: Identifiable, Equatable, Sendable {
    public var id: String { accountID }
    public let accountID: String
    public let balance: Decimal
    public let balanceDate: Date
    public let pay: IncomeSeries
    /// Bills due from today until the day before payday, one entry per charge.
    public let bills: [(payment: RecurringPayment, date: Date)]
    public var billsTotal: Decimal { bills.reduce(0) { $0 + $1.payment.amount } }
    /// Spending per day outside bills and transfers: the lower and upper quartile of the last 13 weeks.
    public let dailySpending: ClosedRange<Decimal>
    /// Days of spending counted, today included.
    public let days: Int
    /// The balance on the day before payday, with heavier and with lighter spending.
    public let lowest: ClosedRange<Decimal>
    /// Card and loan payments expected before payday, estimated from the last three of each.
    public var debtPayments: Decimal = 0
    /// Set when the balance is older than today and was carried forward: the last day with records.
    public var estimatedFrom: Date?
    public var lowestDate: Date { Calendar.current.date(byAdding: .day, value: -1, to: pay.nextDate) ?? pay.nextDate }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.accountID == rhs.accountID && lhs.balance == rhs.balance && lhs.pay == rhs.pay &&
            lhs.bills.map(\.payment.id) == rhs.bills.map(\.payment.id) && lhs.bills.map(\.date) == rhs.bills.map(\.date) &&
            lhs.dailySpending == rhs.dailySpending && lhs.lowest == rhs.lowest && lhs.days == rhs.days
    }
}

public enum PaydayForecaster {
    /// Credits the bank or the person marks as pay that repeat at a steady interval: three or more
    /// in the last 120 days, each gap within three days of the median, every 6 to 35 days. This
    /// covers weekly, every-two-weeks, twice-monthly and monthly pay.
    public static func income(in snapshot: LedgerSnapshot, asOf: Date, calendar: Calendar = .current) -> [IncomeSeries] {
        let since = calendar.date(byAdding: .day, value: -120, to: asOf) ?? asOf
        let credits = snapshot.transactions.filter {
            $0.amount > 0 && !$0.isPending && $0.transferPeer == nil && $0.splitParentID == nil && $0.date >= since && $0.date <= asOf && $0.contributesToEarningsOrSpending && isPay($0)
        }
        let groups = Dictionary(grouping: credits) { "\($0.accountID.utf8.count):\($0.accountID)" + $0.merchantMatchKey }
        let today = calendar.startOfDay(for: asOf)
        return groups.values.compactMap { group in
            let rows = group.sorted { $0.date < $1.date }.suffix(4)
            guard rows.count >= 3, let last = rows.last else { return nil }
            let days = rows.map { calendar.startOfDay(for: $0.date) }
            let gaps = zip(days, days.dropFirst()).compactMap { calendar.dateComponents([.day], from: $0, to: $1).day }
            let interval = gaps.sorted()[gaps.count / 2]
            let numbers = days.map { calendar.component(.day, from: $0) }
            let monthDays: [Int]
            // The 1st and 15th, for example, alternate between 14 and 14–17 days apart.
            // Anchoring those deposits to a median interval makes every future pay drift.
            if days.count == 4, gaps.allSatisfy((12...19).contains),
               numbers[0] == numbers[2], numbers[1] == numbers[3], numbers[0] != numbers[1] {
                monthDays = Array(numbers.prefix(2)).sorted()
            } else {
                guard (6...35).contains(interval), gaps.allSatisfy({ abs($0 - interval) <= 3 }) else { return nil }
                // A four-week schedule drifts across calendar months, even though 28 days
                // is close to a month. Only anchor a day that explains every deposit.
                let candidate = numbers.max() ?? 1
                let fixed = days.allSatisfy { date in
                    let length = calendar.range(of: .day, in: .month, for: date)?.count ?? candidate
                    return calendar.component(.day, from: date) == min(length, candidate)
                }
                monthDays = interval >= 27 && fixed ? [candidate] : []
            }
            guard let end = calendar.date(byAdding: .day, value: 40, to: today),
                  let next = dates(after: last.date, through: end, interval: interval, monthDays: monthDays, calendar: calendar)
                    .first(where: { $0 >= today }) else { return nil }
            return IncomeSeries(merchant: MerchantName.display(last.merchant), accountID: last.accountID,
                                amount: rows.map(\.amount).min() ?? last.amount, interval: interval, nextDate: next, monthDays: monthDays,
                                evidence: rows.reversed())
        }.sorted { ($0.nextDate, $0.accountID) < ($1.nextDate, $1.accountID) }
    }

    static let payCategories: Set<String> = ["income", "paycheck", "paychecks", "salary", "wages", "pay"]
    static let payPattern = #"\b(PAYROLL|DIRECT ?DEP|DIR DEP|SALARY|PAYCHECK|WAGES|PENSION|SSA TREAS|SOC SEC)\b"#

    static func isPay(_ row: LedgerTransaction) -> Bool {
        payCategories.contains(SpendingCategory.key(row.category)) ||
            row.merchant.uppercased().range(of: payPattern, options: .regularExpression) != nil
    }

    /// Spending per day on one account outside bills, transfers and card or loan payments: the
    /// lower and upper quartile of the last 13 weeks, each divided by seven.
    static func dailySpending(rows: [LedgerTransaction], bills: [RecurringPayment], today: Date, asOf: Date,
                              calendar: Calendar) -> ClosedRange<Decimal> {
        let historyStart = calendar.date(byAdding: .day, value: -91, to: today) ?? today
        let recurringKeys = Set(bills.map(\.merchantKey))
        var weeks = Array(repeating: Decimal.zero, count: 13)
        // A week with no rows of any kind is a week without records, such as a statement never imported.
        // It says nothing about spending, so it is left out instead of being counted as a week of none.
        var recorded = Set<Int>()
        for row in rows where !row.isPending && row.date > historyStart && row.date <= asOf {
            if let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: row.date), to: today).day { recorded.insert(min(max(age, 0) / 7, 12)) }
        }
        for row in rows where row.amount < 0 && !row.isPending && row.date > historyStart && row.date <= asOf {
            let reason = PrivacyGate.holdBack(.init(merchant: row.merchant, amount: row.amount))
            guard row.transferPeer == nil, row.contributesToEarningsOrSpending, !recurringKeys.contains(row.merchantMatchKey),
                  reason != .transfer, reason != .accountPayment,
                  let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: row.date), to: today).day else { continue }
            weeks[min(max(age, 0) / 7, 12)] -= row.amount
        }
        let sorted = weeks.enumerated().filter { recorded.contains($0.offset) }.map(\.element).sorted()
        guard sorted.count >= 4 else { let all = weeks.sorted(); return (all[3] / 7)...(all[9] / 7) }
        return (sorted[sorted.count / 4] / 7)...(sorted[sorted.count * 3 / 4] / 7)
    }

    /// Project from the last observed deposit, even when reconstructing an older balance.
    /// A day clipped to February's end returns to its original day in March.
    private static func dates(after last: Date, through end: Date, interval: Int, monthDays: [Int], calendar: Calendar) -> [Date] {
        let anchor = calendar.startOfDay(for: last)
        var result: [Date] = []
        if monthDays.isEmpty {
            for step in 1...220 {
                guard let day = calendar.date(byAdding: .day, value: interval * step, to: anchor), day <= end else { break }
                result.append(calendar.startOfDay(for: day))
            }
        } else {
            var cursor = anchor
            while cursor <= end, result.count < 220 {
                guard let month = calendar.dateInterval(of: .month, for: cursor), month.end > cursor,
                      let length = calendar.range(of: .day, in: .month, for: cursor)?.count else { break }
                for number in monthDays {
                    guard let date = calendar.date(byAdding: .day, value: min(number, length) - 1, to: month.start) else { continue }
                    let day = calendar.startOfDay(for: date)
                    if day > anchor && day <= end && day != result.last { result.append(day) }
                }
                cursor = month.end
            }
        }
        return result
    }

    static func payDates(_ series: IncomeSeries, through end: Date, calendar: Calendar) -> [Date] {
        guard let last = series.evidence.first else { return [] }
        return dates(after: last.date, through: end, interval: series.interval, monthDays: series.monthDays, calendar: calendar)
    }

    /// For a spending window that includes today, do not count an unposted deposit due
    /// today as money on hand. Keep the pay schedule and use the next date after today.
    static func nextPay(for accountID: String, in series: [IncomeSeries], after today: Date, calendar: Calendar) -> IncomeSeries? {
        let end = calendar.date(byAdding: .day, value: 40, to: today) ?? today
        return series.filter { $0.accountID == accountID }.compactMap { item -> IncomeSeries? in
            if item.nextDate > today { return item }
            guard let next = payDates(item, through: end, calendar: calendar).first(where: { $0 > today }) else { return nil }
            return IncomeSeries(merchant: item.merchant, accountID: item.accountID, amount: item.amount,
                                interval: item.interval, nextDate: next, monthDays: item.monthDays, evidence: item.evidence)
        }.min { ($0.nextDate, $0.merchant) < ($1.nextDate, $1.merchant) }
    }

    /// A forecast for each checking or savings account that receives pay, has 13 weeks of history
    /// and a balance within the cash forecast window. `bills` are the recurring charges the person hasn't
    /// said aren't bills.
    public static func forecasts(snapshot: LedgerSnapshot, bills: [RecurringPayment], asOf: Date,
                                 calendar: Calendar = .current) -> [PaydayForecast] {
        let today = calendar.startOfDay(for: asOf)
        let pay = income(in: snapshot, asOf: asOf, calendar: calendar)
        return snapshot.accounts.compactMap { account in
            guard let series = nextPay(for: account.id, in: pay, after: today, calendar: calendar),
                  let inputs = CashForecaster.Inputs(account: account, snapshot: snapshot, bills: bills, pay: pay,
                                                     today: today, asOf: asOf, calendar: calendar),
                  let days = calendar.dateComponents([.day], from: today, to: series.nextDate).day, days > 0,
                  let lastDay = calendar.date(byAdding: .day, value: -1, to: series.nextDate) else { return nil }
            let daily = inputs.daily, opening = inputs.opening
            let due = CashForecaster.due(inputs.bills, from: today, through: lastDay, calendar: calendar)
                .map { (payment: $0.bill, date: $0.date) }
            let billsTotal = due.reduce(Decimal.zero) { $0 + $1.payment.amount }
            let spendingDays = Decimal(days)
            let debts = inputs.payments.reduce(Decimal.zero) { $0 + $1.amount * Decimal($1.dates(from: today, through: lastDay, calendar: calendar).count) }
            let heavy = opening.lowerBound - billsTotal - debts - daily.upperBound * spendingDays
            let light = opening.upperBound - billsTotal - debts - daily.lowerBound * spendingDays
            var forecast = PaydayForecast(accountID: account.id, balance: opening.lowerBound, balanceDate: account.asOf, pay: series,
                                          bills: due, dailySpending: daily, days: days, lowest: heavy...light)
            forecast.debtPayments = debts
            forecast.estimatedFrom = inputs.estimatedFrom
            return forecast
        }
    }
}
