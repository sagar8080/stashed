import Foundation
import Testing
@testable import FinanceCore

private let calendar = Calendar(identifier: .gregorian)
private func day(_ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: day))! }
private func account(_ id: String, _ kind: AccountKind = .checking, balance: Decimal = 0, asOf: Date = day(11, 30)) -> FinancialAccount {
    FinancialAccount(id: id, name: id, institution: "Test", kind: kind, currency: "USD", balance: balance, asOf: asOf)
}
private func row(_ id: String, _ account: String, _ date: Date, _ merchant: String, _ amount: Decimal,
                 _ category: String = "Shopping") -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: account, date: date, merchant: merchant, amount: amount, category: category)
}
private func row(_ id: String, _ date: Date, _ merchant: String, _ amount: Decimal, _ category: String = "Shopping") -> LedgerTransaction {
    row(id, "bank", date, merchant, amount, category)
}

// MARK: Overlaps

@Test func theSameFileReadAgainIsKnownAndNothingIsNew() {
    let rows = [row("a", day(11, 3), "North Books", -24.5), row("b", day(11, 5), "Juniper Cafe", -7.5)]
    let result = ImportOverlap.sort(incoming: rows, existing: rows, calendar: calendar)
    #expect(result.known.count == 2 && result.new.isEmpty && result.repeats.isEmpty)
}

@Test func aSecondFormatOfTheSameMonthAddsOnlyWhatIsMissing() {
    let csv = [row("csv1", day(11, 3), "NORTH BOOKS SEATTLE WA", -24.5), row("csv2", day(11, 5), "JUNIPER CAFE #32", -7.5),
               row("csv3", day(11, 5), "JUNIPER CAFE #32", -7.5), row("csv4", day(11, 9), "HARBOR PAYROLL PPD", 3200)]
    let pdf = [row("pdf1", day(11, 4), "North Books", -24.5), row("pdf2", day(11, 5), "Juniper Cafe", -7.5),
               row("pdf3", day(11, 5), "Juniper Cafe", -7.5), row("pdf4", day(11, 9), "Payroll deposit", 3200),
               row("pdf5", day(11, 20), "City Transit", -35)]
    let result = ImportOverlap.sort(incoming: pdf, existing: csv, calendar: calendar)
    #expect(result.new.map(\.id) == ["pdf5"])
    #expect(result.repeats.map(\.incoming.id) == ["pdf1", "pdf2", "pdf3", "pdf4"])
    #expect(result.repeats.first?.existing.id == "csv1")
}

@Test func aSecondPurchaseOfTheSameAmountIsNotMistakenForARepeat() {
    let existing = [row("old", day(11, 5), "JUNIPER CAFE #32", -7.5)]
    let incoming = [row("x", day(11, 5), "Juniper Cafe", -7.5), row("y", day(11, 6), "Juniper Cafe", -7.5),
                    row("z", day(11, 7), "North Books", -7.5), row("w", "card", day(11, 5), "Juniper Cafe", -7.5)]
    let result = ImportOverlap.sort(incoming: incoming, existing: existing, calendar: calendar)
    #expect(result.repeats.map(\.incoming.id) == ["x"])
    #expect(result.new.map(\.id) == ["y", "z", "w"])
}

@Test func removingRepeatsKeepsAccountsAndBalances() {
    let ledger = LedgerSnapshot(accounts: [account("bank")], transactions: [row("csv1", day(11, 3), "NORTH BOOKS SEATTLE", -24.5)])
    let file = LedgerSnapshot(accounts: [account("bank", balance: 75)], transactions: [row("pdf1", day(11, 3), "North Books", -24.5),
        row("pdf2", day(11, 8), "South Cafe", -12)], balances: [AccountBalance(accountID: "bank", date: day(11, 30), amount: 75)])
    let trimmed = file.removingRepeats(of: ledger, calendar: calendar)
    #expect(trimmed.snapshot.transactions.map(\.id) == ["pdf2"])
    #expect(trimmed.snapshot.accounts == file.accounts && trimmed.snapshot.balances == file.balances)
}

@Test func equalAmountsNeverSuppressUnrelatedMerchantsOrPostedReplacements() {
    let date = day(11, 5)
    var authorization = row("hold", date, "Juniper Cafe", -12)
    authorization.isPending = true
    let incoming = [row("a", date, "South Books", -12), row("b", date, "Juniper Cafe", -12)]
    let stored = [row("x", date, "North Books", -12), authorization]
    let result = ImportOverlap.sort(incoming: incoming, existing: stored, calendar: calendar)
    #expect(result.new == incoming)
    #expect(result.repeats.isEmpty)
    let posted = row("hold", date, "Juniper Cafe", -12)
    let replacing = ImportOverlap.sort(incoming: [posted], existing: [authorization, incoming[1]], calendar: calendar)
    #expect(replacing.new == [posted])
    #expect(replacing.known.isEmpty)
}

@Test func exactMerchantMatchTakesPriorityOverAbbreviatedDescription() {
    let date = day(11, 5)
    let old = row("old", date, "Juniper Cafe #32", -12)
    let short = row("short", date, "Juniper Cafe", -12)
    let exact = row("exact", date, "JUNIPER CAFE 32", -12)
    for rows in [[short, exact], [exact, short]] {
        let overlap = ImportOverlap.sort(incoming: rows, existing: [old], calendar: calendar)
        #expect(overlap.repeats.map(\.incoming) == [exact])
        #expect(overlap.new == [short])
    }
}

@Test func matchingAccountIDCannotOverrideAConflictingSuffix() {
    let card = account("csv:card", .credit, balance: -10)
    let snapshot = LedgerSnapshot(accounts: [card])
    let first = StatementEvidence(digest: "a", snapshot: snapshot, suffixes: [card.id: "1234"])
    let second = StatementEvidence(digest: "b", snapshot: snapshot, suffixes: [card.id: "4321"])
    let saved = StatementPlan([second], stored: snapshot, suffixes: first.suffixes, known: [], calendar: calendar)
    #expect(saved.deferred.map(\.digest) == ["b"])
    let together = StatementPlan([first, second], stored: .init(), suffixes: [:], known: [], calendar: calendar)
    #expect(together.accepted.isEmpty)
    #expect(together.deferred.count == 2)
}

@Test func cardReportsReuseDifferentRowIDsOnlyWithIndependentBalancesAndMatchingMultiplicity() throws {
    let card = account("csv:card", .credit, balance: -24)
    let opening = AccountBalance(accountID: card.id, date: day(10, 31), amount: 0)
    let date = day(11, 15)
    let old = [row("csv-tx:1", card.id, date, "North Books", -12),
               row("csv-tx:2", card.id, date, "North Books", -12)]
    let fresh = [row("csv-tx:A", card.id, date, "NORTH BOOKS", -12),
                 row("csv-tx:B", card.id, date, "NORTH BOOKS", -12)]
    let statement = StatementEvidence(digest: "new", snapshot: .init(accounts: [card], transactions: fresh, balances: [opening]))
    func plan(_ rows: [LedgerTransaction], balances: [AccountBalance]? = nil) -> StatementPlan {
        StatementPlan([statement], stored: .init(accounts: [card], transactions: rows, balances: balances ?? [opening]),
                      suffixes: [:], known: [], calendar: calendar)
    }
    let accepted = try #require(plan(old).accepted.first)
    #expect(accepted.snapshot.transactions.map(\.id).sorted() == old.map(\.id))
    #expect(plan(old, balances: []).accepted.isEmpty)
    #expect(plan([old[0]]).accepted.isEmpty)
    let unrelated = row("csv-tx:3", card.id, date, "West Market", -12)
    #expect(plan([old[0], unrelated]).accepted.isEmpty)
    var pending = old[0]
    pending.isPending = true
    #expect(plan([pending]).accepted.first?.snapshot.transactions == fresh)
}

// MARK: Categories

@Test func everyBuiltInCategoryHasOneGroupAndIncomeIsReserved() {
    let all = CategoryCatalog.groups.flatMap(\.categories)
    #expect(Set(all.map(SpendingCategory.key)).count == all.count)
    #expect(all.count >= 70)
    #expect(CategoryCatalog.group(of: "coffee") == "Food")
    #expect(SpendingCategory.isDeclaredIncome("Paycheck") && SpendingCategory.isReserved("Dividends"))
    #expect(!SpendingCategory.isDeclaredIncome("Refunds") && SpendingCategory.isTransfer("Credit Card Payment"))
}

@Test func aGroupNameCoversItsCategoriesAndPlacementsMoveThem() {
    #expect(CategoryCatalog.covers("Food", category: "Coffee"))
    #expect(CategoryCatalog.covers("Transport", category: "Gas") && CategoryCatalog.covers("Gas", category: "gas"))
    #expect(!CategoryCatalog.covers("Food", category: "Gas"))
    #expect(CategoryCatalog.group(of: "Climbing") == "Other")
    let placed = ["climbing": "Health"]
    #expect(CategoryCatalog.covers("Health", category: "Climbing", placements: placed))
    let arranged = CategoryCatalog.arranged(["Climbing", "Groceries", "Coffee", "Bouldering"], placements: ["climbing": "Health", "bouldering": "Sport"])
    #expect(arranged.map(\.name) == ["Food", "Health", "Sport"])
    #expect(arranged[0].categories == ["Groceries", "Coffee"])
}

@Test func aRenamedCategoryKeepsItsGroup() {
    var overlay = LedgerOverlay()
    overlay.carryGroup(from: "Coffee", to: "Espresso bars")
    #expect(overlay.group(of: "Espresso bars") == "Food")
    overlay.carryGroup(from: "Espresso bars", to: "Dining")
    #expect(overlay.categoryGroups.isEmpty && overlay.group(of: "Dining") == "Food")
}

@Test func descriptionsReachSpecificCategoriesAndUnknownMoneyInIsNotIncome() {
    let expected = ["CHASE CREDIT CRD AUTOPAY": "Credit Card Payment", "Online Transfer to SAV ...4411": "Transfer",
                    "HARBOR PAYROLL PPD ID 12": "Paycheck", "SHELL OIL 5744": "Gas", "UBER *TRIP": "Rideshare", "UBER EATS": "Delivery",
                    "SUBWAY FARE MTA": "Public Transit", "SUBWAY 2291": "Dining", "STARBUCKS STORE 00412": "Coffee",
                    "AMAZON PRIME*2K4": "Subscriptions", "AMZN Mktp US": "Shopping", "COSTCO WHSE #0412": "Groceries",
                    "DELTA AIR LINES": "Flights", "CVS/PHARMACY #08": "Pharmacy", "ANNUAL MEMBERSHIP FEE": "Fees",
                    "ZELLE FROM ALEX RIVERA": "Uncategorized"]
    for (merchant, category) in expected {
        #expect(MerchantCategorizer.category(merchant: merchant, amount: merchant.hasPrefix("ZELLE") ? 40 : -40) == category, "\(merchant)")
    }
}

// MARK: Cards

@Test func moneyArrivingOnACardIsAPaymentOrACreditNeverIncome() {
    let snapshot = LedgerSnapshot(accounts: [account("card", .credit, balance: -100), account("bank")], transactions: [
        row("p", "card", day(11, 12), "PAYMENT THANK YOU-MOBILE", 150, "Income"),
        row("c", "card", day(11, 14), "STATEMENT CREDIT", 20, "Uncategorized"),
        row("r", "card", day(11, 15), "NORTH BOOKS", 5, "Refunds"),
        row("i", "bank", day(11, 15), "ZELLE FROM ALEX", 40, "Uncategorized")])
    let shown = snapshot.presented(with: LedgerOverlay()).snapshot.transactions
    #expect(shown.map(\.category) == ["Credit Card Payment", "Card credit", "Refunds", "Uncategorized"])
    var overlay = LedgerOverlay()
    overlay.edits[TransactionKey(accountID: "card", transactionID: "c")] = TransactionEdit(category: "Reimbursements")
    #expect(snapshot.presented(with: overlay).snapshot.transactions[1].category == "Reimbursements")
}

// MARK: Health

@Test func healthReportsImbalancesGapsLooseRowsAndLikelyDuplicates() {
    let stored = LedgerSnapshot(accounts: [account("bank", balance: 900), account("sav", .savings, balance: 50)], transactions: [
        row("a", day(8, 3), "North Books", -100), row("b", day(10, 5), "JUNIPER CAFE #32", -7.5, "Uncategorized"),
        row("c", day(10, 6), "Juniper Cafe", -7.5), row("d", day(10, 9), "Juniper Cafe", -9), row("e", day(10, 9), "Juniper Cafe", -9),
        row("s", "sav", day(6, 1), "Interest", 1, "Interest"), row("t", "sav", day(10, 1), "Interest", 1, "Interest")],
        balances: [AccountBalance(accountID: "bank", date: day(7, 31), amount: 1100), AccountBalance(accountID: "bank", date: day(8, 31), amount: 1000),
                   AccountBalance(accountID: "bank", date: day(10, 31), amount: 900)])
    let health = LedgerHealth.check(stored.presented(with: LedgerOverlay()), stored: stored, asOf: day(11, 10), calendar: calendar)
    let bank = health.accounts[0], savings = health.accounts[1]
    #expect(bank.balancedPeriods == 1)
    #expect(bank.imbalances == [.init(from: day(8, 31), to: day(10, 31), difference: -67)])
    #expect(bank.missingMonths == [day(9, 1)])
    #expect(bank.uncategorized == 1 && bank.uncategorizedTotal == 7.5)
    #expect(bank.possibleDuplicates.map(\.first.id) == ["b"] && bank.possibleDuplicates.first?.second.id == "c")
    #expect(bank.recordsEnd == day(10, 9) && bank.daysBehind == 32)
    #expect(savings.isClean && savings.missingMonths.isEmpty)
    #expect(!health.isClean && health.unconfirmedTransfers == 0)
}

@Test func healthKeepsFirstOfMonthRowsAndIgnoresRepeatedPrivateLabels() throws {
    var rows = (0..<150).map { row("repeat-\($0)", day(8, 31), "Juniper Coffee", -4) }
    rows += [row("first", day(9, 1), "Private Shop", -7),
             row("similar", day(9, 1), "Personal Shop", -7),
             row("last", day(11, 1), "Books", -8)]
    let stored = LedgerSnapshot(accounts: [account("bank")], transactions: Array(rows.reversed()))
    var overlay = LedgerOverlay()
    overlay.privateMerchants = ["private shop"]
    let health = LedgerHealth.check(stored.presented(with: overlay), stored: stored, asOf: day(11, 2), calendar: calendar)
    let bank = try #require(health.accounts.first)
    #expect(bank.possibleDuplicates.isEmpty)
    #expect(bank.missingMonths == [day(10, 1)])
    #expect(bank.recordsEnd == day(11, 1))
}

@Test func reconciliationHonorsBalanceTiesCurrencyAndCutoff() throws {
    var checking = account("bank", balance: 90, asOf: day(11, 2))
    checking.currency = "eur"
    let ledger = LedgerSnapshot(accounts: [checking], transactions: [
        row("a", day(11, 2), "Market", -10), row("future", day(11, 3), "Merchant", -10, "Uncategorized")
    ], balances: [.init(accountID: "bank", date: day(11, 1), amount: 100),
                  .init(accountID: "bank", date: day(11, 2), amount: 50),
                  .init(accountID: "bank", date: day(11, 3), amount: 12)])
    let result = LedgerHealth.check(ledger.presented(with: LedgerOverlay()), stored: ledger, asOf: day(11, 2), calendar: calendar)
    let bank = try #require(result.accounts.first)
    #expect(bank.currency.uppercased() == "EUR" && bank.balancedPeriods == 1 && bank.isClean)
}

// MARK: Accounts that are one account

@Test func accountsAreSuggestedForMergingOnDigitsBalanceOrNameAndNeverAcrossKinds() {
    let statement = account("csv:1", balance: 950, asOf: day(11, 6)), bank = FinancialAccount(id: "sfin", name: "Checking (4411)",
        institution: "Harbor", kind: .checking, currency: "USD", balance: 900, asOf: day(11, 9))
    let other = FinancialAccount(id: "sfin2", name: "Checking (9020)", institution: "Harbor", kind: .checking, currency: "USD", balance: 12, asOf: day(11, 9))
    let card = account("card", .credit, balance: 950, asOf: day(11, 6))
    let byDigits = AccountMatch.suggestions([statement, bank, other, card], suffixes: ["csv:1": "4411"], calendar: calendar)
    #expect(byDigits.map(\.id) == ["Checking (4411)" < "csv:1" ? "sfin|csv:1" : "csv:1|sfin"])
    #expect(byDigits.first?.reason == "Both end in 4411.")
    let byBalance = AccountMatch.suggestions([statement, other], balances: [AccountBalance(accountID: "sfin2", date: day(11, 6), amount: 950)], calendar: calendar)
    #expect(byBalance.first?.reason == "Both showed the same balance on the same day.")
    #expect(AccountMatch.suggestions([statement, card], calendar: calendar).isEmpty)
}

@Test func aStatementFindsItsAccountByDigitsAndOnlyHintsFromTheBank() {
    let checking = FinancialAccount(id: "a", name: "Checking (4411)", institution: "Harbor", kind: .checking, currency: "USD", balance: 1, asOf: day(11, 9))
    let second = FinancialAccount(id: "b", name: "Checking (9020)", institution: "Harbor", kind: .checking, currency: "USD", balance: 1, asOf: day(11, 9))
    let card = FinancialAccount(id: "c", name: "Rewards", institution: "Harbor", kind: .credit, currency: "USD", balance: -1, asOf: day(11, 9))
    func find(_ kind: AccountKind?, _ suffix: String?, currency: String = "USD", suffixes: [String: String] = [:]) -> (String, Bool)? {
        AccountMatch.destination(kind: kind, institution: "HARBOR", suffix: suffix, currency: currency, in: [checking, second, card], suffixes: suffixes)
            .map { ($0.account.id, $0.certain) }
    }
    #expect(find(.checking, "9020")! == ("b", true))
    #expect(find(.credit, "7788", suffixes: ["c": "7788"])! == ("c", true))
    // One card at this bank, digits unknown: a hint. Digits known to differ: nothing.
    #expect(find(.credit, "7788")! == ("c", false))
    #expect(find(.credit, "7788", suffixes: ["c": "1234"]) == nil)
    #expect(find(.checking, nil) == nil)
    #expect(find(.checking, "4411", currency: "EUR") == nil)
}

// MARK: Budgets

@Test func uncoveredSpendingLeavesOutWhatABudgetOrItsGroupCoversAndTransfers() {
    let rows = [row("a", day(11, 3), "Juniper Cafe", -6, "Coffee"), row("b", day(11, 4), "Corner Market", -40, "Groceries"),
                row("c", day(11, 5), "City Transit", -30, "Public Transit"), row("d", day(11, 6), "Move to savings", -500, "Transfer"),
                row("e", day(11, 7), "North Books", -20, "Books"), row("f", day(11, 8), "North Books refund", 5, "Books"),
                row("g", day(10, 8), "Old", -99, "Gifts")]
    var analytics = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account("bank")], transactions: rows), calendar: calendar)
    let narrow = analytics.uncoveredSpending(budgets: ["Groceries"], month: day(11, 1), through: day(11, 30))
    #expect(narrow.map(\.category) == ["Public Transit", "Books", "Coffee"] && narrow.map(\.amount) == [30, 15, 6])
    #expect(analytics.uncoveredSpending(budgets: ["Food", "Transport"], month: day(11, 1), through: day(11, 30)).map(\.category) == ["Books"])
    analytics.placements = ["books": "Food"]
    #expect(analytics.uncoveredSpending(budgets: ["Food", "Transport"], month: day(11, 1), through: day(11, 30)).isEmpty)
}

// MARK: The shape of spending

@Test func spendingPaceTrendsMerchantsAndWeekdaysAddUp() {
    let rows = [row("a", day(11, 2), "Juniper Cafe", -6, "Coffee"), row("b", day(11, 2), "JUNIPER CAFE", -4, "Coffee"),
                row("c", day(11, 5), "Corner Market", -40, "Groceries"), row("d", day(11, 6), "Corner Market refund", 10, "Groceries"),
                row("e", day(11, 7), "Move to savings", -500, "Transfer"), row("f", day(11, 9), "Harbor Payroll", 3000, "Paycheck"),
                row("g", day(10, 3), "Corner Market", -100, "Groceries"), row("h", day(10, 20), "North Books", -20, "Books")]
    let analytics = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account("bank")], transactions: rows), calendar: calendar)
    let pace = analytics.spendingPace(month: day(11, 1), through: day(11, 6))
    #expect(pace.current == [0, 10, 10, 10, 50, 40] && pace.daysInMonth == 30)
    #expect(pace.previous.count == 31 && pace.previous.last == 120 && pace.previousAtSameDay == 100 && pace.isPartial)
    #expect(analytics.spendingPace(month: day(11, 1), through: day(11, 30), category: "Food").current.last == 40)

    let trends = analytics.categoryTrends(ending: day(11, 1), months: 2)
    #expect(trends.map(\.category) == ["Groceries", "Coffee", "Books"])
    #expect(trends[0].months == [100, 30] && trends[0].change == -70 && trends[2].latest == 0)

    let merchants = analytics.topMerchants(month: day(11, 1), through: day(11, 30))
    #expect(merchants.map(\.amount) == [30, 10] && merchants.first?.count == 2)
    #expect(merchants.first { $0.amount == 10 }?.count == 2)

    // November 2 2026 is a Monday; five Mondays fall in November.
    let weekdays = analytics.weekdaySpending(ending: day(11, 1), months: 1, through: day(11, 30))
    #expect(weekdays.count == 7 && weekdays.first { $0.weekday == 2 }?.average == 2)
}


// MARK: Every drawn figure reconciles to the total it sits beside

@Test func monthEndIncludesLongerPriorMonthsAndNegativeCategories() throws {
    let rows = [row("a", day(10, 1), "Shop", -10), row("b", day(10, 31), "Shop", -40),
                row("c", day(11, 1), "Shop", -30), row("d", day(11, 2), "Return", 17, "Dining")]
    let analytics = LedgerAnalytics(snapshot: .init(accounts: [account("bank")], transactions: rows), calendar: calendar)
    let trends = analytics.categoryTrends(ending: day(11, 1), months: 2, through: day(11, 30))
    #expect(trends.first { $0.category == "Shopping" }?.usual == 50)
    #expect(trends.reduce(Decimal.zero) { $0 + $1.latest } == 13)
    let days = analytics.weekdaySpending(ending: day(11, 1), months: 1, through: day(11, 2))
    #expect(days.first { $0.weekday == 2 }?.average == -17)
    let missing = analytics.categoryTrends(ending: day(12, 1), months: 3, through: day(12, 31))
    #expect(missing.first?.recorded == [true, true, false] && missing.first?.hasCurrentRecords == false)
    #expect(analytics.month(containing: day(11, 1), through: day(11, 1)).expenses == 30)
}

@Test func cashFlowAndLedgerReconcileAcrossCurrenciesCutoffsAndRefunds() {
    var euro = account("euro")
    euro.currency = "eur"
    var rows: [LedgerTransaction] = []
    for index in 0..<360 {
        let category = ["Salary", "Dining", "Shopping", "Transfer", "Interest", "Credit Card Payment", "Uncategorized"][index % 7]
        var entry = row("r\(index)", index.isMultiple(of: 3) ? "euro" : "bank", day(index % 12 + 1, index % 28 + 1),
                        "Store", Decimal((index * 113) % 8001 - 4000) / 100, category)
        entry.isPending = index.isMultiple(of: 13)
        rows.append(entry)
    }
    let ledger = LedgerSnapshot(accounts: [account("bank"), euro], transactions: rows)
    for (code, id) in [("USD", "bank"), ("EUR", "euro")] {
        let analytics = LedgerAnalytics(snapshot: ledger, currency: code, calendar: calendar)
        for month in 1...12 {
            for cutoff in [day(month, 13), day(month, 28)] {
                let expected = rows.filter { $0.accountID == id && !$0.isPending && $0.date >= day(month, 1) && $0.date <= cutoff &&
                    !["Transfer", "Credit Card Payment"].contains($0.category) }
                let summary = analytics.month(containing: cutoff, through: cutoff)
                let flow = analytics.cashFlow(containing: cutoff, through: cutoff)
                #expect(flow.netSavings == expected.reduce(Decimal.zero) { $0 + $1.amount })
                #expect(flow.netIncome == summary.income && flow.netSpending == summary.expenses)
                #expect(flow.netIncome - flow.netSpending == flow.netSavings)
                #expect(analytics.spendingPace(month: cutoff, through: cutoff).spent == summary.expenses)
                let history = analytics.history(ending: cutoff, months: 1).first
                #expect(history?.netCashFlow == (expected.isEmpty ? nil : flow.netSavings))
            }
        }
    }
}

@Test func cardBillPaymentsAreNeverSpendingWhateverTheBankCallsThem() {
    for name in ["Credit Card Payment", "Credit Card Bill Payment", "Card Payments", "credit card repayment"] {
        #expect(SpendingCategory.isTransfer(name), "\(name)")
    }
    for name in ["Bill Payment", "Gift Cards", "Car Payment", "Loan Payment", "Shopping"] {
        #expect(!SpendingCategory.isTransfer(name), "\(name)")
    }
    let rows = [row("a", "bank", day(11, 3), "CARD BILL PAY", -900, "Credit Card Bill Payment"),
                row("b", "bank", day(11, 4), "Corner Market", -40, "Groceries")]
    let analytics = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account("bank")], transactions: rows), calendar: calendar)
    #expect(analytics.month(containing: day(11, 1)).expenses == 40)
}

@Test func chartsReconcileToTheMonthTotalOnTheSampleLedger() {
    let reference = day(11, 30)
    let analytics = LedgerAnalytics(snapshot: SampleLedger.make(reference: reference), calendar: calendar)
    for offset in 0..<6 {
        let month = calendar.date(byAdding: .month, value: -offset, to: day(11, 1))!
        let end = calendar.dateInterval(of: .month, for: month)!.end.addingTimeInterval(-0.001)
        let summary = analytics.month(containing: month)
        let pace = analytics.spendingPace(month: month, through: end)
        // The pace line ends on the month's spending, and the calendar's days add up to it.
        #expect(pace.spent == summary.expenses)
        var before = Decimal.zero
        let daily = pace.current.map { total -> Decimal in defer { before = total }; return total - before }
        #expect(daily.reduce(0, +) == summary.expenses)
        // The waterfall: income, less each category, plus refunds beyond their category, is what was left.
        #expect(summary.income - summary.spending.reduce(0) { $0 + $1.amount } + summary.excessRefunds == summary.saved)
        // The category tiles' latest month adds up to the same spending, net of refunds.
        let trends = analytics.categoryTrends(ending: month, months: 6, through: end)
        #expect(trends.reduce(Decimal.zero) { $0 + $1.latest } == summary.expenses)
        // Merchants, with no limit, add up to it too when none nets below zero.
        let merchants = analytics.topMerchants(month: month, through: end, limit: .max)
        #expect(merchants.reduce(Decimal.zero) { $0 + $1.amount } >= summary.expenses)
        #expect(Shares.wholePercents(summary.spending.map(\.amount)).reduce(0, +) == (summary.spending.isEmpty ? 0 : 100))
    }
}

@Test func usualComparesLikeWithLikeAndIgnoresMonthsWithoutRecords() {
    // Rent on the 1st and groceries on the 20th, for September, October and November; nothing before September.
    var rows: [LedgerTransaction] = []
    for month in 9...11 {
        rows.append(row("r\(month)", "bank", day(month, 1), "Parkside", -1000, "Housing"))
        rows.append(row("g\(month)", "bank", day(month, 20), "Corner Market", -300, "Groceries"))
    }
    let analytics = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account("bank")], transactions: rows), calendar: calendar)
    // On November 10, groceries have not happened yet this month, and had not by the 10th in earlier months either.
    let partial = analytics.categoryTrends(ending: day(11, 1), months: 6, through: day(11, 10))
    let groceries = partial.first { $0.category == "Groceries" }!
    #expect(groceries.latest == 0 && groceries.basis == [0, 0] && groceries.change == 0)
    let housing = partial.first { $0.category == "Housing" }!
    // Two earlier months have records, not five: June to August are not counted as months of no rent.
    #expect(housing.basis == [1000, 1000] && housing.usual == 1000 && housing.change == 0)
    // Once the month is over the comparison is whole month against whole month.
    let whole = analytics.categoryTrends(ending: day(11, 1), months: 6, through: day(11, 30))
    #expect(whole.first { $0.category == "Groceries" }!.change == 0)
    // A complete month is compared with the whole month before, not with part of it.
    let rent = [row("x", "bank", day(10, 31), "Parkside", -1000, "Housing"), row("y", "bank", day(11, 30), "Parkside", -1000, "Housing")]
    let ends = LedgerAnalytics(snapshot: LedgerSnapshot(accounts: [account("bank")], transactions: rent), calendar: calendar)
    #expect(ends.spendingPace(month: day(11, 1), through: day(11, 30)).previousAtSameDay == 1000)
    #expect(ends.spendingPace(month: day(11, 1), through: day(11, 29)).previousAtSameDay == 0)
    // With no earlier month on record there is nothing to call usual.
    #expect(analytics.categoryTrends(ending: day(9, 1), months: 6, through: day(9, 30)).allSatisfy { !$0.hasUsual })
}

@Test func wholePercentsAlwaysAddToOneHundred() {
    #expect(Shares.wholePercents([1, 1, 1]) == [34, 33, 33])
    #expect(Shares.wholePercents([1700, 620, 480, 350, 283, 275, 100, 42]).reduce(0, +) == 100)
    #expect(Shares.wholePercents([5, 0, -3]) == [100, 0, 0])
    #expect(Shares.wholePercents([0, 0]) == [0, 0])
}

@Test func movingBudgetLimitsPreservesTotalsAndProtectsCommittedSpending() {
    let ledger = LedgerSnapshot(accounts: [account("bank")], transactions: [row("a", day(11, 1), "Market", -75, "Groceries")])
    let analytics = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    let limits = [BudgetLimit(category: "Food", limit: 100, currency: "usd"),
                  BudgetLimit(category: "Books", limit: 60, currency: "USD"),
                  BudgetLimit(category: "Groceries", limit: 30, currency: "USD"),
                  BudgetLimit(category: "Transit", limit: 40, currency: "EUR")]
    func move(_ value: Decimal, _ i: Int = 0, _ j: Int = 1) -> [Decimal]? {
        analytics.movingLimit(value, from: limits[i].id, to: limits[j].id, in: limits, month: day(11, 1), through: day(11, 30))?.map(\.limit)
    }
    #expect(move(25) == [75, 85, 30, 40])
    #expect(move(25.01) == nil && move(0.001) == nil && move(-1) == nil)
    #expect(move(1, 1, 2) == nil && move(1, 0, 3) == nil && move(1, 0, 0) == nil)
    #expect(move(60, 1, 0) == nil)
}

@Test func moneyPrecisionRespectsTheCurrencyAndNeverOverstatesDailyAllowances() {
    #expect(CurrencyPrecision.rounded(12.55, currency: "jpy") == 13)
    #expect(CurrencyPrecision.rounded(12.5555, currency: "KWD") == 12.556)
    #expect(CurrencyPrecision.rounded(10 / 3, currency: "USD", mode: .down) == 3.33)
}

@Test func lifetimeOffsetsEarlierPurchasesWithoutIncludingOtherCurrenciesOrUnpostedRows() {
    var other = account("other")
    other.currency = "CAD"
    var pending = row("pending", day(11, 1), "Test", -11)
    pending.isPending = true
    let snapshot = LedgerSnapshot(accounts: [account("bank"), other], transactions: [
        row("purchase", day(1, 1), "Test", -125),
        row("refund", day(11, 3), "Test", 25),
        row("pay", day(2, 1), "Test", 300, "Income"),
        row("transfer", day(4, 1), "Test", -10, "Transfer"),
        row("foreign", "other", day(6, 1), "Test", -7),
        row("future", day(12, 1), "Test", -40), pending
    ])
    let analytics = LedgerAnalytics(snapshot: snapshot, currency: "usd", calendar: calendar)
    let flow = analytics.cashFlow(through: day(11, 30))
    #expect(flow.netSpending == 100)
    #expect(flow.netIncome == 300)
    #expect(flow.netSavings == 200)
    #expect(flow.transactions(for: "Shopping").map(\.id) == ["refund", "purchase"])
    #expect(analytics.cashFlow(containing: day(11, 1)).netSpending == -25)
}

// MARK: Records that don't cover everything

/// A card from June, checking from September: June to August have spending and no pay.
private func lateChecking() -> LedgerSnapshot {
    var rows = (6...11).map { row("card\($0)", "card", day($0, 12), "North Books", -100) }
    rows += (9...11).map { row("pay\($0)", "bank", day($0, 3), "Harbor Payroll", 1000, "Salary") }
    rows += (9...11).map { row("rent\($0)", "bank", day($0, 5), "Elm Street Rent", -400, "Rent") }
    // A savings account that only earns interest says nothing about pay.
    rows += (6...11).map { row("interest\($0)", "save", day($0, 28), "Interest", 2, "Interest") }
    return LedgerSnapshot(accounts: [account("card", .credit, balance: -100), account("bank", balance: 1800), account("save", .savings, balance: 500)],
                          transactions: rows)
}

@Test func spendingBeforeCheckingRecordsIsNotADeficit() throws {
    let analytics = LedgerAnalytics(snapshot: lateChecking(), calendar: calendar)
    let months = analytics.history(ending: day(11, 30), months: 6)
    #expect(months.map(\.spending) == [100, 100, 100, 500, 500, 500])
    #expect(months.map(\.income) == [nil, nil, nil, 1002, 1002, 1002])
    #expect(months.map(\.netCashFlow) == [nil, nil, nil, 502, 502, 502])
    #expect(months.map(\.incomeRecorded) == [false, false, false, true, true, true])
}

@Test func allTimeCashFlowUsesOnlyMonthsWithBothSides() throws {
    let analytics = LedgerAnalytics(snapshot: lateChecking(), calendar: calendar)
    let used = try #require(analytics.cashCoverage(through: day(11, 30)).comparable)
    #expect(used == [day(9, 1), day(10, 1), day(11, 1)])
    let whole = analytics.cashFlow(through: day(11, 30))
    #expect(whole.netSavings == 1212)
    let limited = whole.limited(to: used, calendar: calendar)
    #expect(limited.netIncome == 3006 && limited.netSpending == 1500 && limited.netSavings == 1506)
}

@Test func aGapInTheMiddleOfCheckingRecordsIsNotADeficitEither() {
    var ledger = lateChecking()
    ledger.transactions.removeAll { $0.accountID == "bank" && $0.date >= day(10, 1) && $0.date < day(11, 1) }
    let analytics = LedgerAnalytics(snapshot: ledger, calendar: calendar)
    let months = analytics.history(ending: day(11, 30), months: 3)
    #expect(months.map(\.netCashFlow) == [502, nil, 502])
    // A statement for the quiet month proves nothing arrived.
    ledger.statementIntervals = [StatementInterval(accountID: "bank", firstDay: day(10, 1), lastDay: day(10, 31))]
    let covered = LedgerAnalytics(snapshot: ledger, calendar: calendar).history(ending: day(11, 30), months: 3)
    #expect(covered.map(\.netCashFlow) == [502, -98, 502])
}

@Test func aNewMonthBeforePaydayStaysRecordedWhenCheckingIsUpToDate() {
    var ledger = lateChecking()
    ledger.transactions.append(row("card12", "card", day(12, 2), "North Books", -30))
    let stale = LedgerAnalytics(snapshot: ledger, calendar: calendar).cashCoverage(through: day(12, 3))
    #expect(!stale.recordsIncome(in: day(12, 3)))
    ledger.accounts[1].asOf = day(12, 3)
    let synced = LedgerAnalytics(snapshot: ledger, calendar: calendar).cashCoverage(through: day(12, 3))
    #expect(synced.recordsIncome(in: day(12, 3)))
}

@Test func aLastMonthWithOnlyARefundStaysInAllTime() throws {
    var ledger = lateChecking()
    ledger.transactions.append(row("pay12", "bank", day(12, 3), "Harbor Payroll", 1000, "Salary"))
    // Pay alone doesn't show that spending was recorded.
    let payOnly = LedgerAnalytics(snapshot: ledger, calendar: calendar).cashCoverage(through: day(12, 31))
    #expect(payOnly.comparable == [day(9, 1), day(10, 1), day(11, 1)])

    var refunded = ledger
    refunded.transactions.append(row("refund12", "card", day(12, 9), "North Books", 10, "Shopping"))
    let analytics = LedgerAnalytics(snapshot: refunded, calendar: calendar)
    let used = try #require(analytics.cashCoverage(through: day(12, 31)).comparable)
    #expect(used == [day(9, 1), day(10, 1), day(11, 1), day(12, 1)])
    let flow = analytics.cashFlow(through: day(12, 31)).limited(to: used, calendar: calendar)
    #expect(flow.netIncome == 4006 && flow.netSpending == 1490 && flow.netSavings == 2516)

    // A card statement proves a month without purchases.
    ledger.statementIntervals = [StatementInterval(accountID: "card", firstDay: day(12, 1), lastDay: day(12, 31))]
    let covered = LedgerAnalytics(snapshot: ledger, calendar: calendar).cashCoverage(through: day(12, 31))
    #expect(covered.comparable == used)
}

@Test func cardsAloneAreLeftAsRecorded() {
    let ledger = LedgerSnapshot(accounts: [account("card", .credit)], transactions: [row("a", "card", day(11, 4), "North Books", -40)])
    let coverage = LedgerAnalytics(snapshot: ledger, calendar: calendar).cashCoverage(through: day(11, 30))
    #expect(coverage.recordsIncome(in: day(11, 4)) && coverage.comparable == nil)
}

@Test func coverageIsKeptForEachAccount() throws {
    var ledger = lateChecking()
    ledger.statementIntervals = [StatementInterval(accountID: "bank", firstDay: day(9, 1), lastDay: day(9, 30)),
                                 StatementInterval(accountID: "save", firstDay: day(5, 1), lastDay: day(5, 31))]
    let coverage = LedgerAnalytics(snapshot: ledger, calendar: calendar).accountCoverage(through: day(11, 30))
    let bank = try #require(coverage.first { $0.id == "bank" }), save = try #require(coverage.first { $0.id == "save" })
    #expect(bank.record(in: day(8, 1)) == .missing && bank.start == day(9, 1))
    #expect(bank.record(in: day(9, 1)) == .entries(2, wholeMonth: true))
    #expect(bank.record(in: day(10, 1)) == .entries(2, wholeMonth: false))
    #expect(save.record(in: day(5, 1)) == .quiet && save.record(in: day(6, 1)) == .entries(1, wholeMonth: false))
}

@Test func aCorrectedAccountTypeChangesTransfersAndTotalsButNotTheBankRecord() {
    let ledger = LedgerSnapshot(accounts: [account("bank"), account("broker", .savings)], transactions: [
        row("out", "bank", day(11, 3), "Transfer to broker", -250, "Transfer"), row("in", "broker", day(11, 3), "Transfer from bank", 250, "Transfer")])
    var overlay = LedgerOverlay()
    overlay.accountKinds = ["broker": .investment]
    let shown = EconomicLedger(snapshot: ledger, overlay: overlay, calendar: calendar).presented.snapshot
    #expect(shown.accounts.first { $0.id == "broker" }?.kind == .investment)
    #expect(ledger.accounts[1].kind == .savings)
}
