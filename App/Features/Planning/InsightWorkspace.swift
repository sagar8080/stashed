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
        let revision: UInt64, currency: String, period: Date, cutoffDay: Date, excludedBills: Set<String>
        let preferences: WorkspacePreferences
    }

    var body: some View {
        let query = Query(revision: state.ledgerRevision, currency: state.currency, period: state.selectionDate,
                          cutoffDay: Calendar.current.startOfDay(for: state.periodEnd), excludedBills: state.reviewDecisions.notBills, preferences: state.preferences)
        let goals = state.preferences.goals.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame && Calendar.current.isDate(state.reference, equalTo: state.selectionDate, toGranularity: .month) }
        VStack(alignment: .leading, spacing: Metrics.sectionGap) {
            VStack(alignment: .leading, spacing: Space.x5) {
            PlanningHeading(title: "Financial review") {
                if ready { Text(insights.count.formatted() + (insights.count == 1 ? " finding" : " findings")).font(.role(.body)).foregroundStyle(Color.textSecondary) }
            }
            CoverageNote(AppState.count(state.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }.count, "account")
                         + ", records through " + min(state.periodEnd, state.recordsThrough).addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted))
            PlanningRule()
            if !ready {
                ProgressView("Checking for changes").controlSize(.small)
            } else if let insight = insights.first(where: { $0.id == selected }) ?? insights.first {
                HStack(alignment: .top, spacing: Space.x5) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(insights) { item in
                            Button {
                                selected = item.id
                                showAll = false
                            } label: {
                                HStack(spacing: Space.x3) {
                                    Image(systemName: symbol(item)).font(.role(.body)).foregroundStyle(Color.accent)
                                    Text(item.title).font(.role(.body))
                                        .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    if item.id == insight.id { Image(systemName: "chevron.right").font(.role(.caption)) }
                                }.padding(Space.x3).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(item.id == insight.id ? Color.accentWash : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.row).accessibilityIdentifier("insight-" + item.id)
                                .accessibilityAddTraits(item.id == insight.id ? .isSelected : [])
                            PlanningRule()
                        }
                    }.frame(minWidth: 166, idealWidth: 250, maxWidth: 330)
                    PlanningDetail {
                        Caption(family(insight))
                        Text(insight.title).font(PlanningType.title).foregroundStyle(Color.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(insight.detail).font(.role(.body)).fixedSize(horizontal: false, vertical: true)
                        if let index = insight.goalIndex, goals.indices.contains(index) {
                            PlanAction(text: "Edit goal assumptions", icon: "pencil", id: "insight-goal") { editGoal(goals[index]) }
                        }
                        if !insight.evidence.isEmpty {
                            Divider()
                            Caption("Supporting entries")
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
                Text("No findings for this period").font(PlanningType.title).foregroundStyle(Color.text)
                Text("Try another month to compare bills, rewards and progress toward your goals.")
                    .foregroundStyle(Color.textSecondary)
            }
            }.reportSurface()
            SpendingPatternsSection(state: state)
        }.task(id: query) {
            ready = false
            do {
                let results = try await financialInsights(state, asOf: state.periodEnd, goals: goals)
                try Task.checkCancellation()
                selected = state.insightRequest ?? selected
                state.insightRequest = nil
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

