import SwiftUI
import FinanceCore
import FinanceIntelligence

struct CardWorkspace: View {
    let state: AppState
    let edit: (CardPreference?) -> Void
    @State private var selection: UUID?

    var body: some View {
        let cards = planningCards(state)
        VStack(alignment: .leading, spacing: 18) {
            PlanningHeading(title: "Reward programs") {
                PlanAction(text: "Add card", icon: "plus", id: "card-new") { edit(nil) }
            }
            PlanningRule()
            if let card = cards.first(where: { $0.id == selection }) ?? cards.first {
                Picker("Card", selection: Binding(get: { card.id }, set: { selection = $0 })) {
                    ForEach(cards) { Text($0.name).tag($0.id) }
                }.fixedSize().accessibilityIdentifier("card-picker")
                let account = state.snapshot.accounts.first { $0.id == card.accountID }
                let activity = account.map { account in
                    card.rule.recordedRewards(on: state.periodTransactions.filter { $0.date <= state.periodEnd },
                                              accountID: account.id, fractionDigits: currencyDigits(state.currency))
                } ?? []
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 9) {
                        OverviewCaption(title: "Estimated cashback")
                        if account != nil {
                            Text(money(activity.reduce(0) { $0 + $1.reward }, state.currency, cents: true))
                                .font(PlanningType.number).accessibilityIdentifier("card-estimate")
                            Text("\(activity.count) eligible entries · \(state.selectionDate.formatted(.dateTime.month(.abbreviated).year()))")
                                .font(.callout).foregroundStyle(OverviewStyle.muted)
                        } else {
                            Text("Unlinked program").font(PlanningType.title)
                            Text("Link a credit account to estimate cashback on posted purchases.").font(.callout).foregroundStyle(OverviewStyle.muted)
                        }
                        if let account {
                            PlanningRule().padding(.top, 5)
                            PlanningDatum(label: "Credit account", value: account.name)
                            PlanningDatum(label: "Institution", value: account.institution)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    PlanningDetail {
                        Text("Program terms").font(.headline)
                        PlanningDatum(label: "Base cashback", value: card.baseRate.formatted() + "%")
                        PlanningDatum(label: card.category, value: card.bonusRate.formatted() + "%")
                        PlanningDatum(label: "Annual fee", value: planningAmount(card.annualFee, state.currency))
                        PlanAction(text: "Edit program", icon: "pencil", id: "card-edit") { edit(card) }
                    }.frame(minWidth: 210, idealWidth: 265, maxWidth: 310)
                }
                if let account {
                    PlanningRule()
                    PlanningHeading(title: "Reward activity") {
                        PlanAction(text: "Open ledger", icon: "arrow.up.right", id: "card-ledger") {
                            state.openLedger(accountID: account.id, month: state.selectionDate)
                        }
                    }
                    if activity.isEmpty {
                        Text("No eligible posted purchases or categorized refunds in this period.").foregroundStyle(OverviewStyle.muted)
                    } else {
                        HStack { OverviewCaption(title: "Purchase"); Spacer(); OverviewCaption(title: "Cashback estimate") }
                        ForEach(Array(activity.prefix(8)), id: \.transaction.id) { item in
                            Button { state.openLedger(transaction: item.transaction) } label: {
                                HStack(spacing: 12) {
                                    Text(item.transaction.date.formatted(.dateTime.month(.abbreviated).day())).font(.caption)
                                    Text(item.transaction.merchant).fontWeight(.medium).lineLimit(2)
                                    Spacer()
                                    Text(money(item.transaction.amount, state.currency, cents: true)).foregroundStyle(OverviewStyle.muted)
                                    Text(money(item.reward, state.currency, cents: true)).monospacedDigit().frame(minWidth: 62, alignment: .trailing)
                                    Image(systemName: "arrow.up.right").font(.caption2)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("card-entry-" + item.transaction.id)
                            PlanningRule()
                        }
                    }
                }
            } else {
                Text("Add the base rate, bonus category and annual fee from a card’s reward terms. Link a credit account to compare the rules with actual purchases.").foregroundStyle(OverviewStyle.muted)
            }
        }.onChange(of: cards.map(\.id)) { previous, current in
            if let added = current.first(where: { !previous.contains($0) }) { selection = added }
        }
    }

}
