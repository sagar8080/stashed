import Foundation

public enum PaymentFrequency: String, Codable, Sendable {
    case weekly, fortnightly, monthly, annually
}

private enum BillingPattern: Sendable, Equatable {
    case day(Int)
    case weekday(Int, ordinal: Int)
    case lastBusinessDay
    case weeklyAnchor(Int)

    func following(_ date: Date, frequency: PaymentFrequency, calendar: Calendar) -> Date? {
        if frequency == .weekly || frequency == .fortnightly {
            let days = frequency == .weekly ? 7 : 14
            guard let target = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
            guard case .weeklyAnchor(let weekday) = self else { return target }
            let delta = (weekday - calendar.component(.weekday, from: target) + 10) % 7 - 3
            return calendar.date(byAdding: .day, value: delta, to: target)
        }
        let increment: Calendar.Component = frequency == .monthly ? .month : .year
        guard let target = calendar.date(byAdding: increment, value: 1, to: date) else { return nil }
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
        case .weeklyAnchor: return nil
        }
    }
}

public struct RecurringPayment: Identifiable, Sendable, Equatable {
    /// Stable while the bank's descriptor changes: account plus the merchant's grouping key.
    public var id: String { "\(accountID.utf8.count):" + accountID + merchantKey }
    public var merchantKey: String { MerchantName.key(merchant) }
    /// The merchant as people read it, without the bank's reference numbers and location.
    public var merchantName: String { MerchantName.display(merchant) }
    public let merchant: String
    public let category: String
    public let accountID: String
    public let currency: String
    public let amount: Decimal
    public let previousAmount: Decimal
    public let nextDate: Date
    public let frequency: PaymentFrequency
    fileprivate let pattern: BillingPattern

    public func following(_ date: Date, calendar: Calendar = .current) -> Date? {
        pattern.following(date, frequency: frequency, calendar: calendar)
    }
}

extension LedgerAnalytics {
    public func recurring(asOf date: Date) -> [RecurringPayment] {
        struct Series: Hashable {
            let account: String
            let merchant: String
        }
        let debits = transactions.filter { $0.amount < 0 && $0.date <= date && !$0.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let groups = Dictionary(grouping: debits) {
            Series(account: $0.accountID, merchant: MerchantName.key($0.merchant))
        }
        let today = calendar.startOfDay(for: date)
        let results: [RecurringPayment] = groups.values.compactMap { group in
            let recent = group.sorted { $0.date < $1.date }.suffix(3)
            guard recent.count == 3, let last = recent.last, let previous = recent.dropLast().last else { return nil }
            let dates = recent.map { calendar.startOfDay(for: $0.date) }
            guard let (frequency, pattern) = cadence(for: dates),
                  let next = pattern.following(dates[2], frequency: frequency, calendar: calendar),
                  next >= today else { return nil }
            // Shopping and dining frequently repeat without a bill. Require a
            // fixed price to classify discretionary purchases as a recurring charge.
            let amounts = recent.map { -$0.amount }
            guard let minimum = amounts.min(), let maximum = amounts.max(), maximum <= minimum * 3 / 2 else { return nil }
            let discretionary = ["shopping", "groceries", "dining", "restaurants", "travel"]
            if discretionary.contains(last.category.lowercased()), minimum != maximum { return nil }
            return RecurringPayment(merchant: last.merchant, category: last.category, accountID: last.accountID,
                                    currency: currency, amount: -last.amount, previousAmount: -previous.amount,
                                    nextDate: next, frequency: frequency, pattern: pattern)
        }
        return results.sorted { lhs, rhs in
            if lhs.nextDate != rhs.nextDate { return lhs.nextDate < rhs.nextDate }
            if lhs.merchant != rhs.merchant { return lhs.merchant < rhs.merchant }
            return lhs.accountID < rhs.accountID
        }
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
