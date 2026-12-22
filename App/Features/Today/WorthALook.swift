import FinanceCore
import SwiftUI

/// One next step at a time, each in its own place. Figures come from saved goals only; the rest are invitations.
struct WorthALook: View {
    let state: AppState
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Step {
        let id: String, scene: Scenery, title: String, detail: String, action: String
        let destination: Destination
        var progress = 0.62
    }

    private var steps: [Step] {
        let preferences = state.preferences
        var steps: [Step] = []
        let goals = preferences.goals.filter { $0.currency.uppercased() == state.currency && $0.target > 0 }
        if let goal = goals.filter({ $0.saved < $0.target }).max(by: { $0.saved / $0.target < $1.saved / $1.target }) {
            let finish = SavingsGoal(name: goal.name, target: goal.target, saved: goal.saved, monthlyContribution: goal.monthly).projectedDate(from: state.reference)
            steps.append(Step(id: "goal", scene: .lake, title: planningAmount(goal.target - goal.saved, state.currency) + " to go",
                              detail: finish.map { goal.name + " arrives ~" + $0.formatted(.dateTime.month(.wide).year()) + " at " + planningAmount(goal.monthly, state.currency) + " a month." }
                                  ?? goal.name + " has no finish date yet. Choose a monthly amount to see one.",
                              action: "Open goals", destination: .savings, progress: amountValue(goal.saved / goal.target)))
        } else if goals.isEmpty {
            steps.append(Step(id: "goal", scene: .lake, title: "Make room for a goal", detail: "Set a savings target and see how soon you could get there.",
                              action: "Set a goal", destination: .savings))
        }
        if !preferences.budgets.contains(where: { $0.isInCurrency(state.currency) }) {
            steps.append(Step(id: "budget", scene: .terraces, title: "Plan the month ahead", detail: "Set one limit and watch it fill as the month goes on.",
                              action: "Set a budget", destination: .budgets))
        }
        steps.append(preferences.cards.isEmpty
            ? Step(id: "card", scene: .road, title: "Pick the right card", detail: "Add your cards to see the best one for each kind of purchase.", action: "Add cards", destination: .cards)
            : Step(id: "card", scene: .road, title: "Before the next purchase", detail: "Compare your cards on one amount.", action: "Open cards", destination: .cards))
        steps.append(Step(id: "invest", scene: .summit, title: "Take the long view", detail: "Try a monthly amount in Growth, with every assumption listed.",
                          action: "Open investments", destination: .portfolio))
        return steps
    }

    var body: some View {
        let steps = steps, step = steps[min(index, steps.count - 1)]
        SceneryPanel(scene: step.scene, progress: step.progress) {
            VStack(alignment: .leading, spacing: Space.x3) {
                HStack(spacing: Space.x2) {
                    Label("Worth a look", systemImage: "bookmark").font(.role(.bodyStrong)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    turn("chevron.left", "Previous suggestion", by: -1, of: steps.count)
                    turn("chevron.right", "Next suggestion", by: 1, of: steps.count)
                }
                VStack(alignment: .leading, spacing: Space.x2) {
                    Text(step.title).font(.role(.figureLead)).accessibilityIdentifier("worth-title")
                    Text(step.detail).font(.role(.body)).frame(maxWidth: 300, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
                Button(step.action) { state.destination = step.destination }.buttonStyle(SceneryAction())
                    .padding(.top, Space.x1).accessibilityIdentifier("worth-open")
                Spacer(minLength: 0)
            }.foregroundStyle(Color.text)
        }
        .frame(height: 300)
        .accessibilityElement(children: .contain).accessibilityIdentifier("worth-a-look")
    }

    private func turn(_ symbol: String, _ label: String, by change: Int, of count: Int) -> some View {
        Button { withMotion(.value, reduceMotion: reduceMotion) { index = (min(index, count - 1) + change + count) % count } } label: { Image(systemName: symbol) }
            .accessibilityLabel(label).accessibilityValue("\(min(index, count - 1) + 1) of \(count)").help(label)
    }
}
