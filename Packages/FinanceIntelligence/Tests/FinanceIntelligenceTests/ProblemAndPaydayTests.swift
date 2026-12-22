import Foundation
import Testing
import FinanceCore
@testable import FinanceIntelligence

/// The rules behind "Watch for problems" and "Until payday", on small ledgers built by hand.
@Suite struct ProblemAndPaydayTests {
    let calendar = Calendar(identifier: .gregorian)
    var today: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12))! }

    func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }

    func row(_ id: String, _ offset: Int, _ merchant: String, _ amount: Decimal, _ category: String = "Shopping",
             account: String = "chk", pending: Bool = false) -> LedgerTransaction {
        LedgerTransaction(id: id, accountID: account, date: day(offset), merchant: merchant, amount: amount, category: category, isPending: pending)
    }

    func ledger(_ rows: [LedgerTransaction], balance: Decimal = 1000) -> LedgerSnapshot {
        LedgerSnapshot(accounts: [.init(id: "chk", name: "Everyday Checking", institution: "Bank", kind: .checking, currency: "USD",
                                        balance: balance, asOf: today)],
                       transactions: rows)
    }

    func problems(_ rows: [LedgerTransaction]) -> [PossibleProblem] {
        ProblemFinder.find(in: ledger(rows), recurring: [], asOf: today, calendar: calendar)
    }

    @Test func flagsTheSameChargeTwiceButNotAHabitOrARefund() {
        let found = problems([
            row("t1", -3, "TARGET 00012345", -54.20), row("t2", -2, "TARGET 00012345", -54.20),
            // A daily coffee at the same price is a habit.
            row("c1", -9, "BLUE BOTTLE", -5.5, "Dining"), row("c2", -8, "BLUE BOTTLE", -5.5, "Dining"),
            row("c3", -7, "BLUE BOTTLE", -5.5, "Dining"), row("c4", -6, "BLUE BOTTLE", -5.5, "Dining"),
            // Charged twice, then refunded.
            row("b1", -5, "BEST BUY", -230, "Electronics"), row("b2", -5, "BEST BUY", -230, "Electronics"), row("b3", -1, "BEST BUY", 230, "Electronics"),
            // A pending row and its posted twin aren't two charges.
            row("p1", -1, "UNIQLO", -60, pending: true), row("p2", -1, "UNIQLO", -60),
        ])
        #expect(found.map(\.kind) == [.duplicate])
        #expect(found.first?.evidence.map(\.id) == ["t2", "t1"])
        #expect(found.first?.detail.contains("$54.20 from Target on Everyday Checking, a day apart") == true)
        #expect(found.first?.subject == "Target" && found.first?.brief == "Two charges of $54.20, a day apart")
        #expect(found.first?.mute.name == "possible duplicates from Target")
    }

    @Test func flagsATrialThatTurnedPaid() {
        let found = problems([row("s1", -40, "SPOTIFY P1234", 0), row("s2", -10, "SPOTIFY P1234", -11.99),
                              row("h1", -40, "HULU", -1), row("h2", -2, "HULU", -17.99)])
        #expect(found.map(\.kind) == [.trialEnded])
        #expect(found.first?.evidence.map(\.id) == ["s2", "s1"])
    }

    @Test func flagsAnUnusualFirstChargeOnlyWithEnoughHistory() {
        var rows = (1...6).map { row("u\($0)", -100 - $0, "SHOP \($0)", -40) }
        rows.append(row("big", -4, "BWL SERVICES", -640))
        rows.append(row("small", -3, "NEW SHOP", -45))
        let found = problems(rows)
        #expect(found.map(\.kind) == [.unusualCharge])
        #expect(found.first?.detail.contains("about 16 times your usual Shopping charge of $40.00") == true)
        #expect(found.first?.brief == "First charge, ~16× your usual Shopping")
        // A first charge can't repeat at the same merchant, so muting covers the category.
        #expect(found.first?.mute.name == "unusual Shopping charges")
        // Five earlier charges are needed.
        #expect(problems(Array(rows.suffix(6))).isEmpty)
    }

    @Test func totalsFeesAndInterestByMonth() {
        let found = problems([row("f1", -1, "OVERDRAFT FEE", -35, "Other"), row("f2", -2, "MONTHLY SERVICE CHARGE", -12, "Other"),
                              row("f3", -2, "Interest charged", -3.5, "Interest"), row("i1", -2, "INTEREST PAYMENT", 2, "Income")])
        #expect(found.map(\.kind) == [.fees])
        #expect(found.first?.detail.hasPrefix("$50.50 across 3 charges") == true)
        #expect(found.first?.subject == "Fees and interest" && found.first?.mute.key == "fees")
    }

    @Test func forecastsTheLowestPointBeforePayday() throws {
        var rows: [LedgerTransaction] = []
        // Paid every two weeks; next pay is in 5 days.
        for (index, offset) in [-51, -37, -23, -9].enumerated() {
            rows.append(row("pay\(index)", offset, "ACME CORP PAYROLL", 2000, "Income"))
        }
        // 13 weeks of $70 a week in spending, then a rent bill that repeats monthly.
        for week in 0..<13 { rows.append(row("w\(week)", -1 - week * 7, "GROCER", -70, "Groceries")) }
        rows.append(row("old", -120, "GROCER", -70, "Groceries"))
        let snapshot = ledger(rows, balance: 1500)
        let pay = PaydayForecaster.income(in: snapshot, asOf: today, calendar: calendar)
        #expect(pay.count == 1)
        #expect(pay.first?.interval == 14)
        #expect(pay.first?.nextDate == calendar.startOfDay(for: day(5)))

        let forecast = try #require(PaydayForecaster.forecasts(snapshot: snapshot, bills: [], asOf: today, calendar: calendar).first)
        #expect(forecast.days == 5)
        #expect(forecast.dailySpending == 10...10)
        #expect(forecast.lowest == 1450...1450)
    }

    @Test func noForecastWithoutPayOrHistory() {
        let rows = [row("a", -10, "REFUND", 40, "Income"), row("b", -5, "GROCER", -20, "Groceries")]
        #expect(PaydayForecaster.forecasts(snapshot: ledger(rows), bills: [], asOf: today, calendar: calendar).isEmpty)
    }
}

extension ProblemAndPaydayTests {
    @Test func calendarPayrollKeepsAnUnmatchedOccurrenceAndClearsOnPosting() {
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day))!
        }
        func postings(_ dates: [Date]) -> [LedgerTransaction] {
            dates.enumerated().map { i, date in
                LedgerTransaction(id: "\(i)", accountID: "chk", date: date, merchant: "Example Payroll",
                                  amount: Decimal(250 + i), category: "Salary")
            }
        }
        var dates = [date(2026, 10, 15), date(2026, 10, 30), date(2026, 11, 13), date(2026, 11, 30)]
        let now = date(2026, 12, 16)
        let missing = PaydayForecaster.missedPay(in: ledger(postings(dates)), asOf: now, calendar: calendar)
        #expect(missing.map(\.day) == [date(2026, 12, 15)])
        dates.append(date(2026, 12, 30))
        #expect(PaydayForecaster.missedPay(in: ledger(postings(dates)), asOf: date(2027, 1, 2), calendar: calendar).first?.day == date(2026, 12, 15))
        dates.append(date(2026, 12, 15))
        #expect(PaydayForecaster.missedPay(in: ledger(postings(dates)), asOf: now, calendar: calendar).isEmpty)
        let winter = postings([date(2023, 12, 15), date(2023, 12, 30), date(2024, 1, 15), date(2024, 1, 30), date(2024, 2, 15)])
        #expect(PaydayForecaster.missedPay(in: ledger(winter), asOf: date(2024, 3, 1), calendar: calendar).first?.day == date(2024, 2, 29))
        #expect(PaydayForecaster.missedPay(in: ledger(winter), asOf: date(2024, 3, 1), calendar: calendar,
                                           holidays: [date(2024, 2, 29)]).isEmpty)
    }

    @Test func biweeklyPayUsesWeeks() {
        let rows = [-57, -43, -29, -15].map { row(String($0), $0, "Example Payroll", 200, "Salary") }
        let missing = PaydayForecaster.missedPay(in: ledger(rows), asOf: today, calendar: calendar)
        #expect(missing.map(\.day) == [calendar.startOfDay(for: day(-1))])
    }
}

extension ProblemAndPaydayTests {
    @Test func reserveBankCalendarDistinguishesSaturdayAndSundayClosures() {
        let days = PaydayForecaster.usBankHolidays(around: today, calendar: calendar)
        #expect(days.contains(calendar.date(from: DateComponents(year: 2026, month: 5, day: 25))!))
        #expect(days.contains(calendar.date(from: DateComponents(year: 2026, month: 11, day: 26))!))
        #expect(!days.contains(calendar.date(from: DateComponents(year: 2026, month: 7, day: 3))!))
        #expect(days.contains(calendar.date(from: DateComponents(year: 2027, month: 7, day: 5))!))
    }
}
