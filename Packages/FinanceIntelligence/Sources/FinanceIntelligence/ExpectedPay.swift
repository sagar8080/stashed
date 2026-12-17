import Foundation
import FinanceCore

/// Local evidence only. Never insert an expectation in the ledger.
public struct ExpectedPay: Sendable, Equatable {
    public let account: String
    public let payer: String
    public let day: Date
    public let window: Range<Date>
    public let canCheckHistory: Bool
}

extension PaydayForecaster {
    /// Compare against occurrences, including the previous one even when a later
    /// payment has arrived. No amount equality assumption for bonuses or split pay.
    public static func missedPay(in snapshot: LedgerSnapshot, asOf now: Date, calendar c: Calendar = .current,
                                 holidays: Set<Date> = []) -> [ExpectedPay] {
        let today = c.startOfDay(for: now)
        func move(_ date: Date, _ days: Int) -> Date { c.date(byAdding: .day, value: days, to: date) ?? date }
        func distance(_ a: Date, _ b: Date) -> Int { c.dateComponents([.day], from: a, to: b).day ?? 999 }
        func workday(_ date: Date, direction: Int) -> Date {
            var d = date
            for _ in 0..<6 where c.isDateInWeekend(d) || holidays.contains(d) { d = move(d, direction) }
            return d
        }
        let start = move(today, -190)
        let credits = snapshot.transactions.filter {
            $0.amount > 0 && !$0.isPending && $0.transferPeer == nil && $0.splitParentID == nil &&
            $0.date >= start && $0.date < move(today, 1) && $0.contributesToEarningsOrSpending && isPay($0)
        }
        let streams = Dictionary(grouping: credits) { "\($0.accountID.utf8.count):\($0.accountID)" + $0.merchantMatchKey }
        var result = [ExpectedPay]()
        for rows in streams.values {
            guard let first = rows.first, !first.merchantMatchKey.isEmpty else { continue }
            let dates = Set(rows.map { c.startOfDay(for: $0.date) }).sorted()
            guard dates.count >= 4, let last = dates.last, last >= move(today, -60) else { continue }
            let recent = Array(dates.suffix(8))
            let gaps = zip(recent, recent.dropFirst()).map(distance)
            let anchors = [15, 30]
            var candidates = [(score: Int, days: [Date])]()
            // Fixed weeks must not drift when a calendar month changes length.
            for interval in [7, 14] {
                let days = (-8...6).map { move(last, $0 * interval) }
                if gaps.allSatisfy({ abs($0 - interval) <= 2 || abs($0 - interval * 2) <= 2 }) {
                    candidates.append((0, days))
                }
            }
            let month = c.dateInterval(of: .month, for: today)?.start ?? today
            let numbers = recent.map { c.component(.day, from: $0) }
            let schedules = [anchors, [1, 15], [15, 31], [numbers.max() ?? 1]]
            for schedule in schedules {
                var days = [Date]()
                for offset in -7...1 {
                    guard let base = c.date(byAdding: .month, value: offset, to: month),
                          let length = c.range(of: .day, in: .month, for: base)?.count else { continue }
                    for number in schedule { days.append(move(base, min(number, length) - 1)) }
                }
                candidates.append((0, days))
            }
            var best: (score: Int, days: [Date], indices: [Int], shift: Int)?
            for candidate in candidates {
                let days = candidate.days
                var indices = [Int](), shifts = [Int](), score = 0
                for date in recent {
                    guard let index = days.firstIndex(where: { abs(distance($0, date)) <= 3 }) else { continue }
                    let offset = distance(days[index], date)
                    guard abs(offset) <= 1 || workday(days[index], direction: offset.signum()) == date else { continue }
                    indices.append(index)
                    shifts.append(offset)
                    score += abs(offset)
                }
                guard indices.count == recent.count, Set(indices).count == indices.count,
                      let a = indices.first, let b = indices.last, b - a <= indices.count,
                      score < best?.score ?? Int.max else { continue }
                let shift = shifts.filter { $0 < 0 }.count >= 2 ? -1 : 1
                best = (score, days, indices, shift)
            }
            guard let best, let begin = best.indices.first else { continue }
            for index in best.days.indices where index >= begin + 3 && !best.indices.contains(index) {
                let day = best.days[index]
                guard day <= today, day >= move(today, -32) else { continue }
                let early = workday(day, direction: -1), late = workday(day, direction: 1)
                let window = workday(move(early, -1), direction: -1)..<move(workday(move(late, 1), direction: 1), 1)
                let expected = best.shift < 0 ? early : late
                guard today > expected, !dates.contains(where: window.contains) else { continue }
                // Descriptor changes and additional employers make this ambiguous.
                let ambiguous = credits.contains { $0.accountID == first.accountID && window.contains($0.date) }
                guard !ambiguous else { continue }
                result.append(ExpectedPay(account: first.accountID, payer: first.merchantMatchKey, day: day, window: window,
                                          canCheckHistory: today >= late && best.indices.count >= 4))
                break
            }
        }
        return result.sorted { ($0.day, $0.account) < ($1.day, $1.account) }
    }
}

extension PaydayForecaster {
    /// The built-in Link configuration is US-only. Use Reserve Bank closures as
    /// a grace period, never as proof of when a particular employer pays.
    /// https://www.frbservices.org/about/holiday-schedules/
    public static func usBankHolidays(around date: Date, calendar: Calendar = .current) -> Set<Date> {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = calendar.timeZone
        let center = c.component(.year, from: date)
        var holidays = Set<Date>()
        for year in (center - 1)...(center + 1) {
            for (month, day) in [(1, 1), (6, 19), (7, 4), (11, 11), (12, 25)] {
                guard let d = c.date(from: DateComponents(year: year, month: month, day: day)) else { continue }
                holidays.insert(d)
                if c.component(.weekday, from: d) == 1, let monday = c.date(byAdding: .day, value: 1, to: d) {
                    holidays.insert(monday)
                }
            }
            for (month, weekday, ordinal) in [(1, 2, 3), (2, 2, 3), (5, 2, -1), (9, 2, 1), (10, 2, 2), (11, 5, 4)] {
                if let d = c.date(from: DateComponents(year: year, month: month, weekday: weekday, weekdayOrdinal: ordinal)) {
                    holidays.insert(d)
                }
            }
        }
        return holidays
    }
}
