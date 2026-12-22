import FinanceCore
import FinanceIntelligence
import SwiftUI

/// What the month's figures were worked out to, once per ledger change.
struct MonthPicture: Equatable {
    let pace: SpendingPace
    let daily: [Decimal]
    let summary: MonthSummary
    let trends: [CategoryTrend]
    let flows: [MonthFlowValue]

    struct MonthFlowValue: Equatable { let month: Date; let income: Decimal; let spending: Decimal; var partial = false }

    nonisolated static func make(_ analytics: LedgerAnalytics, month: Date, through cutoff: Date) -> MonthPicture {
        let calendar = analytics.calendar
        let pace = analytics.spendingPace(month: month, through: cutoff)
        var before = Decimal.zero
        let daily = pace.current.map { total -> Decimal in defer { before = total }; return total - before }
        let flows: [MonthFlowValue] = (0..<6).compactMap { offset in
            guard let date = calendar.date(byAdding: .month, value: offset - 5, to: month) else { return nil }
            let flow = analytics.cashFlow(containing: date, through: cutoff)
            guard !flow.transactions.isEmpty else { return nil }
            // The same rule as the pace chart: a month is whole from its last day on.
            let partial = calendar.isDate(date, equalTo: cutoff, toGranularity: .month)
                && calendar.component(.day, from: cutoff) < (calendar.range(of: .day, in: .month, for: date)?.count ?? 0)
            return MonthFlowValue(month: date, income: flow.netIncome, spending: flow.netSpending, partial: partial)
        }
        return MonthPicture(pace: pace, daily: daily, summary: analytics.month(containing: month, through: cutoff),
                            trends: analytics.categoryTrends(ending: month, months: 6, through: cutoff), flows: flows)
    }
}

/// The findings a person should see without going looking, drawn: how the month is going, which days and
/// categories stand out, where the income went, the last six months, what is due, and what is worth acting on.
struct TodayInsights: View {
    let state: AppState
    /// Bills and pay the forecast expects, for the timeline.
    var events: [ForecastEvent]?
    var wide = true
    /// A past or chosen month to draw instead of the current one, with the last moment of it that counts.
    var period: (month: Date, end: Date)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var picture: MonthPicture?
    @State private var loaded: Query?
    @State private var findings: [FinancialInsight] = []

    private struct Query: Equatable {
        let revision: UInt64, currency: String, month: Date, cutoff: Date, today: Date
        let excludedBills: Set<String>, preferences: WorkspacePreferences
    }
    private var currency: String { state.currency }
    private var month: Date { period?.month ?? state.reference }
    /// So far as the records go: days after the last entry are unknown, not days of no spending.
    private var cutoff: Date {
        let end = period?.end ?? state.throughToday
        let covered = state.recordsThrough
        return Calendar.current.isDate(covered, equalTo: end, toGranularity: .month) ? min(end, covered) : end
    }

    var body: some View {
        let query = Query(revision: state.ledgerRevision, currency: currency,
                          month: Calendar.current.dateInterval(of: .month, for: month)!.start,
                          cutoff: cutoff, today: state.throughToday,
                          excludedBills: state.notRecurring, preferences: state.preferences)
        VStack(alignment: .leading, spacing: Metrics.sectionGap) {
            if let picture, loaded == query,
               picture.flows.contains(where: { Calendar.current.isDate($0.month, equalTo: month, toGranularity: .month) }) {
                VStack(alignment: .leading, spacing: Space.x3) {
                    if period == nil {
                        SectionHeader(month.formatted(.dateTime.month(.wide)) + (picture.pace.isPartial ? " through " + cutoff.formatted(.dateTime.month(.abbreviated).day()) : " in review"))
                        pair { paceCard(picture) } second: { heatCard(picture) }
                        pair { waterfallCard(picture) } second: { moversCard(picture) }
                        pair { flowCard(picture) } second: { dueCard }
                    } else {
                        // Overview already draws the cash flow and the balance; these add the shape of the month.
                        SectionHeader("The shape of " + month.formatted(.dateTime.month(.wide)))
                        pair { paceCard(picture) } second: { heatCard(picture) }
                        pair { moversCard(picture) } second: { flowCard(picture) }
                    }
                }
                if period == nil, !findings.isEmpty { worthKnowing }
            }
        }
        .task(id: query) {
            let analytics = state.analytics
            guard let drawn = try? await state.screenReport(for: query, build: {
                MonthPicture.make(analytics, month: query.month, through: query.cutoff)
            }), !Task.isCancelled else { return }
            withMotion(.value, reduceMotion: reduceMotion) { picture = drawn; loaded = query; findings = [] }
            if period == nil {
                let result = (try? await financialInsights(state, asOf: query.today, goals: state.preferences.goals)) ?? []
                guard !Task.isCancelled else { return }
                findings = result
            }
        }
        .accessibilityIdentifier("today-insights")
    }

    @ViewBuilder private func pair(@ViewBuilder _ first: () -> some View, @ViewBuilder second: () -> some View) -> some View {
        if wide {
            HStack(alignment: .top, spacing: Space.x3) { first(); second() }.fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: Space.x3) { first(); second() }
        }
    }

    private func card(_ title: String, _ message: String, opens destination: Destination? = nil, @ViewBuilder chart: () -> some View) -> some View {
        let drawn = chart()
        return Panel {
            VStack(alignment: .leading, spacing: Space.x3) {
                HStack(alignment: .firstTextBaseline) {
                    Caption(title)
                    Spacer(minLength: Space.x2)
                    if let destination {
                        Button("Open " + destination.rawValue) { open(destination) }
                            .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                    }
                }
                Text(message).font(.role(.heading)).fixedSize(horizontal: false, vertical: true)
                drawn
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func open(_ destination: Destination) {
        if destination == .transactions { state.openLedger(month: month); return }
        if destination == .overview { state.showOverview(month: month); return }
        if destination == .insights { state.selectionDate = month }
        state.destination = destination
    }

    // MARK: Cards

    private func paceCard(_ picture: MonthPicture) -> some View {
        let pace = picture.pace
        var message = money(pace.spent, currency) + " spent"
        if let before = pace.previousAtSameDay, before > 0 {
            let gap = pace.spent - before
            let earlier = (Calendar.current.date(byAdding: .month, value: -1, to: pace.month) ?? pace.month).formatted(.dateTime.month(.wide))
            let when = pace.isPartial ? " by this day" : ""
            message += abs(gap) < max(1, before / 50) ? ", level with " + earlier + when
                : ", " + money(abs(gap), currency) + (gap > 0 ? " more" : " less") + " than " + earlier + when
        }
        return card("Spending pace", message + ".", opens: .transactions) { PaceChart(pace: pace, currency: currency, height: 190) }
    }

    private func heatCard(_ picture: MonthPicture) -> some View {
        let daily = picture.daily
        let quiet = daily.filter { $0 == 0 }.count
        var message = daily.contains { $0 < 0 } ? "Refunds exceeded purchases on the marked days." : "No net spending recorded this month."
        if let top = daily.max(), top > 0, let index = daily.firstIndex(of: top),
           let first = Calendar.current.dateInterval(of: .month, for: month)?.start,
           let date = Calendar.current.date(byAdding: .day, value: index, to: first) {
            message = date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) + " was the heaviest day, " + money(top, currency) + "."
            if quiet > 0 { message += " Net spending was zero on " + AppState.count(quiet, "day") + "." }
        }
        return card("Day by day", message) {
            SpendHeatmap(daily: daily, month: month, currency: currency) { day in state.openLedger(day: day, flow: .spending) }
        }
    }

    private func waterfallCard(_ picture: MonthPicture) -> some View {
        let summary = picture.summary
        let shown = summary.spending.prefix(summary.spending.count == 6 ? 6 : 5)
        let remaining = summary.spending.dropFirst(shown.count)
        let rest = remaining.reduce(Decimal.zero) { $0 + $1.amount }
        var steps = [WaterfallStep(name: "Income", amount: summary.income, kind: .start, color: .gain)]
        steps += shown.map { WaterfallStep(name: $0.category, amount: $0.amount, kind: .down, color: .category($0.category)) }
        if rest > 0 { steps.append(WaterfallStep(name: "\(remaining.count) more", amount: rest, kind: .down, color: .dataNeutral)) }
        // Refunds beyond a category's own purchases come back in, so the steps land exactly on what is left.
        if summary.excessRefunds > 0 { steps.append(WaterfallStep(name: "Refunds", amount: summary.excessRefunds, kind: .up, color: .gain)) }
        let covered = state.analytics.hasStatementCoverage(from: Calendar.current.dateInterval(of: .month, for: month)?.start ?? month, through: cutoff)
        steps.append(WaterfallStep(name: covered ? "Left" : "Difference", amount: summary.saved, kind: .end, color: summary.saved >= 0 ? .gain : .loss))
        let message: String
        if !covered {
            message = "Based on recorded income and spending. Some statement dates are missing."
        } else if summary.income > 0 {
            let kept = (summary.saved / summary.income * 100) as Decimal
            let rounded = money(kept, currency)
            message = summary.saved >= 0 ? "For every \(money(100, currency)) that came in, about \(rounded) is left."
                : "Spending is " + money(-summary.saved, currency) + " ahead of income."
        } else {
            message = "No income recorded yet this month."
        }
        return card("Where the income went", message, opens: .overview) { WaterfallChart(steps: steps, currency: currency) }
    }

    private func moversCard(_ picture: MonthPicture) -> some View {
        let partial = picture.pace.isPartial
        let basis = picture.trends.map(\.basis.count).max() ?? 0
        let usualNote = basis == 0 ? "There is no earlier month on record to compare with."
            : "Usual is the average of the " + (basis == 1 ? "month" : String(basis) + " months") + " before"
                + (partial ? ", each counted through day " + String(picture.pace.current.count) + " so the comparison is like for like." : ".")
        let movers = picture.trends.filter { $0.hasUsual }
            .map { Divergence(name: $0.category, change: $0.change) }
            .filter { abs($0.change) >= 1 }
            .sorted { abs($0.change) > abs($1.change) }.prefix(7)
        let message: String
        if let top = movers.first {
            message = top.name + " is " + money(abs(top.change), currency) + (top.change > 0 ? " above" : " below")
                + (partial ? " its usual by this day." : " its usual month.")
        } else {
            message = basis == 0 ? "Nothing to compare with yet." : "Every category is at its usual level."
        }
        return card("Against a usual month", message, opens: .insights) {
            if movers.isEmpty {
                Text(usualNote).font(.role(.body)).foregroundStyle(Color.textSecondary)
            } else {
                DivergingBars(items: Array(movers), currency: currency) { item in state.openLedger(category: item.name, month: month, flow: .spending) }
                Caption(usualNote)
            }
        }
    }

    private func flowCard(_ picture: MonthPicture) -> some View {
        let flows = picture.flows.map { MonthFlow(month: $0.month, income: $0.income, spending: $0.spending, partial: $0.partial) }
        // Only months that are over are judged; one still running is drawn and marked "so far".
        let full = flows.filter { !$0.partial }
        let positive = full.filter { $0.saved > 0 }.count
        let message = full.isEmpty ? "No full month of records yet."
            : full.count == 1 ? "One full month of records so far."
            : positive == full.count ? "Money was left over in each of the last \(full.count) full months."
            : full.allSatisfy { $0.saved < 0 } ? "Spending passed income in each of the last \(full.count) full months."
            : "Money was left over in \(positive) of the last \(full.count) full months."
        return card("In and out", message, opens: .history) {
            InOutColumns(months: flows, currency: currency) { date in state.showOverview(month: date) }
        }
    }

    private var dueCard: some View {
        let start = Calendar.current.startOfDay(for: state.reference)
        // The forecast may run 60 or 90 days; this card promises 30.
        let last = Calendar.current.date(byAdding: .day, value: 30, to: start) ?? start
        let marks = (events ?? []).filter { $0.kind != .whatIf && $0.date >= start && $0.date < last }.map { DueMark(name: MerchantName.display($0.name), date: $0.date, amount: $0.amount) }
        let out = marks.filter { $0.amount < 0 }.reduce(Decimal.zero) { $0 - $1.amount }
        let count = marks.filter { $0.amount < 0 }.count
        let message = events == nil ? "No forecast available for this account." : count == 0 ? "No bills expected in the next 30 days."
            : AppState.count(count, "bill") + " totaling ~" + money(out, currency) + (count == 1 ? " is" : " are") + " due in the next 30 days."
        return card("Coming up", message, opens: .recurring) {
            if !marks.isEmpty {
                DueTimeline(marks: marks, start: start, days: 30, currency: currency)
                HStack(spacing: Space.x4) {
                    ChartKey("Pay, above the line") { Circle().strokeBorder(Color.gain, lineWidth: 2).frame(width: 9, height: 9) }
                    ChartKey("A bill, below it. Taller is larger") { Circle().fill(Color.accent).frame(width: 9, height: 9) }
                }.accessibilityHidden(true)
            }
        }
    }

    // MARK: Findings

    private var worthKnowing: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            SectionHeader("Worth knowing") {
                Button("All findings") { open(.insights) }.buttonStyle(.pressable).font(.role(.body)).foregroundStyle(Color.accent)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.x3, alignment: .top), count: wide ? 3 : 1), spacing: Space.x3) {
                ForEach(findings.prefix(6)) { finding in
                    Button { state.insightRequest = finding.id; open(.insights) } label: {
                        Panel {
                            VStack(alignment: .leading, spacing: Space.x2) {
                                Text(finding.title).font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                                Text(finding.detail).font(.role(.body)).foregroundStyle(Color.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true).lineLimit(4)
                                // Charges only, as sizes: a refund in the evidence is not a payment, and one merchant
                                // only, so the bars are one series.
                                let merchant = finding.evidence.first.map { MerchantName.key($0.merchant) }
                                let single = finding.evidence.allSatisfy { MerchantName.key($0.merchant) == merchant }
                                let amounts = single ? finding.evidence.filter { $0.amount < 0 }.prefix(8).reversed().map { -$0.amount } : []
                                if amounts.count > 1 {
                                    MiniBars(values: Array(amounts), tint: finding.evidence.first.map { Color.category($0.category) } ?? .accent)
                                        .frame(height: 30)
                                    Caption("The last " + String(amounts.count) + " charges, oldest first")
                                }
                                Spacer(minLength: 0)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.row(radius: Radius.container))
                    .accessibilityIdentifier("today-finding-" + finding.id)
                }
            }
        }
    }
}

/// Both screens share one result. Constructing the context scans recurring charges,
/// so that step must run on the same worker as the insight rules.
@MainActor func financialInsights(_ state: AppState, asOf date: Date, goals: [SavingsPlan]) async throws -> [FinancialInsight] {
    struct Request: Equatable, Sendable {
        let revision: UInt64, currency: String, date: Date, calendar: Calendar
        let goals: [SavingsPlan], cards: [CardPreference], placements: [String: String], excluded: Set<String>, credits: CardCreditBook
    }
    let request = Request(revision: state.ledgerRevision, currency: state.currency, date: date, calendar: .current,
                          goals: goals.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame },
                          cards: planningCards(state), placements: state.overlay.categoryGroups, excluded: state.notRecurring, credits: state.feature())
    let snapshot = state.snapshot, digits = currencyDigits(state.currency)
    return try await state.screenReport(for: request) {
        let used = request.credits.credits(for: request.cards, rows: snapshot.transactions, through: request.date, digits: digits, calendar: request.calendar)
        let rules = zip(request.cards, used).map { card, credits in (card, card.rule(request.placements).crediting(credits.use.amount)) }
        let linked = Dictionary(rules.compactMap { card, rule in card.accountID.map { ($0, rule) } },
                                uniquingKeysWith: { first, _ in first })
        let models = request.goals.map { SavingsGoal(name: $0.name, target: $0.target, saved: $0.saved, monthlyContribution: $0.monthly) }
        let context = FinancialContext(snapshot: snapshot, currency: request.currency, asOf: request.date, calendar: request.calendar,
                                       goals: models, cards: linked, availableCards: rules.map(\.1), notRecurring: request.excluded)
        return try await InsightEngine.evaluate(context: context)
    }
}
