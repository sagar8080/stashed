import Foundation
import Testing
@testable import FinanceCore

private let day = Date(timeIntervalSinceReferenceDate: 815_000_000)
private let ledger = LedgerSnapshot(
    accounts: [FinancialAccount(id: "c", name: "Joint Checking", institution: "Bank", kind: .checking, currency: "usd", balance: 0, asOf: day),
               FinancialAccount(id: "k", name: "Travel Card", institution: "Bank", kind: .credit, currency: "USD", balance: 0, asOf: day)],
    transactions: [
        LedgerTransaction(id: "1", accountID: "c", date: day, merchant: "Blue Bottle Coffee", amount: -4.5, category: "Dining", note: "with Sam"),
        LedgerTransaction(id: "2", accountID: "k", date: day.addingTimeInterval(86400), merchant: "Café Nero", amount: -12, category: "Dining"),
        LedgerTransaction(id: "3", accountID: "c", date: day.addingTimeInterval(2 * 86400), merchant: "Payroll", amount: 2400, category: "Income"),
        LedgerTransaction(id: "4", accountID: "k", date: day.addingTimeInterval(3 * 86400), merchant: "Airline", amount: Decimal(string: "-1234.56")!,
                          category: "Travel", isPending: true),
    ])

@Test func searchMatchesEveryWordAcrossFields() {
    func ids(_ query: LedgerQuery) -> [String] { query.results(in: ledger).map(\.id) }
    #expect(ids(LedgerQuery()) == ["1", "2", "3", "4"])
    #expect(ids(LedgerQuery(text: "cafe")) == ["2"])
    #expect(ids(LedgerQuery(text: "dining travel")) == ["2"])
    #expect(ids(LedgerQuery(text: "sam")) == ["1"])
    #expect(ids(LedgerQuery(text: "4.50")) == ["1"])
    #expect(ids(LedgerQuery(text: "$1,234.56")) == ["4"])
    #expect(ids(LedgerQuery(text: "  ")) == ["1", "2", "3", "4"])
    #expect(ids(LedgerQuery(accountIDs: ["k"], includesPending: false)) == ["2"])
    #expect(ids(LedgerQuery(categories: ["DINING"])) == ["1", "2"])
    #expect(ids(LedgerQuery(start: day.addingTimeInterval(86400), end: day.addingTimeInterval(3 * 86400))) == ["2", "3"])
    #expect(ids(LedgerQuery(minimum: 10, maximum: 1000, direction: .outflow)) == ["2"])
    #expect(ids(LedgerQuery(direction: .inflow)) == ["3"])
}

@Test func csvExportIsSafeForSpreadsheets() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    var rows = ledger.transactions
    rows[0].merchant = "=HYPERLINK(\"http://x\")"
    rows[1].note = "line one\nline \"two\", three"
    rows.append(LedgerTransaction(id: "5#split-1", accountID: "c", date: day, merchant: "-Costco", amount: -110, category: "@Groceries",
                                  splitParentID: "5"))
    let text = LedgerCSV.text(rows, accounts: ledger.accounts, calendar: calendar)
    let lines = text.components(separatedBy: "\r\n")
    #expect(lines[0] == "Date,Account,Merchant,Category,Amount,Currency,Status,Note,Split of,Transaction ID")
    #expect(lines[1] == "2026-10-29,Joint Checking,\"'=HYPERLINK(\"\"http://x\"\")\",Dining,-4.5,USD,Posted,with Sam,,1")
    #expect(text.contains("\"line one\nline \"\"two\"\", three\""))
    #expect(lines.contains("2026-11-01,Travel Card,Airline,Travel,-1234.56,USD,Pending,,,4"))
    #expect(lines.contains("2026-10-29,Joint Checking,'-Costco,'@Groceries,-110,USD,Posted,,5,"))
    #expect(text.hasSuffix("\r\n"))
    #expect(LedgerCSV.data(rows, accounts: ledger.accounts, calendar: calendar).starts(with: [0xEF, 0xBB, 0xBF]))
}
