// Compile with the FinanceCore sources and -O. Synthetic in-memory projections only.
// No workspace, account data, UI, statement parsing, or persistence is involved.
import Foundation

@main
struct BenchmarkLedger {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2019, month: 1, day: 1))!
        let end = calendar.date(byAdding: .year, value: 5, to: start)!.addingTimeInterval(-1)
        let account = FinancialAccount(id: "a", name: "Checking", institution: "Example", kind: .checking,
                                       currency: "USD", balance: 24_000, asOf: end)
        let opening = AccountBalance(accountID: "a", date: start.addingTimeInterval(-1), amount: 0)
        var data = LedgerSnapshot(accounts: [account], balances: [opening])
        var overlay = LedgerOverlay()
        overlay.evidence.intervals = [.init(accountID: "a", firstDay: start, lastDay: end)]
        for month in 0..<60 {
            let first = calendar.date(byAdding: .month, value: month, to: start)!
            let last = calendar.date(byAdding: .month, value: 1, to: first)!.addingTimeInterval(-1)
            data.balances.append(.init(accountID: "a", date: last, amount: Decimal(400 * (month + 1))))
            for index in 0..<100 {
                let day = calendar.date(byAdding: .day, value: index % 28, to: first)!
                data.transactions.append(.init(id: String(month * 100 + index), accountID: "a", date: day,
                    merchant: index == 0 ? "Payroll" : "Store", amount: index == 0 ? 1390 : -10,
                    category: index == 0 ? "Paycheck" : "Groceries"))
            }
        }
        let scope = ReportScope(currency: "USD", through: end, calendar: calendar)
        let built = EconomicLedger(snapshot: data, overlay: overlay, calendar: calendar)
        func measure(_ label: String, _ work: () -> Decimal?) {
            var durations = [Double]()
            for _ in 0..<30 {
                let before = DispatchTime.now().uptimeNanoseconds
                let total = work()
                let elapsed = DispatchTime.now().uptimeNanoseconds - before
                precondition(total == 24_000)
                durations.append(Double(elapsed) / 1_000_000)
            }
            print(label, String(format: "p95 %.1f ms", durations.sorted()[28]))
        }
        measure("Legacy rebuild and balance check") {
            let legacy = data.presented(with: overlay)
            let analytics = LedgerAnalytics(snapshot: legacy.snapshot, calendar: calendar)
            guard analytics.balanceComparison(through: end).mismatchCount == 0 else { return nil }
            return analytics.cashFlow(through: end).netSavings
        }
        measure("Journal rebuild and report") {
            EconomicLedger(snapshot: data, overlay: overlay, calendar: calendar).report(scope).netSavings
        }
        measure("Report reusing journal") { built.report(scope).netSavings }
    }
}
