import Foundation

/// The dates people name in a question, worked out in code. A small model gets them wrong
/// often enough to matter: Qwen3 4B read "last month", asked on 30 November 2026, as
/// September 2025. When a phrase here matches, its dates replace the model's.
public enum QuestionDates {
    /// `start` is the first day included; `end` is the day after the last one, or nil for "up to now".
    public struct Range: Equatable, Sendable {
        public let start: Date
        public let end: Date?
    }

    public static func resolve(_ question: String, today: Date, calendar: Calendar = .current) -> Range? {
        let text = " " + question.lowercased().replacingOccurrences(of: #"[^a-z0-9 ]"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ") + " "
        let thisMonth = calendar.dateInterval(of: .month, for: today)!.start
        let thisYear = calendar.dateInterval(of: .year, for: today)!.start
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today))!

        // From one month to another: "from September to November", "between May and July 2026".
        if let match = first(#" (?:from|between) (\#(monthPattern))(?: (\d{4}))? (?:to|and|through|until|till) (\#(monthPattern))(?: (\d{4}))? "#, in: text),
           var first = month(match[1], year: match[2], today: today, calendar: calendar),
           var last = month(match[3], year: match[4], today: today, calendar: calendar) {
            // A year given once, at the end, is the year of both months; the range then runs up to it.
            if match[2] == nil, match[4] != nil, let named = month(match[1], year: match[4], today: today, calendar: calendar) {
                first = named > last ? calendar.date(byAdding: .year, value: -1, to: named)! : named
            }
            if last < first, match[4] == nil { last = calendar.date(byAdding: .year, value: 1, to: last)! }
            if last >= first { return Range(start: first, end: calendar.date(byAdding: .month, value: 1, to: last)) }
        }
        if text.contains(" last month ") || text.contains(" previous month ") {
            return Range(start: calendar.date(byAdding: .month, value: -1, to: thisMonth)!, end: thisMonth)
        }
        if text.contains(" this month ") || text.contains(" so far this month ") {
            return Range(start: thisMonth, end: tomorrow)
        }
        if text.contains(" last year ") || text.contains(" previous year ") {
            return Range(start: calendar.date(byAdding: .year, value: -1, to: thisYear)!, end: thisYear)
        }
        if text.contains(" this year ") || text.contains(" year to date ") || text.contains(" ytd ") {
            return Range(start: thisYear, end: tomorrow)
        }
        // Days and weeks, and a count of them: worked out here, since a model's date arithmetic is not trusted.
        let startOfToday = calendar.startOfDay(for: today)
        if text.contains(" yesterday ") {
            return Range(start: calendar.date(byAdding: .day, value: -1, to: startOfToday)!, end: startOfToday)
        }
        if text.contains(" today ") { return Range(start: startOfToday, end: tomorrow) }
        if let week = calendar.dateInterval(of: .weekOfYear, for: today)?.start {
            if text.contains(" last week ") || text.contains(" previous week ") {
                return Range(start: calendar.date(byAdding: .day, value: -7, to: week)!, end: week)
            }
            if text.contains(" this week ") { return Range(start: week, end: tomorrow) }
        }
        // "The last 3 months" is the three months up to today, and the answer names both days.
        if let match = first(#" (?:last|past) (\d{1,3}) (day|week|month|year)s? "#, in: text), let count = match[1].flatMap({ Int($0) }), count > 0 {
            let unit: Calendar.Component = match[2] == "day" ? .day : match[2] == "week" ? .weekOfYear : match[2] == "month" ? .month : .year
            if let start = calendar.date(byAdding: unit, value: -count, to: tomorrow) { return Range(start: start, end: tomorrow) }
        }
        // A whole year: "in 2025".
        if let match = first(#" (?:in|during|for|of|over) (\d{4}) "#, in: text), let year = match[1].flatMap({ Int($0) }), (1900...2200).contains(year),
           let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) {
            return Range(start: start, end: min(calendar.date(byAdding: .year, value: 1, to: start)!, max(tomorrow, start)))
        }
        // Since a month: "since September", "since March 2025".
        if let match = first(#" since (\#(monthPattern))(?: (\d{4}))? "#, in: text),
           let start = month(match[1], year: match[2], today: today, calendar: calendar) {
            return Range(start: start, end: nil)
        }
        // One month: "in October", "for May 2026", "October 2025".
        if let match = first(#" (?:in|during|for|over|of) (\#(monthPattern))(?: (\d{4}))? "#, in: text) ?? first(#" (\#(monthPattern)) (\d{4}) "#, in: text),
           let start = month(match[1], year: match[2], today: today, calendar: calendar) {
            return Range(start: start, end: calendar.date(byAdding: .month, value: 1, to: start))
        }
        return nil
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let short = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"]
    private static var monthPattern: String { (months + short).sorted { $0.count > $1.count }.joined(separator: "|") }

    /// The first day of the month named, in `year` when given, else the most recent one up to today.
    private static func month(_ name: String?, year: String?, today: Date, calendar: Calendar) -> Date? {
        guard let name, let index = months.firstIndex(where: { $0.hasPrefix(name.prefix(3)) }) else { return nil }
        let now = calendar.dateComponents([.year, .month], from: today)
        var components = DateComponents(year: now.year, month: index + 1, day: 1)
        if let year, let value = Int(year), (1900...2200).contains(value) {
            components.year = value
        } else if index + 1 > now.month! {
            components.year = now.year! - 1
        }
        return calendar.date(from: components)
    }

    /// The capture groups of the first match, nil for a group that took part in no match.
    private static func first(_ pattern: String, in text: String) -> [String?]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Swift.Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
