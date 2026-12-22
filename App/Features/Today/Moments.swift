import FinanceCore
import FinanceIntelligence
import SwiftUI

/// Moments already shown, so each is said once.
struct SeenMoments: WorkspaceFeature {
    static let key = "moments"
    var seen: Set<String> = []
    /// False until the first look. What was already reached by then isn't news.
    var started = false

    init() {}
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        seen = try values.decodeIfPresent(Set<String>.self, forKey: .seen) ?? []
        started = try values.decodeIfPresent(Bool.self, forKey: .started) ?? false
    }
}

extension AppState {
    /// Goals reached, loans paid off and, for the first two weeks of a month, the month before if every budget held.
    var moments: [Moment] {
        guard isReady else { return [] }
        let goals = preferences.goals.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }
        return MomentFinder.goals(goals) + MomentFinder.debts(snapshot, currency: currency) + [budgetMoment].compactMap { $0 }
    }

    private var budgetMoment: Moment? {
        let calendar = Calendar.current
        guard calendar.component(.day, from: reference) <= 14,
              let last = calendar.date(byAdding: .month, value: -1, to: reference),
              let month = calendar.dateInterval(of: .month, for: last),
              analytics.hasStatementCoverage(from: month.start, through: month.end.previousLedgerInstant) else { return nil }
        // The same room the Budgets screen gives the month: its own limit and what was carried in.
        guard let standings = try? analytics.standings(of: analytics.outerBudgets(preferences.budgets.filter { $0.isInCurrency(currency) }), rollovers: budgetBook.byBudget,
                                                      month: month.start, through: month.end.previousLedgerInstant, today: throughToday) else { return nil }
        let results = standings.map { MomentFinder.BudgetResult(limit: $0.room, spent: $0.activity.spent) }
        return MomentFinder.month(month.start, currency: currency, results: results, calendar: calendar)
    }

    /// The one moment to show now. The first look ever only takes note of what is already done.
    func nextMoment() -> Moment? {
        let found = moments, record = feature(SeenMoments.self)
        guard record.started else {
            updateFeature(SeenMoments.self) { $0.started = true; $0.seen.formUnion(found.map(\.id)) }
            return nil
        }
        return found.first { !record.seen.contains($0.id) }
    }
}

/// Its place, what happened and one button. It shows until the person puts it away.
struct MomentPanel: View {
    let state: AppState
    let moment: Moment

    private var words: (scene: Scenery, title: String, detail: String, action: String, destination: Destination) {
        switch moment.kind {
        case .goal(let name, let target):
            (.lake, "Goal reached", name + " has the whole " + planningAmount(target, state.currency) + ".", "See your goals", .savings)
        case .month(let start, let budgets, let left):
            (.terraces, start.formatted(.dateTime.month(.wide)) + " stayed on budget",
             (budgets == 1 ? "Your budget ended" : "All \(budgets) budgets ended") + " within the limit, with " + money(left, state.currency) + " left.",
             "See the month", .budgets)
        case .debt(let name):
            (.summit, name + " is paid off", "Its latest balance owes nothing.", "See what is left to pay", .portfolio)
        }
    }

    var body: some View {
        let words = words
        SceneryPanel(scene: words.scene, progress: 1, wordsLow: true) {
            VStack(alignment: .leading, spacing: Space.x3) {
                HStack {
                    Label("Done", systemImage: "checkmark.seal.fill").font(.role(.bodyStrong)).foregroundStyle(Color.positive)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }.help("Close").accessibilityLabel("Close").accessibilityIdentifier("moment-close")
                }
                Spacer(minLength: 0)
                Text(words.title).font(.role(.figureLead)).lineLimit(2).frame(maxWidth: 420, alignment: .leading).accessibilityAddTraits(.isHeader)
                Text(words.detail).font(.role(.body)).frame(maxWidth: 380, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                Button(words.action) {
                    if case .month(let start, _, _) = moment.kind { state.selectionDate = start }
                    close(); state.destination = words.destination
                }.buttonStyle(SceneryAction())
            }.foregroundStyle(Color.text)
        }
        .frame(height: 260).transition(.opacity)
        .accessibilityElement(children: .contain).accessibilityIdentifier("moment")
    }

    private func close() { state.updateFeature(SeenMoments.self) { $0.seen.insert(moment.id) } }
}
