import FinanceCore
import FinanceIntelligence
import Foundation

/// Parse bounded local planning questions. Leave unsupported constraints
/// and follow-ups to the chosen assistant. No holdings or receipt contents go to a model.
struct PlanningQuestion: Sendable {
    enum Topic: String, CaseIterable, Sendable {
        case runway = "How long would my cash last without income?"
        case debt = "How much do I owe on cards and loans?"
        case retirement = "How does my saved retirement plan look?"
        case holdings = "What is my unrealized gain or loss?"

        case savings = "Am I saving more than in the previous 90 days?"
        case shortfall = "Will I fall below my cash buffer?"
        case dividends = "How much did I receive in dividends?"
        case realized = "What are my realized gains?"
        case rewards = "Could I earn more cashback?"
    }
    static let runway = Topic.runway
    static let debt = Topic.debt
    let topic: Topic
    var reduction: Decimal = 0

    init?(question: String) {
        let clean = question.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "?!.,").union(.whitespacesAndNewlines))
        if let exact = Topic.allCases.first(where: { $0.rawValue.lowercased().dropLast() == clean }) { topic = exact; return }
        let words = clean.replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let scenarioPattern = #"^(?:how long (?:would|will|could) (?:my )?(?:cash|money|savings) last|what(?:'s| is) my (?:cash )?runway) if i (?:cut|reduce) (?:my )?(?:monthly )?(?:expenses|spending) by ([1-9][0-9]?|100)%(?: per month| a month)?$"#
        if let pattern = try? NSRegularExpression(pattern: scenarioPattern),
           let match = pattern.firstMatch(in: words,range: NSRange(words.startIndex...,in: words)),
           let range = Range(match.range(at:1),in:words), let n = Int(words[range]) {
            topic = .runway
            reduction = Decimal(n)
            return
        }
        switch words {
        case "how long could my money last", "how many months can i live on my savings", "what is my cash runway", "what's my runway", "how long will my savings last without income": topic = .runway
        case "how much debt do i have", "what's my total card and loan debt": topic = .debt
        case "show my retirement simulation", "show my retirement plan": topic = .retirement
        case "what are my unrealized gains", "show my unrealized gains": topic = .holdings
        case "am i saving more", "how have my savings changed", "is my spending outpacing my income": topic = .savings
        case "will i run out of money", "when might i go below my buffer", "which accounts might fall below their buffer": topic = .shortfall
        case "how much have i earned in dividends", "show my dividends", "what's my dividend income": topic = .dividends
        case "show my realized gains", "how much did i make from selling investments": topic = .realized
        case "how can i earn more cashback", "am i missing card rewards", "how much cashback did i miss": topic = .rewards
        default: return nil
        }
    }

    func answer(query: PulseQuery, analytics: LedgerAnalytics) throws -> String {
        let accounts = analytics.reportedAccounts(asOf: query.end)
        let investments = accounts.filter { $0.kind == .investment }
        func value(_ n: Decimal) -> String { money(n, query.currency, cents: true) }
        let ids = Set(investments.map(\.id))
        switch topic {
        case .shortfall:
            let forecasts = ForecastContext(analytics: analytics, bills: query.bills, through: query.end, records: query.records).cashForecasts
            guard !forecasts.isEmpty else { return "There’s no reliable cash forecast yet. I need recent cash balances and 13 weeks of history." }
            let risks = forecasts.compactMap { forecast -> String? in
                guard let date = forecast.shortfallDate,
                      let owner = accounts.first(where: { $0.id == forecast.accountID }) else { return nil }
                return "\(owner.name) could fall below \(value(forecast.floor)) on \(date.formatted(date:.abbreviated,time:.omitted))."
            }
            return "I checked \(forecasts.count) cash account forecasts for the next 90 days. " +
                (risks.isEmpty ? "None currently projects a buffer shortfall." : risks.joined(separator:" "))
        case .savings:
            let history = analytics.spendingHistory(through: query.end, feeds: query.feeds, samples: 91)
            guard let a = history.first?.window(90), let b = history.last?.window(90),
                  let before = a.saved, let after = b.saved else {
                return "I need two consecutive 90-day periods with coverage across your accounts to compare savings."
            }
            return "Income less spending was \(value(after)) in the last 90 days and \(value(before)) in the 90 days before that. Income changed by \(value(b.income - a.income)) and spending by \(value(b.spending - a.spending)). Transfers are excluded."
        case .rewards:
            let signals = MoneySignals(analytics: analytics, through: query.end, accounts: accounts, programs: query.cards, forecasts: [], feeds: query.feeds)
            guard query.cards.count >= 2, query.cards.contains(where: { $0.accountID != nil }) else { return "Set up two card programs and link a card to compare rewards." }
            return "On recorded purchases and refunds over 90 days, choosing the highest available rate each time could add \(value(signals.missed)) in estimated cashback. I included monthly limits and promotional dates. Fees and perks are separate."
        case .dividends, .realized:
            let events = ids.flatMap { query.records.investmentActivity[$0] ?? [] }.filter { $0.currency == query.currency && $0.date <= query.end }
            guard !events.isEmpty else { return "I need synced investment activity to answer that." }
            let scope = "This covers available activity at the last sync for each linked account, up to 365 days each."
            if topic == .dividends {
                let dividends = events.filter { $0.name == "dividend" }
                return "I found \(dividends.count) cash dividend entries totaling \(value(dividends.reduce(0) { $0 + $1.cash })). \(scope)"
            }
            let sales = events.filter { $0.kind == "sell" && $0.cash >= 0 }
            let gains = sales.compactMap { sale in query.records.saleBasis[sale.id].map { sale.cash - $0 } }
            guard !gains.isEmpty else { return "I need confirmed brokerage cost basis on at least one sale. Add it in investment activity." }
            return "Proceeds less confirmed cost were \(value(gains.reduce(0,+))) for \(gains.count) of \(sales.count) recorded sales. \(scope)"
        case .runway:
            let windows = analytics.spendingWindows(through: query.end, feeds: query.feeds)
            guard let rate = windows.first(where: { $0.id == 90 })?.daily, rate > 0 else {
                return "I need records spanning 90 days with positive net spending to estimate your runway."
            }
            guard let oldest = MoneySignals.cashDate(analytics: analytics, accounts: accounts, end: query.end) else {
                return "I need a balance from the last 31 days for all checking and savings accounts to apply the last 90 days of spending."
            }
            let daily = rate * (1 - reduction / 100)
            guard daily > 0 else { return "At zero spending, there’s no finite depletion date under this scenario." }
            let scenario = reduction > 0 ? "With a \(reduction.formatted())% spending cut, " : ""
            let cash = accounts.filter { [.checking,.savings].contains($0.kind) }.reduce(Decimal.zero) { $0 + $1.balance }
            let days = (max(0,cash) / daily).formatted(.number.precision(.fractionLength(1)))
            return scenario + (scenario.isEmpty ? "Your" : "your") + " reported cash of \(value(cash)) covers about \(days) days at \(value(daily)) a day. That uses the last 90 days of recorded spending after refunds. It is an estimate that assumes no new income and includes cash reserved for goals. The oldest balance used is from \(oldest.formatted(date: .abbreviated, time: .omitted))."
        case .debt:
            let debts = accounts.filter { [.credit,.loan].contains($0.kind) && $0.balance < 0 }
            let total = debts.reduce(Decimal.zero) { $0 - $1.balance }
            return "Reported cards and loans have \(value(total)) outstanding. Open Investments and choose Debt payoff to compare monthly payments and interest."
        case .retirement:
            guard let scenario = query.records.scenarios[query.currency],
                  let result = try scenario.simulate(start: investments.reduce(0) { $0 + $1.balance }) else {
                return "Save a retirement scenario in Investments first. Choose your timeline, contributions and spending."
            }
            return "\(result.successes) of \(result.trials) simulated paths covered \(value(scenario.spending)) a month for \(scenario.retirementYears) years after \(scenario.years) years of saving. This uses your saved real growth and volatility assumptions. After other income and taxes, the monthly withdrawal is \(value(scenario.requiredMonthlyWithdrawal))."
        case .holdings:
            guard query.records.incompleteDetails.isDisjoint(with: ids) else { return "Some investment details are missing or stale. Check the affected holdings before comparing gains." }
            let items = query.records.positions.filter { ids.contains($0.accountID) && $0.currency == query.currency }
            let gains = items.compactMap(\.gain)
            guard !gains.isEmpty else { return "I need a price and total cost for at least one holding to calculate unrealized gains." }
            return "Market value less cost is \(value(gains.reduce(0,+))) across \(gains.count) of \(items.count) recorded holdings. This uses the saved price dates and excludes holdings with missing cost."
        }
    }
}
