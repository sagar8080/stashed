import SwiftUI
import FinanceCore

struct PlanningView: View {
    @Bindable var state: AppState
    @State private var editor: PlanEditor?

    var body: some View {
        Group {
            switch state.destination {
            case .budgets: BudgetWorkspace(state: state) { editor = .budget($0) }
            case .savings: GoalWorkspace(state: state) { editor = .goal($0) }
            case .cards: CardWorkspace(state: state) { editor = .card($0) }
            case .shopping: PurchaseWorkspace(state: state)
            case .insights: InsightWorkspace(state: state) { editor = .goal($0) }
            default: EmptyView()
            }
        }.foregroundStyle(PS.ink)
            .onChange(of: state.currency) { editor = nil }
            .sheet(item: $editor) { PlanEditorView(state: state, editor: $0) }
    }
}

@MainActor
func planningCards(_ state: AppState) -> [CardPreference] {
    state.preferences.cards.filter { card in
        let linked = state.snapshot.accounts.first { $0.id == card.accountID }
        return (linked?.currency ?? card.currency ?? "USD").uppercased() == state.currency
    }
}

enum PlanningType {
    static let number = PS.title.monospacedDigit()
    static let title = PS.heading
}

struct PlanningRule: View {
    var body: some View { Rule() }
}

struct PlanningHeading<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack {
            Text(title).font(PS.heading).foregroundStyle(PS.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.x3)
            trailing()
        }
    }
}

struct PlanningDetail<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: Space.x3, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PlanningDatum: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
            Text(label).foregroundStyle(Color.textSecondary)
            Spacer(minLength: Space.x2)
            Text(value).font(.role(.amount)).foregroundStyle(Color.text).multilineTextAlignment(.trailing)
        }.font(.role(.body))
    }
}

struct PlanningEntry: View {
    let row: LedgerTransaction
    let state: AppState
    var body: some View {
        Button {
            state.openLedger(transaction: row)
        } label: {
            HStack(spacing: Space.x2) {
                Text(row.date.formatted(.dateTime.month(.abbreviated).day())).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                CategoryIcon(category: row.category)
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(row.displayName).lineLimit(2)
                    Text(row.category).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Spacer(minLength: 7)
                Text(signedMoney(row.amount, state.currency, cents: true)).font(.role(.amount))
                    .foregroundStyle(Color.amount(row.amount, category: row.category))
                RowDisclosure()
            }.contentShape(Rectangle())
        }.buttonStyle(.row).accessibilityIdentifier("plan-entry-" + row.id)
    }
}

func planningAmount(_ n: Decimal, _ code: String) -> String {
    money(n, code, cents: n != Decimal(NSDecimalNumber(decimal: n).int64Value))
}

struct PlanAction: View {
    let text: String
    let icon: String
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Label(text, systemImage: icon) }.accessibilityIdentifier(id)
    }
}

extension LedgerTransaction {
    var planningKey: String { AppState.rowKey(self) }
}
