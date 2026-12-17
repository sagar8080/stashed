import Foundation
import Testing
@testable import FinanceIntelligence

/// Dates named in a question are worked out in code, so a model's arithmetic never decides them.
@Suite struct QuestionDatesTests {
    let calendar = Calendar(identifier: .gregorian)
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { calendar.date(from: DateComponents(year: y, month: m, day: d))! }
    var today: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 23, minute: 59))! }

    func range(_ question: String, on date: Date? = nil) -> QuestionDates.Range? {
        QuestionDates.resolve(question, today: date ?? today, calendar: calendar)
    }


    @Test func aYearGivenOnceCoversBothMonthsOfARange() {
        let asked = day(2026, 12, 15)
        #expect(range("Spending from January to March 2025", on: asked) == .init(start: day(2025, 1, 1), end: day(2025, 4, 1)))
        #expect(range("between November and February 2026", on: asked) == .init(start: day(2025, 11, 1), end: day(2026, 3, 1)))
    }

    @Test func readsDaysWeeksCountsAndWholeYears() {
        let asked = day(2026, 12, 15)   // a Tuesday
        #expect(range("What did I spend yesterday?", on: asked) == .init(start: day(2026, 12, 14), end: day(2026, 12, 15)))
        #expect(range("Dining in the last 3 months", on: asked) == .init(start: day(2026, 9, 16), end: day(2026, 12, 16)))
        #expect(range("past 10 days", on: asked) == .init(start: day(2026, 12, 6), end: day(2026, 12, 16)))
        #expect(range("How much did I spend in 2025?", on: asked) == .init(start: day(2025, 1, 1), end: day(2026, 1, 1)))
        #expect(range("Income in 2026", on: asked) == .init(start: day(2026, 1, 1), end: day(2026, 12, 16)))
    }

    @Test func readsRelativePeriods() {
        #expect(range("How much did I spend on Housing last month?") == .init(start: day(2026, 10, 1), end: day(2026, 11, 1)))
        #expect(range("What did I spend this month?") == .init(start: day(2026, 11, 1), end: day(2026, 12, 1)))
        #expect(range("How much did I spend each month this year?") == .init(start: day(2026, 1, 1), end: day(2026, 12, 1)))
        #expect(range("Income last year") == .init(start: day(2025, 1, 1), end: day(2026, 1, 1)))
        #expect(range("last month", on: day(2026, 1, 15)) == .init(start: day(2025, 12, 1), end: day(2026, 1, 1)))
    }

    @Test func readsNamedMonths() {
        #expect(range("How much did I spend on coffee since September?") == .init(start: day(2026, 9, 1), end: nil))
        #expect(range("Groceries in October") == .init(start: day(2026, 10, 1), end: day(2026, 11, 1)))
        #expect(range("Dining in December") == .init(start: day(2025, 12, 1), end: day(2026, 1, 1)))
        #expect(range("Largest purchases in Sept 2025?") == .init(start: day(2025, 9, 1), end: day(2025, 10, 1)))
        #expect(range("What about March 2025") == .init(start: day(2025, 3, 1), end: day(2025, 4, 1)))
        #expect(range("Spending from September to November") == .init(start: day(2026, 9, 1), end: day(2026, 12, 1)))
        #expect(range("between November and February", on: day(2027, 3, 2)) == .init(start: day(2026, 11, 1), end: day(2027, 3, 1)))
    }

    @Test func leavesTheRestToTheReading() {
        #expect(range("How much did I spend at Philz?") == nil)
        #expect(range("May I see my largest purchases?") == nil)
        #expect(range("Show 2026 spending on travel") == nil)
    }
}

/// A model that lists categories instead of choosing them doesn't narrow the search.
@Suite struct ListedCategoryTests {
    @Test func keepsOnlyNamedCategoriesPastTwo() {
        var listed = LedgerQuestion(intent: .spending, categories: ["Groceries", "Dining", "Subscriptions", "Travel", "Health"])
        listed.keepNamedCategories(from: "How much did I spend each month this year?")
        #expect(listed.categories.isEmpty)
        var named = LedgerQuestion(intent: .spending, categories: ["Groceries", "Dining", "Travel"])
        named.keepNamedCategories(from: "Groceries and dining this year, and my subscription")
        #expect(named.categories == ["Groceries", "Dining"])
        var chosen = LedgerQuestion(intent: .spending, categories: ["Dining"])
        chosen.keepNamedCategories(from: "How much did I spend on coffee?")
        #expect(chosen.categories == ["Dining"])
    }
}
