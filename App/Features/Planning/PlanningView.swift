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
        }.foregroundStyle(OverviewStyle.ink)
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
    static let number = Font.system(size: 35, weight: .medium).monospacedDigit()
    static let title = Font.system(size: 22, weight: .semibold)
}

struct PlanningRule: View {
    var body: some View { Rectangle().fill(OverviewStyle.rule).frame(height: 1).accessibilityHidden(true) }
}

struct PlanningHeading<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(OverviewStyle.ink)
            Spacer(minLength: 12)
            trailing()
        }
    }
}

struct PlanningDetail<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(OverviewStyle.subtle, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(OverviewStyle.rule.opacity(0.55)) }
    }
}

struct PlanningDatum: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(OverviewStyle.muted)
            Spacer(minLength: 10)
            Text(value).fontWeight(.medium).monospacedDigit().multilineTextAlignment(.trailing)
        }.font(.callout)
    }
}

struct PlanningEntry: View {
    let row: LedgerTransaction
    let state: AppState
    var body: some View {
        Button {
            state.openLedger(transaction: row)
        } label: {
            HStack(spacing: 9) {
                Text(row.date.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(OverviewStyle.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.merchant).lineLimit(2)
                    Text(row.category).font(.caption).foregroundStyle(OverviewStyle.muted)
                }
                Spacer(minLength: 7)
                Text(money(row.amount, state.currency, cents: true)).monospacedDigit()
                Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(OverviewStyle.accent)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("plan-entry-" + row.id)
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
