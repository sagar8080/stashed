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
            $0.amount > 0 && !$0.isPending && $0.transferPeer == nil && $0.splitParentID == nil && $0.date >= since && $0.date <= asOf && isPay($0)
        }
        let groups = Dictionary(grouping: credits) { "\($0.accountID.utf8.count):\($0.accountID)" + MerchantName.key($0.merchant) }
        let today = calendar.startOfDay(for: asOf)
        return groups.values.compactMap { group in
            let rows = group.sorted { $0.date < $1.date }.suffix(4)
            guard rows.count >= 3, let last = rows.last else { return nil }
            let days = rows.map { calendar.startOfDay(for: $0.date) }
            let gaps = zip(days, days.dropFirst()).compactMap { calendar.dateComponents([.day], from: $0, to: $1).day }
            let interval = gaps.sorted()[gaps.count / 2]
            guard (6...35).contains(interval), gaps.allSatisfy({ abs($0 - interval) <= 3 }) else { return nil }
            // Monthly pay keeps its day of the month; shorter schedules keep their spacing.
            var next = calendar.startOfDay(for: last.date)
            repeat {
                let step = interval >= 27 ? calendar.date(byAdding: .month, value: 1, to: next) : calendar.date(byAdding: .day, value: interval, to: next)
                guard let step else { return nil }
                next = step
            } while next <= today
            return IncomeSeries(merchant: MerchantName.display(last.merchant), accountID: last.accountID,
                                amount: rows.map(\.amount).min() ?? last.amount, interval: interval, nextDate: next,
                                evidence: rows.reversed())
        }.sorted { ($0.nextDate, $0.accountID) < ($1.nextDate, $1.accountID) }
    }

    static let payCategories: Set<String> = ["income", "paycheck", "paychecks", "salary", "wages", "pay"]
    static let payPattern = #"\b(PAYROLL|DIRECT ?DEP|DIR DEP|SALARY|PAYCHECK|WAGES|PENSION|SSA TREAS|SOC SEC)\b"#

    static func isPay(_ row: LedgerTransaction) -> Bool {
        payCategories.contains(SpendingCategory.key(row.category)) ||
            row.merchant.uppercased().range(of: payPattern, options: .regularExpression) != nil
    }

    /// A forecast for each checking or savings account that receives pay, has 13 weeks of history
    /// and a balance from the last week. `bills` are the recurring charges the person hasn't
    /// said aren't bills.
    public static func forecasts(snapshot: LedgerSnapshot, bills: [RecurringPayment], asOf: Date,
                                 calendar: Calendar = .current) -> [PaydayForecast] {
        let today = calendar.startOfDay(for: asOf)
        let pay = income(in: snapshot, asOf: asOf, calendar: calendar)
        return snapshot.accounts.compactMap { account in
            guard [.checking, .savings].contains(account.kind),
                  let series = pay.first(where: { $0.accountID == account.id }),
                  let staleness = calendar.dateComponents([.day], from: calendar.startOfDay(for: account.asOf), to: today).day, staleness <= 7,
                  let historyStart = calendar.date(byAdding: .day, value: -91, to: today) else { return nil }
            let rows = snapshot.transactions.filter { $0.accountID == account.id && !$0.isPending }
            guard let earliest = rows.map(\.date).min(), earliest <= historyStart else { return nil }
            let days = calendar.dateComponents([.day], from: today, to: series.nextDate).day ?? 0
            guard days > 0 else { return nil }

            // Spending outside bills, transfers and card or loan payments, by week.
            let recurringKeys = Set(bills.filter { $0.accountID == account.id }.map(\.merchantKey))
            var weeks = Array(repeating: Decimal.zero, count: 13)
            for row in rows where row.amount < 0 && row.date > historyStart && row.date <= asOf {
                let reason = PrivacyGate.holdBack(.init(merchant: row.merchant, amount: row.amount))
                guard row.transferPeer == nil, !SpendingCategory.isTransfer(row.category), !recurringKeys.contains(MerchantName.key(row.merchant)),
                      reason != .transfer, reason != .accountPayment,
                      let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: row.date), to: today).day else { continue }
                weeks[min(max(age, 0) / 7, 12)] -= row.amount
            }
            let sorted = weeks.sorted()
            let daily = (sorted[3] / 7)...(sorted[9] / 7)

            var due: [(payment: RecurringPayment, date: Date)] = []
            for bill in bills where bill.accountID == account.id {
                var date: Date? = calendar.startOfDay(for: bill.nextDate)
                while let current = date, current < series.nextDate {
                    if current >= today { due.append((bill, current)) }
                    date = bill.following(current, calendar: calendar)
                }
            }
            due.sort { ($0.date, $0.payment.merchant) < ($1.date, $1.payment.merchant) }
            let billsTotal = due.reduce(Decimal.zero) { $0 + $1.payment.amount }
            let spendingDays = Decimal(days)
            let heavy = account.balance - billsTotal - daily.upperBound * spendingDays
            let light = account.balance - billsTotal - daily.lowerBound * spendingDays
            return PaydayForecast(accountID: account.id, balance: account.balance, balanceDate: account.asOf, pay: series,
                                  bills: due, dailySpending: daily, days: days, lowest: heavy...light)
        }
    }
}
