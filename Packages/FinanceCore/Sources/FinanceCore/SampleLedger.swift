#if DEBUG
import Foundation

/// A self-contained fictional ledger. The reference date controls both month-to-date
/// activity and the dates of the latest balance reports.
public enum SampleLedger {
    public static func make(reference: Date = .now) -> LedgerSnapshot {
        let calendar = Calendar.current
        guard let interval = calendar.dateInterval(of: .month, for: reference) else { return LedgerSnapshot() }
        let accounts = [
            FinancialAccount(id: "sample.checking", name: "Everyday Checking", institution: "Harbor Bank", kind: .checking, currency: "USD", balance: Decimal(string: "6840.52")!, asOf: reference),
            FinancialAccount(id: "sample.savings", name: "High-Yield Savings", institution: "Harbor Bank", kind: .savings, currency: "USD", balance: 17250, asOf: reference),
            FinancialAccount(id: "sample.investment", name: "Investment Portfolio", institution: "Juniper Investments", kind: .investment, currency: "USD", balance: Decimal(string: "25974.48")!, asOf: reference),
            FinancialAccount(id: "sample.credit", name: "Everyday Cash Card", institution: "Atlas Card", kind: .credit, currency: "USD", balance: -1815, asOf: reference)
        ]

        var transactions: [LedgerTransaction] = []
        var balances: [AccountBalance] = []
        var running = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.balance) })
        // Work backward from known closing balances. Every posted transaction and
        // both sides of each internal transfer reconcile to the prior month end.
        for age in 0..<9 {
            guard let month = calendar.date(byAdding: .month, value: -age, to: interval.start),
                  let end = calendar.dateInterval(of: .month, for: month)?.end else { continue }
            let asOf = age == 0 ? reference : end.addingTimeInterval(-1)
            let yearMonth = calendar.dateComponents([.year, .month], from: month)
            let monthID = String(yearMonth.year!) + "-" + String(yearMonth.month!)
            let daysInMonth = calendar.range(of: .day, in: .month, for: month)!.count
            var rows: [LedgerTransaction] = []
            func post(_ day: Int, _ key: String, _ account: String, _ merchant: String, _ category: String, _ amount: Decimal) {
                guard let date = calendar.date(byAdding: .day, value: min(day, daysInMonth) - 1, to: month), date <= reference else { return }
                rows.append(LedgerTransaction(id: "sample." + monthID + "." + key, accountID: "sample." + account,
                                              date: date, merchant: merchant, amount: amount, category: category))
            }
            let groceryStores = ["Whole Foods Market", "Trader Joe’s", "Fresh Market", "Corner Market"]
            let restaurants = ["Sora Kitchen", "Juniper Café", "Little Italy", "Sunday Table", "Market Square Grill"]
            let shops = ["Uniqlo", "Field Notes", "Everlane", "REI", "Bookshop"]
            let shift = age % 4
            let spendingFactor = [100, 108, 97, 103, 94, 106, 99, 102, 96][age]
            func varied(_ dollars: Int) -> Decimal { Decimal(dollars * spendingFactor) / 100 }
            post(1, "salary-1", "checking", "Northstar Studio", "Income", 3250)
            post(15, "salary-2", "checking", "Northstar Studio", "Income", 3250)
            post(1, "rent", "checking", "Parkside Apartments", "Housing", -1700)
            for (index, amount) in [128, 159, 142, 191].enumerated() {
                let day = index == 3 ? 26 + shift : 1 + index * 6 + shift
                post(day, "groceries-\(index)", "credit", groceryStores[(age + index) % groceryStores.count],
                     "Groceries", -varied(amount))
            }
            for (index, amount) in [82, 125, 96, 75, 102].enumerated() {
                let day = index == 4 ? 30 - shift : 2 + index * 5 + shift
                post(day, "dining-\(index)", "credit", restaurants[(2 * age + index) % restaurants.count],
                     "Dining", -varied(amount))
            }
            post(12 + shift, "shopping-1", "credit", shops[age % shops.count], "Shopping", -varied(230))
            post(29 - shift, "shopping-2", "credit", shops[(age + 1) % shops.count], "Shopping", -varied(120))
            post(3, "transit", "checking", "Metro Transit", "Transport", -132)
            post(18 + shift, "fuel", "credit", "Shell", "Transport", -varied(143))
            post(5, "internet", "checking", "City Fiber", "Utilities", -65)
            post(17, "energy", "checking", "City Electric", "Utilities", -Decimal(string: "218.03")! - Decimal(age * 3))
            post(12, "spotify", "credit", "Spotify", "Subscriptions", -Decimal(string: "12.99")!)
            post(20, "netflix", "credit", "Netflix", "Subscriptions", -Decimal(string: age < 2 ? "17.99" : "15.49")!)
            post(24, "apple", "credit", "Apple TV+", "Subscriptions", -Decimal(string: "10.99")!)
            post(7, "gym", "checking", "Movement Club", "Health", -45)
            post(21 - shift, "pharmacy", "checking", "Neighborhood Pharmacy", "Health", -varied(55))
            if age == 4 {
                post(16, "vacation", "credit", "Alpine Lodge", "Travel", -3490)
            }
            if age == 2 {
                post(16, "bonus", "checking", "Northstar Studio · Bonus", "Income", 1800)
            }
            if age == 6 {
                post(8, "insurance", "checking", "Harbor Mutual", "Insurance", -875)
            }
            post(26, "save-out", "checking", "High-Yield Savings", "Transfer", -1250)
            post(26, "save-in", "savings", "Everyday Checking", "Transfer", 1250)
            post(27, "invest-out", "checking", "Investment Portfolio", "Transfer", -900)
            post(27, "invest-in", "investment", "Everyday Checking", "Transfer", 900)
            let paymentDate = calendar.date(byAdding: .day, value: 27, to: month)!
            let cardSpend = -rows.filter { $0.accountID == "sample.credit" && $0.date < paymentDate }.reduce(Decimal.zero) { $0 + $1.amount }
            post(28, "card-out", "checking", "Everyday Cash Card", "Credit Card Payment", -cardSpend)
            post(28, "card-in", "credit", "Everyday Checking", "Credit Card Payment", cardSpend)
            // This fixture simulates one provider balance report per account each
            // day. Real imports retain only the observations their provider supplied.
            let byDay = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.date) }
            var day = calendar.startOfDay(for: asOf)
            var close = asOf
            while day >= month {
                for account in accounts {
                    balances.append(AccountBalance(accountID: account.id, date: close, amount: running[account.id, default: 0]))
                }
                for row in byDay[day] ?? [] { running[row.accountID, default: 0] -= row.amount }
                close = day.addingTimeInterval(-1)
                day = calendar.startOfDay(for: close)
            }
            if age == 8 {
                for account in accounts {
                    balances.append(AccountBalance(accountID: account.id, date: close, amount: running[account.id, default: 0]))
                }
            }
            transactions.append(contentsOf: rows)
        }
        return LedgerSnapshot(accounts: accounts, transactions: transactions.sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }, balances: balances)
    }
}
#endif
