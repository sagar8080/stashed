import Foundation

public enum PaymentFrequency: String, Codable, Sendable, CaseIterable {
    case weekly, fortnightly, semimonthly, monthly, quarterly, annually

    /// Charges in a year, for comparing schedules of different lengths.
    public var perYear: Decimal {
        switch self {
        case .weekly: 52
        case .fortnightly: 26
        case .semimonthly: 24
        case .monthly: 12
        case .quarterly: 4
        case .annually: 1
        }
    }

    /// Calendar months between charges, for schedules that keep a day of the month.
    var months: Int? {
        switch self {
        case .monthly: 1
        case .quarterly: 3
        case .annually: 12
        case .weekly, .fortnightly, .semimonthly: nil
        }
    }
}

private enum BillingPattern: Sendable, Equatable {
    case day(Int)
    case weekday(Int, ordinal: Int)
    case lastBusinessDay
    case weeklyAnchor(Int)
    /// Two days of the month, the earlier first: the 1st and the 15th.
    case semimonthly(Int, Int)

    func following(_ date: Date, frequency: PaymentFrequency, calendar: Calendar) -> Date? {
        if case .semimonthly(let first, let second) = self {
            guard let next = calendar.date(byAdding: .month, value: 1, to: date) else { return nil }
            let day = calendar.startOfDay(for: date)
            return [date, next].flatMap { month in
                [first, second].compactMap { BillingPattern.day($0).dateInMonth(containing: month, calendar: calendar) }
            }.filter { $0 > day }.min()
        }
        if frequency == .weekly || frequency == .fortnightly {
            let days = frequency == .weekly ? 7 : 14
            guard let target = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
            guard case .weeklyAnchor(let weekday) = self else { return target }
            let delta = (weekday - calendar.component(.weekday, from: target) + 10) % 7 - 3
            return calendar.date(byAdding: .day, value: delta, to: target)
        }
        guard let target = calendar.date(byAdding: .month, value: frequency.months ?? 1, to: date) else { return nil }
        return dateInMonth(containing: target, calendar: calendar)
    }

    func dateInMonth(containing date: Date, calendar: Calendar) -> Date? {
        guard let month = calendar.dateInterval(of: .month, for: date),
              let days = calendar.range(of: .day, in: .month, for: date)?.count,
              let last = calendar.date(byAdding: .day, value: -1, to: month.end) else { return nil }
        switch self {
        case .day(let number):
            return calendar.date(byAdding: .day, value: min(number, days) - 1, to: month.start)
        case .lastBusinessDay:
            var result = last
            while calendar.isDateInWeekend(result) {
                guard let previous = calendar.date(byAdding: .day, value: -1, to: result) else { return nil }
                result = previous
            }
            return result
        case .weekday(let weekday, let ordinal):
            if ordinal == -1 {
                let distance = (calendar.component(.weekday, from: last) - weekday + 7) % 7
                return calendar.date(byAdding: .day, value: -distance, to: last)
            }
            let first = (weekday - calendar.component(.weekday, from: month.start) + 7) % 7
            let offset = first + 7 * (ordinal - 1)
            guard offset < days else { return nil }
            return calendar.date(byAdding: .day, value: offset, to: month.start)
        case .weeklyAnchor, .semimonthly: return nil
        }
    }
}

public struct RecurringPayment: Identifiable, Sendable, Equatable {
    /// Stable while the bank's descriptor changes: account plus the merchant's grouping key.
    public var id: String { Self.prefix(accountID) + merchantKey }

    private static func prefix(_ accountID: String) -> String { "\(accountID.utf8.count):" + accountID }

    /// The id a charge has once its account is merged into another. Any other account's id comes back as it is.
    public static func id(_ id: String, movedFrom source: String, to target: String) -> String {
        id.hasPrefix(prefix(source)) ? prefix(target) + id.dropFirst(prefix(source).count) : id
    }
    /// Matches LedgerTransaction.merchantMatchKey, even when several bills share a private label.
    public let merchantKey: String
    /// The merchant as people read it, without the bank's reference numbers and location.
    public var merchantName: String { MerchantName.display(merchant) }
    public let merchant: String
    public let category: String
    public let accountID: String
    public let currency: String
    public let amount: Decimal
    public let previousAmount: Decimal
    /// The first expected charge after the last one seen. `recurring(asOf:)` moves it past any
    /// days the ledger has no records for, so there it is today or later.
    public private(set) var nextDate: Date
    public let frequency: PaymentFrequency
    /// The day of the last charge the schedule rests on.
    public let lastDate: Date
    /// How many charges the schedule rests on: two for a yearly charge seen twice, otherwise three or four.
    public let occurrences: Int
    fileprivate let pattern: BillingPattern

    /// The latest amount spread over a month, so a yearly charge compares with a monthly one.
    public var monthlyCost: Decimal { amount * frequency.perYear / 12 }

    public func following(_ date: Date, calendar: Calendar = .current) -> Date? {
        pattern.following(date, frequency: frequency, calendar: calendar)
    }

    /// The schedule with its late charge still to pay, on `day`.
    func owed(on day: Date) -> RecurringPayment {
        var copy = self
        copy.nextDate = day
        return copy
    }

    /// The schedule with its next charge on `day` or later.
    func advanced(to day: Date, calendar: Calendar) -> RecurringPayment {
        var copy = self
        var steps = 0
        while copy.nextDate < day, steps < 400, let next = following(copy.nextDate, calendar: calendar), next > copy.nextDate {
            copy.nextDate = next
            steps += 1
        }
        return copy
    }
}

/// A recurring charge whose expected date passed without a posted charge.
public struct RecurringLapse: Identifiable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// One expected charge hasn't arrived yet.
        case late
        /// Two or more expected charges are missing, or one is more than 45 days late.
        case stopped
    }

    public var id: String { "\(payment.id)|\(kind.rawValue)|\(Int(payment.nextDate.timeIntervalSinceReferenceDate))" }
    /// The schedule as last seen. Its `nextDate` is the first charge that didn't arrive.
    public let payment: RecurringPayment
    public let kind: Kind
    /// Expected charges that haven't arrived.
    public let missed: Int
    public let daysOverdue: Int
}

extension LedgerAnalytics {
    /// How many days without records are bridged by assuming schedules carried on. Past this
    /// the ledger is read as if it were complete.
    public static let longestGap = 45

    /// The last day the ledger can speak for on an account: the day of its reported balance or
    /// of its latest row, whichever is later, and never after `date`. A statement imported
    /// three weeks ago says nothing about the three weeks since. An account whose records are
    /// more than `longestGap` days old counts as known through `date`.
    public func knownThrough(asOf date: Date) -> [String: Date] {
        let today = calendar.startOfDay(for: date)
        var known: [String: Date] = [:]
        for account in snapshot.accounts { known[account.id] = min(today, calendar.startOfDay(for: account.asOf)) }
        for row in snapshot.transactions where row.date <= date {
            let day = calendar.startOfDay(for: row.date)
            if let current = known[row.accountID], day > current { known[row.accountID] = day }
        }
        guard let oldest = calendar.date(byAdding: .day, value: -Self.longestGap, to: today) else { return known }
        return known.mapValues { $0 < oldest ? today : $0 }
    }

    /// Schedules still running, each at the first charge the ledger hasn't had the chance to
    /// show: on or after the last day it has records for. That date is before today when the
    /// records are old. A charge the ledger should show and doesn't is left to `lapsedRecurring`.
    public func recurringSinceKnown(asOf date: Date, savingsOnly: Bool = false) -> [RecurringPayment] {
        let today = calendar.startOfDay(for: date)
        let known = knownThrough(asOf: date)
        let pending = snapshot.transactions.filter { $0.isPending && $0.amount < 0 }
        return schedules(asOf: date, savingsOnly: savingsOnly).compactMap { payment in
            let seen = known[payment.accountID] ?? today
            if payment.nextDate >= seen { return payment }
            // Expected by now and not in the records. Charges often post a few days late, so for `lateGrace`
            // days the charge is still owed: due today, or on the first day without records. After that it is
            // left to `lapsedRecurring`, which asks about it. A pending charge from the merchant has arrived.
            guard let overdue = calendar.dateComponents([.day], from: payment.nextDate, to: seen).day, overdue <= Self.lateGrace,
                  !pending.contains(where: {
                      $0.accountID == payment.accountID && $0.date >= payment.lastDate && $0.merchantMatchKey == payment.merchantKey
                  }) else { return nil }
            return payment.owed(on: min(today, calendar.date(byAdding: .day, value: 1, to: seen) ?? today))
        }
    }

    /// How many days late a recurring charge may be before it stops being counted as still to pay.
    public static let lateGrace = 5

    /// Schedules whose next charge is today or later, soonest first. Charges expected on days
    /// the ledger has no records for are taken to have happened.
    public func recurring(asOf date: Date) -> [RecurringPayment] {
        let today = calendar.startOfDay(for: date)
        return recurringSinceKnown(asOf: date).map { $0.advanced(to: today, calendar: calendar) }
            .sorted { ($0.nextDate, $0.merchant, $0.accountID) < ($1.nextDate, $1.merchant, $1.accountID) }
    }

    /// Yearly and quarterly charges due in the next `days` days. They are the ones people forget.
    public func renewals(asOf date: Date, within days: Int = 30) -> [RecurringPayment] {
        guard let end = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: date)) else { return [] }
        return recurring(asOf: date).filter { [.annually, .quarterly].contains($0.frequency) && $0.nextDate <= end }
    }

    /// Schedules whose expected charge is more than `grace` days overdue and no more than 90:
    /// a bill that hasn't arrived, or a subscription that stopped. A pending charge from the
    /// merchant counts as arrived. Overdue is counted to the last day the ledger has records
    /// for on that account, so an old statement doesn't make every bill since look unpaid.
    public func lapsedRecurring(asOf date: Date, grace: Int = 5) -> [RecurringLapse] {
        let known = knownThrough(asOf: date)
        let pending = snapshot.transactions.filter { $0.isPending && $0.amount < 0 }
        return schedules(asOf: date).compactMap { payment in
            let today = known[payment.accountID] ?? calendar.startOfDay(for: date)
            guard let cutoff = calendar.date(byAdding: .day, value: -grace, to: today), payment.nextDate < cutoff,
                  let overdue = calendar.dateComponents([.day], from: payment.nextDate, to: today).day, overdue <= 90,
                  !pending.contains(where: {
                      $0.accountID == payment.accountID && $0.date >= payment.lastDate && $0.merchantMatchKey == payment.merchantKey
                  }) else { return nil }
            var missed = 0
            var expected: Date? = payment.nextDate
            while let current = expected, current < cutoff, missed < 12 {
                missed += 1
                expected = payment.following(current, calendar: calendar)
            }
            return RecurringLapse(payment: payment, kind: missed >= 2 || overdue > 45 ? .stopped : .late, missed: missed, daysOverdue: overdue)
        }
    }

    /// Every schedule in the charges up to `date`, including ones whose next charge is overdue.
    func schedules(asOf date: Date, savingsOnly: Bool = false) -> [RecurringPayment] {
        struct Series: Hashable {
            let account: String
            let merchant: String
        }
        // Scheduled savings affect the source account forecast, but never a bill
        // list or an estimate of ordinary spending.
        let source = savingsOnly ? posted.filter { row in row.isSavingsMovement && accounts.first(where: { account in account.id == row.accountID })?.kind != .savings } : transactions
        let debits = source.filter { $0.amount < 0 && $0.date <= date && !$0.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let groups = Dictionary(grouping: debits) {
            Series(account: $0.accountID, merchant: $0.merchantMatchKey)
        }
        let results: [RecurringPayment] = groups.values.compactMap { group in
            schedule(from: Array(group.sorted { ($0.date, $0.id) < ($1.date, $1.id) }.suffix(4)))
        }
        return results.sorted { lhs, rhs in
            if lhs.nextDate != rhs.nextDate { return lhs.nextDate < rhs.nextDate }
            if lhs.merchant != rhs.merchant { return lhs.merchant < rhs.merchant }
            if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
            return lhs.merchantKey < rhs.merchantKey
        }
    }

    /// Reads a schedule from a merchant's latest charges, oldest first: twice a month from four,
    /// then any cadence from three, then a yearly charge from two.
    private func schedule(from rows: [LedgerTransaction]) -> RecurringPayment? {
        let days = rows.map { calendar.startOfDay(for: $0.date) }
        var found: (frequency: PaymentFrequency, pattern: BillingPattern, count: Int)?
        if days.count == 4, let pattern = twiceMonthly(days) {
            found = (.semimonthly, pattern, 4)
        } else if days.count >= 3, let (frequency, pattern) = cadence(for: Array(days.suffix(3))) {
            found = (frequency, pattern, 3)
        } else if days.count >= 2, let pattern = yearly(Array(days.suffix(2))) {
            found = (.annually, pattern, 2)
        }
        guard let found, let lastDay = days.last,
              let next = found.pattern.following(lastDay, frequency: found.frequency, calendar: calendar) else { return nil }
        let recent = rows.suffix(found.count)
        guard let last = recent.last, let previous = recent.dropLast().last else { return nil }
        // Shopping and dining frequently repeat without a bill. Require a
        // fixed price to classify discretionary purchases as a recurring charge.
        let amounts = recent.map { -$0.amount }
        guard let minimum = amounts.min(), let maximum = amounts.max(),
              // Two charges are thin evidence, so their prices must be closer.
              maximum <= minimum * (found.count == 2 ? 5 : 6) / 4 || Self.isPriceChange(Array(amounts)) else { return nil }
        let discretionary = ["shopping", "groceries", "dining", "restaurants", "travel"]
        if discretionary.contains(last.category.lowercased()), minimum != maximum { return nil }
        return RecurringPayment(merchantKey: last.merchantMatchKey, merchant: last.merchant,
                                category: last.isSavingsMovement ? "Savings" : last.category, accountID: last.accountID,
                                currency: currency, amount: -last.amount, previousAmount: -previous.amount,
                                nextDate: next, frequency: found.frequency, lastDate: lastDay, occurrences: found.count, pattern: found.pattern)
    }

    /// One steady price that became another, such as 10, 10, 16: a plan that went up, not purchases that vary.
    private static func isPriceChange(_ amounts: [Decimal]) -> Bool {
        guard amounts.count >= 3, let first = amounts.first, let last = amounts.last, max(first, last) <= min(first, last) * 3 else { return false }
        return zip(amounts, amounts.dropFirst()).count { $0 != $1 } == 1
    }

    /// Four charges on two fixed days of the month, such as the 1st and the 15th. Charges every
    /// two weeks on one weekday are left to `cadence`.
    private func twiceMonthly(_ dates: [Date]) -> BillingPattern? {
        let gaps = zip(dates, dates.dropFirst()).compactMap { calendar.dateComponents([.day], from: $0, to: $1).day }
        guard gaps.count == 3, gaps.allSatisfy((12...19).contains) else { return nil }
        let numbers = dates.map { calendar.component(.day, from: $0) }
        // A day past a short month's end posts on its last day, so the later number is the schedule's.
        let first = max(numbers[0], numbers[2]), second = max(numbers[1], numbers[3])
        func falls(_ index: Int, on number: Int) -> Bool {
            BillingPattern.day(number).dateInMonth(containing: dates[index], calendar: calendar) == dates[index]
        }
        guard first != second, falls(0, on: first), falls(2, on: first), falls(1, on: second), falls(3, on: second) else { return nil }
        if gaps.allSatisfy({ $0 == 14 }), Set(dates.map { calendar.component(.weekday, from: $0) }).count == 1 { return nil }
        return .semimonthly(min(first, second), max(first, second))
    }

    /// Two charges about a year apart.
    private func yearly(_ dates: [Date]) -> BillingPattern? {
        guard dates.count == 2, let gap = calendar.dateComponents([.day], from: dates[0], to: dates[1]).day,
              (358...372).contains(gap) else { return nil }
        return .day(calendar.component(.day, from: dates[1]))
    }

    private func cadence(for dates: [Date]) -> (PaymentFrequency, BillingPattern)? {
        let weekdays = dates.map { calendar.component(.weekday, from: $0) }
        let dayNumbers = dates.map { calendar.component(.day, from: $0) }.sorted()
        let pairs = zip(dates, dates.dropFirst())
        let gaps = pairs.compactMap { calendar.dateComponents([.day], from: $0, to: $1).day }
        for (frequency, range) in [(PaymentFrequency.weekly, 6...8), (.fortnightly, 13...15)] where gaps.allSatisfy(range.contains) {
            guard let weekday = weekdays.first(where: { candidate in weekdays.filter { $0 == candidate }.count >= 2 }) else { return nil }
            return (frequency, .weeklyAnchor(weekday))
        }
        let months = dates.compactMap { calendar.dateInterval(of: .month, for: $0)?.start }
        let monthGaps = zip(months, months.dropFirst()).compactMap { calendar.dateComponents([.month], from: $0, to: $1).month }
        let frequency: PaymentFrequency
        if monthGaps == [1, 1] && gaps.allSatisfy((25...36).contains) {
            frequency = .monthly
        } else if monthGaps == [3, 3] && gaps.allSatisfy((85...97).contains) {
            frequency = .quarterly
        } else if monthGaps == [12, 12] && gaps.allSatisfy((360...371).contains) {
            frequency = .annually
        } else { return nil }

        // Check fixed day first, including clipping the 29th–31st in short months.
        var patterns: [BillingPattern] = [.day(dayNumbers[2]), .lastBusinessDay]
        if Set(weekdays).count == 1 {
            patterns.append(.weekday(weekdays[0], ordinal: -1))
            patterns.append(.weekday(weekdays[0], ordinal: (dayNumbers[0] - 1) / 7 + 1))
        }
        if let match = patterns.first(where: { pattern in
            dates.allSatisfy { pattern.dateInMonth(containing: $0, calendar: calendar) == $0 }
        }) { return (frequency, match) }
        // A small posting delay is common. More variation needs an identifiable
        // weekday pattern before predicting a charge.
        guard dayNumbers[2] - dayNumbers[0] <= 3 else { return nil }
        return (frequency, .day(dayNumbers[1]))
    }
}
