import FinanceCore
import Foundation
import Testing

private let utc: Calendar = {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!
    return cal
}()

private func date(_ year: Int, _ month: Int, _ day: Int = 1) -> Date {
    utc.date(from: .init(year: year, month: month, day: day))!
}

@Test func fiveYearArchiveRetainsGapsSignedRefundsAndGenuineZeros() throws {
    let end = date(2024, 12, 15)
    let account = FinancialAccount(id: "a", name: "Card", institution: "Test", kind: .credit, currency: "USD", balance: -40, asOf: end)
    func row(_ id: String, _ day: Date, _ amount: Decimal, _ category: String, pending: Bool = false) -> LedgerTransaction {
        .init(id: id, accountID: "a", date: day, merchant: "Test merchant", amount: amount, category: category, isPending: pending)
    }
    let snapshot = LedgerSnapshot(accounts: [account], transactions: [
        row("first", date(2020, 1), 100, "Income"),
        row("returns", date(2022, 7), 42, "Shopping"),
        row("purchased", date(2022, 7), -15, "shopping"),
        row("income-reversal", date(2022, 7), -5, "Salary"),
        row("transfer", date(2022, 8), 600, "Credit Card Payment"),
        row("pending", date(2022, 9), -80, "Groceries", pending: true),
        row("purchase", date(2022, 10), -15, "Dining"),
        row("refund", date(2022, 10), 15, "Dining"),
        row("later", date(2024, 12, 30), -300, "Groceries")
    ])
    let history = LedgerAnalytics(snapshot: snapshot, calendar: utc).history(through: end)
    #expect(history.observedMonths == [date(2020, 1), date(2022, 7), date(2022, 8), date(2022, 10), date(2024, 12)])
    let months = history.months(ending: end, count: 60)
    #expect(months.count == 60 && months.first?.date == date(2020, 1))
    let july = try #require(months.first { $0.date == date(2022, 7) })
    #expect(july.income == -5 && july.spending == -27 && july.netCashFlow == 22)
    #expect(july.spending(in: " SHOPPING ") == -27 && july.spending(in: "Dining") == 0)
    let august = try #require(months.first { $0.date == date(2022, 8) })
    #expect(august.postedCount == 1 && august.transferCount == 1 && !august.hasCashActivity)
    #expect(august.income == nil && august.spending == nil && august.netCashFlow == nil)
    #expect(august.spending(in: "Dining") == nil)
    let october = try #require(months.first { $0.date == date(2022, 10) })
    #expect(october.hasCashActivity && october.netCashFlow == 0 && october.spending(in: "Dining") == 0)
    #expect(months.first { $0.date == date(2022, 9) }?.spending == nil)
    #expect(months.last?.netWorth == -40 && months.last?.netCashFlow == nil)
    #expect(history.months(ending: date(2020, 1), count: 12).last?.income == 100)
}

@Test func balancesRequireReportsForEachIncludedAccountInThatMonth() throws {
    let cutoff = date(2026, 4, 5)
    func account(_ id: String, _ code: String, amount: Decimal, asOf: Date) -> FinancialAccount {
        .init(id: id, name: id, institution: "Test", kind: .other, currency: code, balance: amount, asOf: asOf)
    }
    let accounts = [account("card", "usd", amount: -50, asOf: cutoff),
                    account("bank", "USD", amount: 750, asOf: date(2026, 5)),
                    account("euro", "EUR", amount: 300, asOf: date(2026, 2))]
    let balances: [AccountBalance] = [
        .init(accountID: "card", date: date(2026, 1, 4), amount: -100), .init(accountID: "card", date: date(2026, 1, 29), amount: -80),
        .init(accountID: "bank", date: date(2026, 1, 15), amount: 600), .init(accountID: "card", date: date(2026, 2, 2), amount: -75),
        .init(accountID: "card", date: cutoff, amount: -60), .init(accountID: "bank", date: date(2026, 4, 3), amount: 700)
    ]
    let snapshot = LedgerSnapshot(accounts: accounts, transactions: [.init(id: "eur", accountID: "euro", date: date(2026, 3), merchant: "Test", amount: -50, category: "Dining")], balances: balances)
    let points = LedgerAnalytics(snapshot: snapshot, calendar: utc).history(ending: cutoff, months: 4)
    #expect(points.map(\.netWorth) == [520, nil, nil, 650])
    #expect(points.map(\.balanceAccountCount) == [2, 1, 0, 2])
    #expect(points.allSatisfy { $0.accountCount == 2 && $0.postedCount == 0 })
}

@Test func archiveFindsMonthStartsAcrossMidnightDaylightSavingChanges() throws {
    // Asunción skipped midnight on October 1, 2023. Its September began at 00:00.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Asuncion"))
    let september = try #require(calendar.date(from: DateComponents(year: 2023, month: 9, day: 12)))
    let october = try #require(calendar.date(from: DateComponents(year: 2023, month: 10, day: 12)))
    let account = FinancialAccount(id: "a", name: "Checking", institution: "Test", kind: .checking, currency: "USD", balance: 4, asOf: october)
    let posting = LedgerTransaction(id: "t", accountID: account.id, date: september, merchant: "Test", amount: 4, category: "Income")
    let points = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account], transactions: [posting]), calendar: calendar)
        .history(ending: october, months: 2)
    #expect(points.map(\.income) == [4, nil])
    #expect(points.map(\.netWorth) == [nil, 4])
}

@Test func priorYearComparisonRequiresTheSameAccountsToHavePosted() throws {
    let cutoff = date(2024, 3)
    let accounts = ["a", "b"].map {
        FinancialAccount(id: $0, name: $0, institution: "Test", kind: .checking, currency: "USD", balance: 0, asOf: cutoff)
    }
    func salary(_ year: Int, _ month: Int, _ id: String, _ amount: Decimal) -> LedgerTransaction {
        .init(id: "\(year)-\(month)-\(id)", accountID: id, date: date(year, month), merchant: "Employer", amount: amount, category: "Income")
    }
    let rows = [salary(2023, 1, "a", 800), salary(2024, 1, "a", 960),
                salary(2023, 2, "a", 500), salary(2024, 2, "b", 500)]
    let archive = LedgerAnalytics(snapshot: .init(accounts: accounts, transactions: rows), calendar: utc).history(through: cutoff)
    let points = archive.months(ending: cutoff, count: 3)
    let january = try #require(archive.priorYear(for: points[0].date))
    #expect(january.date == date(2023, 1) && points[0].hasSamePostingScope(as: january))
    #expect(points[0].netCashFlow == 960 && january.netCashFlow == 800)
    let february = try #require(archive.priorYear(for: points[1].date))
    #expect(!points[1].hasSamePostingScope(as: february))
    #expect(archive.priorYear(for: points[2].date) == nil)
}
