import Foundation
import FinanceCore

/// A change the person tries on a forecast. Nothing in the ledger changes.
public enum WhatIf: Equatable, Sendable {
    /// One payment on a day: negative for a purchase, positive for money in.
    case once(name: String, amount: Decimal, date: Date)
    /// The same amount every month from a day, such as a rent rise (negative) or a raise (positive).
    case monthly(name: String, amount: Decimal, from: Date)
    /// Leaves out a recurring charge, by `RecurringPayment.id`.
    case cancel(billID: String)
    /// Each pay arrives as this amount instead.
    case pay(amount: Decimal)
    /// Everyday spending times this: 0.9 is a tenth less.
    case spending(factor: Decimal)
}

public struct ForecastEvent: Equatable, Sendable {
    public enum Kind: String, Sendable { case bill, pay, whatIf }

    public let date: Date
    public let name: String
    /// Negative for money out.
    public let amount: Decimal
    public let kind: Kind
}

public struct ForecastDay: Identifiable, Equatable, Sendable {
    public var id: Date { date }
    public let date: Date
    /// The balance at the end of the day, with heavier and with lighter everyday spending.
    public let balance: ClosedRange<Decimal>
    public let events: [ForecastEvent]
}

/// One cash account's balance over the coming days, computed in code: today's balance, plus
/// expected pay, minus recurring charges, minus typical everyday spending as a range.
public struct CashForecast: Identifiable, Equatable, Sendable {
    public var id: String { accountID }
    public let accountID: String
    public let balance: Decimal
    public let balanceDate: Date
    /// Spending per day outside bills and transfers, after any what-if.
    public let dailySpending: ClosedRange<Decimal>
    /// Today first.
    public let days: [ForecastDay]
    public let whatIfs: [WhatIf]
    /// The balance the person doesn't want to go under.
    public let floor: Decimal
    /// The days between the reported balance and today. Where the ledger has rows they are
    /// applied; after its records end, each day is an estimate like the ones ahead.
    public let elapsed: [ForecastDay]
    /// Set when the balance at the start of today had to be estimated: the last day the ledger
    /// has records for on this account.
    public let estimatedFrom: Date?
    /// The balance at the start of today, with heavier and with lighter spending since the
    /// records end. Both ends equal `balance` when the balance is current.
    public let opening: ClosedRange<Decimal>

    public var events: [ForecastEvent] { days.flatMap(\.events) }

    /// The day the balance is lowest with heavier spending. The earliest, when days tie.
    public var lowestDay: ForecastDay? {
        days.min { ($0.balance.lowerBound, $0.date) < ($1.balance.lowerBound, $1.date) }
    }

    /// The first day the balance goes under the floor with heavier spending.
    public var shortfallDate: Date? { days.first { $0.balance.lowerBound < floor }?.date }

    /// The first day it goes under the floor even with lighter spending.
    public var certainShortfallDate: Date? { days.first { $0.balance.upperBound < floor }?.date }

    /// How far the lowest point moves against a forecast without the what-ifs. Negative is lower.
    public func lowestChange(from base: CashForecast) -> Decimal? {
        guard let mine = lowestDay, let theirs = base.lowestDay else { return nil }
        return mine.balance.lowerBound - theirs.balance.lowerBound
    }
}

/// What can be spent before the next pay while still covering bills and what is set aside.
public struct SafeToSpend: Identifiable, Equatable, Sendable {
    public var id: String { accountID }
    public let accountID: String
    /// The next payday, or 30 days out for an account with no pay schedule.
    public let until: Date
    /// Days from today up to the day before `until`, today included.
    public let days: Int
    /// The reported balance, or the cautious end of the estimate when `estimatedFrom` is set.
    public let balance: Decimal
    /// The last day the ledger has records for, when the balance had to be estimated from it.
    public let estimatedFrom: Date?
    /// Recurring charges due before `until`, and any card or loan payment expected by then.
    public let bills: Decimal
    /// The part of `bills` that is card and loan payments, each estimated from the last three.
    public let debtPayments: Decimal
    /// Scheduled outgoing savings transfers included in the forecast obligations.
    public let savingsTransfers: Decimal
    /// Who pays into this account on `until`, when that day is a payday.
    public let payName: String?
    /// The person's monthly savings contributions, for the share of a month these days are.
    public let setAside: Decimal
    /// What the person wants left in the account whatever happens.
    public let cushion: Decimal
    /// The balance minus bills, set-aside and cushion. Negative when they don't fit.
    public let available: Decimal
    public let currency: String
    public var perDay: Decimal {
        days > 0 ? CurrencyPrecision.rounded(available / Decimal(days), currency: currency, mode: .down) : available
    }
    /// What would be left on top after spending as usual, with heavier and with lighter spending.
    public let afterUsualSpending: ClosedRange<Decimal>
}

public enum CashForecaster {
    /// A forecast for each checking or savings account with a balance within the forecast window and
    /// 13 weeks of history. `bills` are the recurring charges the person hasn't set aside.
    public static func forecasts(snapshot: LedgerSnapshot, bills: [RecurringPayment], asOf: Date, days: Int = 90,
                                 whatIfs: [String: [WhatIf]] = [:], floor: Decimal = 0, floors: [String: Decimal] = [:], calendar: Calendar = .current) -> [CashForecast] {
        let pay = PaydayForecaster.income(in: snapshot, asOf: asOf, calendar: calendar)
        return snapshot.accounts.compactMap {
            forecast(for: $0, snapshot: snapshot, bills: bills, pay: pay, asOf: asOf, days: days, whatIfs: whatIfs[$0.id] ?? [],
                     floor: floors[$0.id] ?? floor, calendar: calendar)
        }
    }

    /// One account's forecast with what-ifs applied. Compare it with the forecast without them.
    public static func forecast(accountID: String, snapshot: LedgerSnapshot, bills: [RecurringPayment], asOf: Date, days: Int = 90,
                                whatIfs: [WhatIf] = [], floor: Decimal = 0, calendar: Calendar = .current) -> CashForecast? {
        guard let account = snapshot.accounts.first(where: { $0.id == accountID }) else { return nil }
        return forecast(for: account, snapshot: snapshot, bills: bills, pay: PaydayForecaster.income(in: snapshot, asOf: asOf, calendar: calendar),
                        asOf: asOf, days: days, whatIfs: whatIfs, floor: floor, calendar: calendar)
    }

    static func forecast(for account: FinancialAccount, snapshot: LedgerSnapshot, bills: [RecurringPayment], pay: [IncomeSeries],
                         asOf: Date, days: Int, whatIfs: [WhatIf], floor: Decimal, calendar: Calendar) -> CashForecast? {
        let today = calendar.startOfDay(for: asOf)
        guard days > 0, let inputs = Inputs(account: account, snapshot: snapshot, bills: bills, pay: pay, today: today, asOf: asOf, calendar: calendar),
              let end = calendar.date(byAdding: .day, value: days - 1, to: today) else { return nil }

        var cancelled = Set<String>()
        var payAmount: Decimal?
        var factor: Decimal = 1
        var events: [ForecastEvent] = []
        for change in whatIfs {
            switch change {
            case .once(let name, let amount, let date):
                events.append(ForecastEvent(date: calendar.startOfDay(for: date), name: name, amount: amount, kind: .whatIf))
            case .monthly(let name, let amount, let from):
                let start = calendar.startOfDay(for: from)
                var date = start, count = 0
                while date <= end, count < 120 {
                    events.append(ForecastEvent(date: date, name: name, amount: amount, kind: .whatIf))
                    count += 1
                    guard let next = calendar.date(byAdding: .month, value: count, to: start) else { break }
                    date = next
                }
            case .cancel(let billID): cancelled.insert(billID)
            case .pay(let amount): payAmount = amount
            case .spending(let value): factor = max(0, value)
            }
        }
        for (bill, date) in due(inputs.bills.filter { !cancelled.contains($0.id) }, from: today, through: end, calendar: calendar) {
            events.append(ForecastEvent(date: date, name: bill.merchantName, amount: -bill.amount, kind: .bill))
        }
        for payment in inputs.payments {
            for date in payment.dates(from: today, through: end, calendar: calendar) {
                events.append(ForecastEvent(date: date, name: payment.name, amount: -payment.amount, kind: .bill))
            }
        }
        for series in pay where series.accountID == account.id {
            for date in PaydayForecaster.payDates(series, through: end, calendar: calendar) where date >= today {
                events.append(ForecastEvent(date: date, name: series.merchant, amount: payAmount ?? series.amount, kind: .pay))
            }
        }
        let byDay = Dictionary(grouping: events.filter { $0.date >= today && $0.date <= end }, by: \.date)
        let daily = (inputs.daily.lowerBound * factor)...(inputs.daily.upperBound * factor)
        var light = inputs.opening.upperBound, heavy = inputs.opening.lowerBound
        var result: [ForecastDay] = []
        for offset in 0..<days {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { break }
            let happening = (byDay[date] ?? []).sorted { ($0.amount, $0.name) < ($1.amount, $1.name) }
            let moved = happening.reduce(Decimal.zero) { $0 + $1.amount }
            light += moved - daily.lowerBound
            heavy += moved - daily.upperBound
            result.append(ForecastDay(date: date, balance: heavy...light, events: happening))
        }
        return CashForecast(accountID: account.id, balance: account.balance, balanceDate: account.asOf, dailySpending: daily,
                            days: result, whatIfs: whatIfs, floor: floor, elapsed: inputs.elapsed, estimatedFrom: inputs.estimatedFrom,
                            opening: inputs.opening)
    }

    /// Safe to spend for each account a forecast can be made for. `monthlySetAside` is what the
    /// person saves a month from each account, by account ID. Checking accounts come first, because
    /// people spend from them, so the first result is the one to show when no account is chosen.
    public static func safeToSpend(snapshot: LedgerSnapshot, bills: [RecurringPayment], asOf: Date, monthlySetAside: [String: Decimal] = [:],
                                   cushion: Decimal = 0, cushions: [String: Decimal] = [:], calendar: Calendar = .current) -> [SafeToSpend] {
        let today = calendar.startOfDay(for: asOf)
        let pay = PaydayForecaster.income(in: snapshot, asOf: asOf, calendar: calendar)
        let accounts = snapshot.accounts.filter { $0.kind == .checking } + snapshot.accounts.filter { $0.kind != .checking }
        return accounts.compactMap { account in
            let next = PaydayForecaster.nextPay(for: account.id, in: pay, after: today, calendar: calendar)
            guard let inputs = Inputs(account: account, snapshot: snapshot, bills: bills, pay: pay, today: today, asOf: asOf, calendar: calendar),
                  let until = next?.nextDate
                    ?? calendar.date(byAdding: .day, value: 30, to: today),
                  let days = calendar.dateComponents([.day], from: today, to: until).day, days > 0,
                  let last = calendar.date(byAdding: .day, value: -1, to: until) else { return nil }
            let debts = inputs.payments.reduce(Decimal.zero) { $0 + $1.amount * Decimal($1.dates(from: today, through: last, calendar: calendar).count) }
            let upcoming = due(inputs.bills, from: today, through: last, calendar: calendar)
            let savings = upcoming.filter { SpendingCategory.isSavingsTransfer($0.bill.category) }.reduce(Decimal.zero) { $0 + $1.bill.amount }
            let owed = upcoming.reduce(Decimal.zero) { $0 + $1.bill.amount } + debts
            guard let setAside = proratedSavings(monthlySetAside[account.id] ?? 0, currency: account.currency, from: today, until: until, calendar: calendar) else { return nil }
            // An estimated balance counts at its cautious end.
            let balance = inputs.opening.lowerBound
            let cushion = cushions[account.id] ?? cushion
            let available = balance - owed - setAside - cushion
            let span = Decimal(days)
            let spread = inputs.opening.upperBound - inputs.opening.lowerBound
            return SafeToSpend(accountID: account.id, until: until, days: days, balance: balance, estimatedFrom: inputs.estimatedFrom,
                               bills: owed, debtPayments: debts, savingsTransfers: savings, payName: next?.merchant, setAside: setAside, cushion: cushion, available: available, currency: account.currency,
                               afterUsualSpending: (available - inputs.daily.upperBound * span)...(available + spread - inputs.daily.lowerBound * span))
        }
    }

    /// Count today but not payday. Each calendar month contributes its own daily rate.
    private static func proratedSavings(_ monthly: Decimal, currency: String, from start: Date, until end: Date, calendar: Calendar) -> Decimal? {
        guard monthly > 0 else { return 0 }
        var day = start
        var total: Decimal = 0
        while day < end {
            guard let month = calendar.dateInterval(of: .month, for: day),
                  let length = calendar.range(of: .day, in: .month, for: day)?.count, length > 0 else { return nil }
            let stop = min(month.end, end)
            guard stop > day, let days = calendar.dateComponents([.day], from: day, to: stop).day else { return nil }
            total += monthly * Decimal(days) / Decimal(length)
            day = stop
        }
        return CurrencyPrecision.rounded(total, currency: currency)
    }

    /// The oldest balance a forecast starts from, in days. Past this, too much is unknown.
    public static let oldestBalance = LedgerAnalytics.longestGap

    /// What an account needs before it can be forecast: a balance no more than `oldestBalance`
    /// days old and 13 weeks of rows before its records end. An older balance is carried to
    /// today: rows the ledger has are applied, and the days after its records end get the
    /// bills and pay expected on them and a usual day's spending.
    struct Inputs {
        /// Each at its first charge after the account's records end.
        let bills: [RecurringPayment]
        /// Card and loan payments made from this account about once a month. They are transfers, so they
        /// are not bills, yet the money leaves all the same.
        let payments: [DebtPayment]
        let daily: ClosedRange<Decimal>
        let opening: ClosedRange<Decimal>
        let elapsed: [ForecastDay]
        let estimatedFrom: Date?

        init?(account: FinancialAccount, snapshot: LedgerSnapshot, bills: [RecurringPayment], pay: [IncomeSeries], today: Date, asOf: Date,
              calendar: Calendar) {
            let anchor = min(today, calendar.startOfDay(for: account.asOf))
            guard account.asOf <= asOf, [.checking, .savings].contains(account.kind),
                  let age = calendar.dateComponents([.day], from: anchor, to: today).day, age <= CashForecaster.oldestBalance else { return nil }
            let rows = snapshot.transactions.filter { $0.accountID == account.id && !$0.isPending && $0.date <= asOf }
            let known = max(anchor, rows.map { calendar.startOfDay(for: $0.date) }.max() ?? anchor)
            guard let historyStart = calendar.date(byAdding: .day, value: -91, to: known),
                  let earliest = rows.map(\.date).min(), earliest <= historyStart,
                  let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }

            let mine = bills.filter { $0.accountID == account.id && !SpendingCategory.isSavingsTransfer($0.category) }
            let savings: [RecurringPayment]
            if rows.contains(where: { $0.amount < 0 && $0.isSavingsMovement }) {
                let scoped = LedgerSnapshot(accounts: [account], transactions: snapshot.transactions.filter { $0.accountID == account.id })
                savings = LedgerAnalytics(snapshot: scoped, currency: account.currency, calendar: calendar)
                    .recurringSinceKnown(asOf: asOf, savingsOnly: true)
            } else { savings = [] }
            if known < today {
                // `bills` have moved past the days without records; here those days are filled in.
                let kept = Set(mine.map(\.id))
                self.bills = LedgerAnalytics(snapshot: snapshot, currency: account.currency, calendar: calendar)
                    .recurringSinceKnown(asOf: asOf).filter { $0.accountID == account.id && kept.contains($0.id) } + savings
            } else {
                self.bills = mine + savings
            }
            daily = PaydayForecaster.dailySpending(rows: rows, bills: self.bills, today: known, asOf: asOf, calendar: calendar)
            payments = DebtPayment.find(rows: rows, snapshot: snapshot, bills: self.bills, known: known, calendar: calendar)

            var expected: [Date: [ForecastEvent]] = [:]
            if known < yesterday, let first = calendar.date(byAdding: .day, value: 1, to: known) {
                for (bill, date) in CashForecaster.due(self.bills, from: first, through: yesterday, calendar: calendar) {
                    expected[date, default: []].append(ForecastEvent(date: date, name: bill.merchantName, amount: -bill.amount, kind: .bill))
                }
                for payment in payments {
                    for date in payment.dates(from: first, through: yesterday, calendar: calendar) {
                        expected[date, default: []].append(ForecastEvent(date: date, name: payment.name, amount: -payment.amount, kind: .bill))
                    }
                }
                for series in pay where series.accountID == account.id {
                    for date in PaydayForecaster.payDates(series, through: yesterday, calendar: calendar) where date > known {
                        expected[date, default: []].append(ForecastEvent(date: date, name: series.merchant, amount: series.amount, kind: .pay))
                    }
                }
            }
            let later = Dictionary(grouping: rows.filter { calendar.startOfDay(for: $0.date) > anchor }) { calendar.startOfDay(for: $0.date) }
                .mapValues { $0.reduce(Decimal.zero) { $0 + $1.amount } }
            var light = account.balance, heavy = account.balance
            var days: [ForecastDay] = []
            var day = calendar.date(byAdding: .day, value: 1, to: anchor) ?? today
            while day < today {
                let events = day > known ? (expected[day] ?? []) : []
                let moved = day > known ? events.reduce(Decimal.zero) { $0 + $1.amount } : (later[day] ?? 0)
                light += moved - (day > known ? daily.lowerBound : 0)
                heavy += moved - (day > known ? daily.upperBound : 0)
                days.append(ForecastDay(date: day, balance: heavy...light, events: events))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            // Rows dated today that came after the balance.
            if anchor < today, let moved = later[today] { light += moved; heavy += moved }
            opening = heavy...light
            elapsed = days
            estimatedFrom = known < yesterday ? known : nil
        }
    }

    /// Each charge of each bill from `start` through `end`, soonest first.
    static func due(_ bills: [RecurringPayment], from start: Date, through end: Date, calendar: Calendar) -> [(bill: RecurringPayment, date: Date)] {
        var due: [(bill: RecurringPayment, date: Date)] = []
        for bill in bills {
            var date: Date? = calendar.startOfDay(for: bill.nextDate)
            var count = 0
            while let current = date, current <= end, count < 400 {
                if current >= start { due.append((bill, current)) }
                count += 1
                date = bill.following(current, calendar: calendar)
            }
        }
        return due.sorted { ($0.date, $0.bill.merchant) < ($1.date, $1.bill.merchant) }
    }

    public static func cents(_ amount: Decimal) -> Decimal {
        var value = amount, rounded: Decimal = 0
        NSDecimalRound(&rounded, &value, 2, .plain)
        return rounded
    }
}


/// A payment to a card or a loan that leaves a cash account about once a month.
struct DebtPayment: Equatable, Sendable {
    let name: String
    /// The middle of the last three payments: an estimate, as a card bill differs each month.
    let amount: Decimal
    /// The first expected payment after the account's records end.
    let next: Date

    func dates(from start: Date, through end: Date, calendar: Calendar) -> [Date] {
        var dates: [Date] = []
        var step = 0
        while step < 36, let date = calendar.date(byAdding: .month, value: step, to: next), date <= end {
            if date >= start { dates.append(date) }
            step += 1
        }
        return dates
    }

    /// Payments seen at least three times, 26 to 35 days apart, that no recurring bill already covers.
    static func find(rows: [LedgerTransaction], snapshot: LedgerSnapshot, bills: [RecurringPayment], known: Date,
                     calendar: Calendar) -> [DebtPayment] {
        let debts = Set(snapshot.accounts.filter { $0.kind == .credit || $0.kind == .loan }.map(\.id))
        let covered = Set(bills.map(\.merchantKey))
        let candidates = rows.filter { row in
            guard row.amount < 0, !row.isPending, !covered.contains(row.merchantMatchKey) else { return false }
            if let peer = row.transferPeer { return debts.contains(peer.accountID) }
            if let kind = row.economicKind { return kind == .cardPayment || kind == .debtPrincipal }
            if SpendingCategory.isTransfer(row.category), SpendingCategory.key(row.category).contains("payment") { return true }
            return PrivacyGate.holdBack(.init(merchant: row.merchant, amount: row.amount)) == .accountPayment
        }
        return Dictionary(grouping: candidates) { $0.merchantMatchKey }.values.compactMap { group in
            let paid = group.sorted { $0.date < $1.date }.suffix(4)
            guard paid.count >= 3, let last = paid.last else { return nil }
            let days = paid.map { calendar.startOfDay(for: $0.date) }
            let gaps = zip(days, days.dropFirst()).map { calendar.dateComponents([.day], from: $0, to: $1).day ?? 0 }
            guard gaps.allSatisfy({ (26...35).contains($0) }) else { return nil }
            let recent = paid.suffix(3).map { -$0.amount }.sorted()
            var next = calendar.startOfDay(for: last.date), step = 0
            repeat {
                step += 1
                guard let date = calendar.date(byAdding: .month, value: step, to: calendar.startOfDay(for: last.date)) else { return nil }
                next = date
            } while next <= known && step < 4
            // More than three months without one: the payments have stopped.
            guard next > known else { return nil }
            return DebtPayment(name: MerchantName.display(last.merchant), amount: recent[1], next: next)
        }.sorted { ($0.next, $0.name) < ($1.next, $1.name) }
    }
}
