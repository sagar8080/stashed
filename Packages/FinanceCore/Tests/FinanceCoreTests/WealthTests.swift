import FinanceCore
import Testing
import Foundation

@Suite struct WealthTests {
    @Test func noGuessedReceiptLinesOrPaymentData() throws {
        #expect(ReceiptParser.parse(lines: ["Item 1.99", "Total 2.00"]).items == nil)
        #expect(ReceiptParser.parse(lines: ["VISA 4.00", "Total 4.00"]).items == nil)
        let legacy = try JSONDecoder().decode(Receipt.self, from: Data(#"{"total":3.50}"#.utf8))
        #expect(legacy.items == nil)
    }

    @Test func amountsRoundOnceAndReportedValueWins() throws {
        let item = try #require(Position(id: "p", accountID: "a", symbol: "Fund", currency: "USD",
                                        units: 3, price: 1.125, basis: 4, date: .now))
        #expect(item.value == Decimal(string: "3.38"))
        #expect(item.gain == Decimal(string: "-0.62"))
        let quote = try #require(Position(id: "p", accountID: "a", symbol: "Fund", currency: "JPY",
                                         units: 3, price: 2.25, basis: nil, date: .now, reported: 8))
        #expect(quote.value == 8 && quote.gain == nil && quote.linked)
    }

    @Test func deterministicPathsAndWithdrawalBoundary() throws {
        var input = RetirementScenario()
        input.years = 1
        input.retirementYears = 1
        input.contribution = 0
        input.spending = 100
        input.growth = 0
        input.volatility = 0
        let success = try #require(try input.simulate(start: 1200))
        #expect(success.successes == success.trials)
        #expect(success.path.last?.middle == 0)
        let failure = try #require(try input.simulate(start: 1199.99))
        #expect(failure.successes == 0)
        input.volatility = 20
        let a = try input.simulate(start: 1200)
        let b = try input.simulate(start: 1200)
        #expect(a == b)
        input.spending = 0
        let invalid = try input.simulate(start: 1000)
        #expect(invalid == nil)
    }

    @Test func windowsUseCalendarDaysAndNetRefunds() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 20)))
        func row(_ days: Int, _ amount: Decimal, _ category: String, pending: Bool = false) -> LedgerTransaction {
            LedgerTransaction(id: UUID().uuidString, accountID: "cash",
                              date: calendar.date(byAdding: .day, value: -days, to: now)!,
                              merchant: "Shop", amount: amount, category: category, isPending: pending)
        }
        let rows = [row(0,-93,"Dining"), row(1,3,"Dining"), row(30,-2,"Dining"),
                    row(2,400,"Salary"), row(0,-250,"Transfer"), row(1,-8,"Dining",pending:true), row(-1,-250,"Dining")]
        let sparse = SpendingWindow.measure(rows + [row(400,-1,"Dining")], through: now, calendar: calendar)
        #expect(sparse.allSatisfy { $0.daily == nil })
        let report = SpendingWindow.measure(rows, through: now, calendar: calendar, evidence: [
            StatementInterval(accountID: "cash", firstDay: row(29,-1,"Dining").date, lastDay: now)])
        #expect(report[0].daily == 3 && report[0].income == 400)
        #expect(report[1].daily == nil && report[1].spending == 92)
        #expect(report[2].daily == nil)
    }
}

@Test func coverageRequiresEveryAccountAndRespectsGaps() {
    let cal = Calendar(identifier:.gregorian), today = Date()
    func day(_ n:Int) -> Date { cal.date(byAdding:.day,value: -n,to: today)! }
    let accts = ["a","b"].map { FinancialAccount(id:$0,name:$0,institution:"",kind:.checking,currency:"USD",balance:100,asOf:today) }
    let row = LedgerTransaction(id:"x",accountID:"a",date:today,merchant:"A",amount:-90,category:"Dining")
    var data = LedgerSnapshot(accounts:accts,transactions:[row])
    data.statementIntervals = [.init(accountID:"a",firstDay:day(120),lastDay:today)]
    let engine = LedgerAnalytics(snapshot:data,calendar:cal)
    let stale = StatementInterval(accountID:"b",firstDay:day(100),lastDay:day(1))
    #expect(engine.spendingWindows(through:today,feeds:[stale])[1].daily == nil)
    let series = engine.spendingHistory(through:today,feeds:[stale,.init(accountID:"b",firstDay:today,lastDay:today)],samples:2)
    #expect(series[0].window(90)?.daily == 0)
    #expect(series[1].window(90)?.daily == 1)
    #expect(series[1].window(90)?.usesBankHistory == true)
    #expect(series[1].window(365)?.daily == nil)
}

@Test func waterfallUsesAccountReportDatesAndReconciles() {
    let cal = Calendar.current, end = Date()
    let first = cal.dateInterval(of:.month,for:end)!.start
    let start = first.addingTimeInterval(-3600)
    let account = FinancialAccount(id:"a",name:"Cash",institution:"",kind:.checking,currency:"USD",balance:93,asOf:first)
    let rows = [-7200.0,-1800,1].map { LedgerTransaction(id:String($0),accountID:"a",date:first.addingTimeInterval($0),merchant:"A",amount:-10,category:"Dining") }
    let data = LedgerSnapshot(accounts:[account],transactions:rows,balances:[.init(accountID:"a",date:start,amount:100)])
    let steps = LedgerAnalytics(snapshot:data).worthMovement(through:end)
    #expect(steps.first(where:{$0.id=="Expenses"})?.amount == -10)
    #expect(steps.dropLast().reduce(Decimal.zero){$0+$1.amount} == steps.last?.amount)
}

@Test func retirementTaxAndMonthlyCashFlow() throws {
    var plan = RetirementScenario()
    plan.years = 1
    plan.retirementYears = 1
    plan.growth = 0
    plan.volatility = 0
    plan.contribution = 100
    plan.spending = 100
    plan.withdrawalTaxPercent = 20
    #expect(plan.requiredMonthlyWithdrawal == 125)
    let short = try plan.simulate(start:0)
    #expect(short?.successes == 0)
    plan.otherMonthlyIncome = 20
    let funded = try plan.simulate(start:0)
    #expect(funded?.successes == 1000)
}

@Test func investmentPerformanceSeparatesDepositsAndPrefersCurrentBalance() throws {
    let calendar = Calendar(identifier:.gregorian)
    let start = calendar.date(from: DateComponents(year:2025,month:1,day:20))!
    let mid = calendar.date(byAdding:.day,value:10,to:start)!
    let end = calendar.date(byAdding:.day,value:20,to:start)!
    let account = FinancialAccount(id:"a",name:"Fund",institution:"",kind:.investment,currency:"USD",balance:1310,asOf:end)
    let deposit = LedgerTransaction(id:"d",accountID:"a",date:mid,merchant:"Transfer",amount:200,category:"Transfer")
    let data = LedgerSnapshot(accounts:[account],transactions:[deposit],balances:[.init(accountID:"a",date:start,amount:1000),.init(accountID:"a",date:end,amount:20)])
    let period = try #require(LedgerAnalytics(snapshot:data).investmentHistory(through:end)["a"]?.first)
    #expect(period.capital == 200)
    #expect(period.earnings == 110)
    #expect(period.returnRate(calendar:calendar) == Decimal(string:"0.1"))
}

@Test func reviewedReceiptRequiresExactCurrencyAndCharge() throws {
    let receipt = Receipt(total:10)
    let first = Receipt.Item(name:"Food",amount:7.15,category:"Groceries")
    let second = Receipt.Item(name:"Paper",amount:2.85,category:"Shopping")
    #expect(receipt.reviewed([first,second],currency:"JPY") == nil)
    #expect(receipt.reviewed([first],currency:"USD") == nil)
    let reviewed = try #require(receipt.reviewed([first,second], currency:"USD"))
    #expect(reviewed.split(for:-11,currency:"USD") == nil)
    #expect(reviewed.split(for:-10,currency:"USD")?.map(\.amount) == [-7.15,-2.85])
}
