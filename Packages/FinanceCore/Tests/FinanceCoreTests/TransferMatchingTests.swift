import Foundation
import Testing
@testable import FinanceCore

private let postingCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
}()

private func posted(_ day: Int, hour: Int = 12) -> Date {
    postingCalendar.date(from: DateComponents(year: 2025, month: 11, day: day, hour: hour))!
}

private let transferAccounts: [FinancialAccount] = [
    ("cash", AccountKind.checking), ("reserve", .savings), ("card", .credit), ("second", .credit)
].map { id, kind in
    FinancialAccount(id: id, name: id, institution: "Fixture", kind: kind, currency: "USD", balance: 0, asOf: posted(15))
}

private func leg(_ id: String, _ account: String, _ amount: Decimal, _ name: String,
                 _ category: String, _ date: Date = posted(3)) -> LedgerTransaction {
    LedgerTransaction(id: id, accountID: account, date: date, merchant: name, amount: amount, category: category)
}

private func resolve(_ rows: [LedgerTransaction], _ overlay: LedgerOverlay = .init()) -> EconomicLedger {
    EconomicLedger(snapshot: LedgerSnapshot(accounts: transferAccounts, transactions: rows), overlay: overlay, calendar: postingCalendar)
}

@Test func fourPostingDaysAllowDifferentHoursAndTheClockChangeButNeverAFifthDay() {
    let out = leg("out", "cash", -250, "Transfer to HYSA", "Savings transfer", posted(1, hour: 1))
    let receipt = leg("in", "reserve", 250, "Transfer from checking", "Transfer", posted(5, hour: 22))
    #expect(receipt.date.timeIntervalSince(out.date) > TransferMatcher.window)
    let ledger = resolve([out, receipt])
    #expect(ledger.events.count == 1 && ledger.events.first?.kind == .savings)
    #expect(ledger.events.first?.resolution == .paired && ledger.events.first?.balances == true)
    #expect(ledger.events.first?.observed.map(\.date) == [out.date, receipt.date])
    var late = receipt
    late.date = posted(6, hour: 0)
    #expect(resolve([out, late]).events.allSatisfy { $0.resolution != .paired })
    // Card issuers can post the credit before the bank debits the cash account.
    let payment = leg("pay", "cash", -200, "Card bill", "Credit Card Payment", receipt.date)
    let credit = leg("card", "card", 200, "Payment thank you", "Credit Card Payment", out.date)
    #expect(resolve([credit, payment]).events.first?.resolution == .paired)
}

@Test func simultaneousEqualCardAndSavingsPaymentsRequireReciprocalRoutes() {
    let cardDebit = leg("pay", "cash", -350, "Issuer", "Credit Card Payment")
    let cardCredit = leg("payment", "card", 350, "Payment received", "Credit Card Payment", posted(4))
    let savingsDebit = leg("out", "cash", -350, "Transfer to HYSA", "Savings transfer", posted(4))
    let savingsCredit = leg("in", "reserve", 350, "Transfer from checking", "Savings transfer")
    let rent = leg("rent", "cash", -350, "Housing", "Rent")
    let refund = leg("refund", "card", 350, "Returned books", "Books")
    let rows = [cardDebit, cardCredit, savingsCredit, savingsDebit, rent, refund]
    let ledger = resolve(rows)
    #expect(ledger.events == resolve(Array(rows.reversed())).events)
    #expect(ledger.events.allSatisfy { $0.balances })
    let pairs = ledger.events.filter { $0.resolution == .paired }
    #expect(pairs.count == 2)
    #expect(pairs.first { $0.kind == .cardPayment }?.observed.map(\.id) == ["pay", "payment"])
    #expect(pairs.first { $0.kind == .savings }?.observed.map(\.id) == ["out", "in"])
    #expect(ledger.events.filter { $0.kind == .expense }.count == 2)
    let report = ledger.report(.init(currency: "USD", through: posted(15)))
    #expect(report.grossMovement == 700 && report.missingPeers.isEmpty)
    #expect(report.flow.netIncome == 0 && report.flow.netSpending == 0)
}

@Test func aRealAlternativeStillPreventsAutomaticCardSettlement() {
    let debit = leg("pay", "cash", -300, "Issuer", "Credit Card Payment")
    let credit = leg("in", "card", 300, "Payment received", "Credit Card Payment")
    for alternate in [
        leg("other", "second", 300, "Payment thank you", "Credit Card Payment", posted(4)),
        leg("credit", "second", 300, "ACH CREDIT", "Uncategorized"),
        leg("second-pay", "reserve", -300, "Issuer", "Credit Card Payment"),
        leg("unknown", "cash", -300, "Unknown debit", "Uncategorized")
    ] {
        let ledger = resolve([debit, credit, alternate])
        #expect(ledger.events.allSatisfy { $0.resolution != .paired })
        #expect(!ledger.presented.suggestedTransfers.isEmpty)
    }
}

@Test func incompatibleSignsPurposesAndThirdPartiesNeverCompleteATransfer() {
    let payment = leg("pay", "cash", -90, "Issuer", "Credit Card Payment")
    let receipt = leg("in", "card", 90, "Payment received", "Credit Card Payment")
    let deposit = leg("deposit", "reserve", 90, "Transfer from checking", "Savings transfer")
    for rows in [
        [payment, deposit],
        [leg("cash", "cash", -90, "Transfer to savings", "Transfer"), receipt],
        [leg("purchase", "card", -90, "Purchase", "Other"), deposit],
        [leg("app", "cash", -90, "Venmo transfer", "Uncategorized"), deposit],
        [leg("purchase", "cash", -90, "Bookshop", "Unclassified purchases"), receipt],
        [leg("other", "cash", -90, "Bookshop", "Other"), receipt],
        [payment, leg("reverse", "card", 90, "Returned payment", "Uncategorized")],
        [payment, leg("rewards", "card", 90, "Reward payment", "Uncategorized")],
        [payment, leg("fee", "card", 90, "Payment fee refund", "Uncategorized")],
        [leg("move", "cash", -90, "Transfer", "Transfer"), leg("earn", "reserve", 90, "Interest payment", "Uncategorized")]
    ] {
        #expect(resolve(rows).events.allSatisfy { $0.resolution != .paired })
    }
    var correction = LedgerOverlay()
    correction.evidence.overrides[payment.ledgerKey] = .savings
    let corrected = resolve([payment, receipt], correction)
    #expect(corrected.events.allSatisfy { $0.resolution != .paired })
    #expect(corrected.events.contains { $0.kind == .savings && $0.basis == .correction })
    let userRule = CategoryRule(pattern: "Issuer", category: "Other")
    #expect(resolve([payment, receipt], .init(rules: [userRule])).events.allSatisfy { $0.resolution != .paired })
}

@Test func unassignedCardAcknowledgmentNeedsSpecificUneditedBankPayment() {
    let credit = leg("credit", "card", 185, "Thank you", "Uncategorized")
    let debit = leg("pay", "reserve", -185, "Card issuer", "Credit Card Payment")
    #expect(resolve([debit, credit]).events.first?.resolution == .paired)
    let ordinary = leg("bank", "reserve", -185, "Online transfer", "Transfer")
    #expect(resolve([ordinary, credit]).events.allSatisfy { $0.resolution != .paired })
    let edited = LedgerOverlay(edits: [credit.ledgerKey: TransactionEdit(category: "Refunds")])
    #expect(resolve([debit, credit], edited).events.allSatisfy { $0.resolution != .paired })
}

@Test func unmatchedTransferExplanationRequiresAnotherPostedAccountWithinTheWindow() {
    let debit = leg("move", "cash", -125, "Transfer to savings", "Savings transfer", posted(1, hour: 1))
    let later = leg("late", "reserve", 125, "Deposit", "Transfer", posted(6))
    let same = leg("same", "cash", 125, "Transfer received", "Transfer", posted(2))
    var pending = leg("auth", "reserve", 125, "Transfer", "Transfer", posted(3))
    pending.isPending = true
    let scope = ReportScope(currency: "USD", through: posted(5, hour: 23), calendar: postingCalendar)
    let report = resolve([debit, pending, later, same]).report(scope)
    #expect(report.missingPeers.count == 2 && report.withoutOpposite == 2)
    let refund = leg("refund", "card", 125, "Refund", "Books", posted(5, hour: 21))
    let competing = resolve([debit, refund]).report(scope)
    #expect(competing.missingPeers.count == 1 && competing.withoutOpposite == 0)
    #expect(competing.flow.netTransfers == -125)
}
