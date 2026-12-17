// Standalone synthetic property check. This program never opens a workspace.
// The reference ledger uses signed integer cents and inputs chosen before classification.
import Foundation

private struct Generator {
    var seed: UInt64
    mutating func next(_ bound: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 17) % UInt64(bound))
    }
}

@main
struct StressLedger {
    static func main() {
        let rounds = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 4000
        precondition((1...100_000).contains(rounds))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2024, month: 1, day: 1))!
        let dates = (0...367).map { start.addingTimeInterval(Double($0 - 1) * 86400) }
        let scope = ReportScope(currency: "USD", through: dates[367], calendar: calendar)
        let before = DispatchTime.now().uptimeNanoseconds
        var timings = [Double]()
        for iteration in 1...rounds {
            let clock = DispatchTime.now().uptimeNanoseconds
            var random = Generator(seed: UInt64(iteration))
            var rows = [LedgerTransaction]()
            var income = 0, expense = 0, moved = 0, cash = 0, savings = 0, active = 0
            func dollars(_ cents: Int) -> Decimal { Decimal(cents) / 100 }
            func post(_ amount: Int, _ category: String, _ day: Int, reserve: Bool = false, pending: Bool = false) {
                rows.append(.init(id: String(rows.count), accountID: reserve ? "reserve" : "cash", date: dates[day],
                                  merchant: category, amount: dollars(amount), category: category, isPending: pending))
                if !pending {
                    if reserve { savings += amount } else { cash += amount }
                }
            }
            for number in 0..<500 {
                let cents = random.next(100_000) + 1
                let day = random.next(365) + 1
                active += 1
                switch random.next(10) {
                case 0, 1: post(cents, "Payroll", day); income += cents
                case 2: post(-cents, "Salary", day); income -= cents
                case 3: post(cents, "Groceries", day); expense -= cents
                case 4: post(cents, "Interest", day, reserve: true); income += cents
                case 5, 6:
                    let value = (number + 1) * 100_000 + cents
                    let reverse = random.next(2) == 0
                    post(-value, "Transfer", day, reserve: reverse)
                    post(value, "Transfer", day + random.next(3), reserve: !reverse)
                    moved += value
                case 7: post(-cents, "Dining", day, pending: true); active -= 1
                default: post(-cents, "Groceries", day); expense += cents
                }
            }
            var snapshot = LedgerSnapshot(transactions: rows)
            var edits = LedgerOverlay()
            for (id, amount) in [("cash", cash), ("reserve", savings)] {
                snapshot.accounts.append(.init(id: id, name: id, institution: "Test", kind: id == "cash" ? .checking : .savings,
                                               currency: "USD", balance: dollars(amount), asOf: dates[367]))
                snapshot.balances.append(.init(accountID: id, date: dates[0], amount: 0))
                edits.evidence.intervals.append(.init(accountID: id, firstDay: dates[1], lastDay: dates[367]))
            }
            let ledger = EconomicLedger(snapshot: snapshot, overlay: edits, calendar: calendar)
            let report = ledger.report(scope)
            let flow = report.flow
            let branches = flow.operatingBranches
            let left = branches.sources.reduce(Decimal.zero) { $0 + abs(flow.amount(for: $1)) }
            let right = branches.uses.reduce(Decimal.zero) { $0 + abs(flow.amount(for: $1)) }
            guard ledger.events.count == active, ledger.events.allSatisfy(\.balances), left == right,
                  flow.netIncome == dollars(income), flow.netSpending == dollars(expense),
                  report.netSavings == dollars(income - expense), report.grossMovement == dollars(moved),
                  report.cashChange == dollars(cash + savings), report.balances.difference == 0,
                  report.inTransit == 0 else {
                print("Failed synthetic seed", iteration)
                exit(1)
            }
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - clock) / 1e6)
        }
        print("Verified", rounds * 500, "generated events, including pending exclusions. Seeds 1 through", rounds)
        print("Elapsed seconds", Double(DispatchTime.now().uptimeNanoseconds - before) / 1e9,
              "p95 ms per 500 events", timings.sorted()[Int(ceil(0.95 * Double(rounds))) - 1])
    }
}
