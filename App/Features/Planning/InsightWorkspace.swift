import SwiftUI
import FinanceCore
import FinanceIntelligence

struct InsightWorkspace: View {
    let state: AppState
    let editGoal: (SavingsPlan) -> Void
    @State private var insights: [FinancialInsight] = []
    @State private var selected: String?
    @State private var ready = false
    @State private var showAll = false

    private struct Query: Equatable {
        let revision: UInt64, currency: String, period: Date, cutoffDay: Date
    }

    var body: some View {
        let query = Query(revision: state.ledgerRevision, currency: state.currency, period: state.selectionDate,
                          cutoffDay: Calendar.current.startOfDay(for: state.periodEnd))
        let goals = state.preferences.goals.filter { $0.currency == state.currency && Calendar.current.isDate(state.reference, equalTo: state.selectionDate, toGranularity: .month) }
        VStack(alignment: .leading, spacing: 18) {
            PlanningHeading(title: "Financial review") {
                if ready { Text(insights.count.formatted() + (insights.count == 1 ? " finding" : " findings")).font(.callout).foregroundStyle(OverviewStyle.muted) }
            }
            PlanningRule()
            if !ready {
                ProgressView("Evaluating posted activity").controlSize(.small)
            } else if let insight = insights.first(where: { $0.id == selected }) ?? insights.first {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(insights) { item in
                            Button {
                                selected = item.id
                                showAll = false
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: symbol(item)).font(.callout).foregroundStyle(OverviewStyle.accent)
                                    Text(item.title).font(.system(size: 14, weight: .medium))
                                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    if item.id == insight.id { Image(systemName: "chevron.right").font(.caption2) }
                                }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(item.id == insight.id ? OverviewStyle.selection : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("insight-" + item.id)
                                .accessibilityAddTraits(item.id == insight.id ? .isSelected : [])
                            PlanningRule()
                        }
                    }.frame(minWidth: 166, idealWidth: 250, maxWidth: 330)
                    PlanningDetail {
                        OverviewCaption(title: family(insight))
                        Text(insight.title).font(PlanningType.title).foregroundStyle(OverviewStyle.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(insight.detail).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                        if let index = insight.goalIndex, goals.indices.contains(index) {
                            PlanAction(text: "Edit goal assumptions", icon: "pencil", id: "insight-goal") { editGoal(goals[index]) }
                        }
                        if !insight.evidence.isEmpty {
                            Divider()
                            OverviewCaption(title: "Supporting entries")
                            let rows = showAll ? insight.evidence : Array(insight.evidence.prefix(4))
                            ForEach(rows, id: \.planningKey) { row in PlanningEntry(row: row, state: state) }
                            if insight.evidence.count > 4 {
                                Button(showAll ? "Show fewer entries" : "Show all \(insight.evidence.count) entries") { showAll.toggle() }
                                    .accessibilityIdentifier("insight-more")
                            }
                        }
                    }.frame(maxWidth: .infinity)
                }
            } else {
                Text("No findings for this period").font(PlanningType.title).foregroundStyle(OverviewStyle.ink)
                Text("Recurring bills, spending changes, recorded reward programs and active savings goals are evaluated against this workspace’s records.")
                    .foregroundStyle(OverviewStyle.muted)
            }
        }.task(id: query) {
            ready = false
            let linked = Dictionary(planningCards(state).compactMap { card in card.accountID.map { ($0, card.rule) } }, uniquingKeysWith: { first, _ in first })
            let models = goals.map { SavingsGoal(name: $0.name, target: $0.target, saved: $0.saved, monthlyContribution: $0.monthly) }
            let context = FinancialContext(snapshot: state.snapshot, currency: state.currency, asOf: state.periodEnd, goals: models, cards: linked, availableCards: planningCards(state).map(\.rule))
            do {
                let results = try await InsightEngine.evaluate(context: context)
                try Task.checkCancellation()
                insights = results
                ready = true
            } catch is CancellationError {} catch {
                insights = []
                ready = true
                state.errorMessage = error.localizedDescription
            }
        }
    }

    private func family(_ item: FinancialInsight) -> String {
        switch item.id.components(separatedBy: ".").first {
        case "subscriptions", "bills": "Recurring bills"
        case "spending": "Spending patterns"
        case "cashflow": "Cash flow"
        case "rewards": "Credit card rewards"
        default: "Savings"
        }
    }

    private func symbol(_ item: FinancialInsight) -> String {
        switch family(item) {
        case "Recurring bills": "calendar"
        case "Spending patterns": "chart.bar.xaxis"
        case "Cash flow": "arrow.left.arrow.right"
        case "Credit card rewards": "creditcard"
        default: "flag"
        }
    }
}

