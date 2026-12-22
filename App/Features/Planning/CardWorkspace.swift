import SwiftUI
import FinanceCore
import FinanceIntelligence

struct CardWorkspace: View {
    let state: AppState
    let edit: (CardPreference?) -> Void
    @State private var selection: UUID?

    var body: some View {
        let cards = planningCards(state)
        VStack(alignment: .leading, spacing: Space.x5) {
            PlanningHeading(title: "Reward programs") {
                PlanAction(text: "Add card", icon: "plus", id: "card-new") { edit(nil) }
            }
            PlanningRule()
            if let card = cards.first(where: { $0.id == selection }) ?? cards.first {
                Picker("Card", selection: Binding(get: { card.id }, set: { selection = $0 })) {
                    ForEach(cards) { Text($0.name).tag($0.id) }
                }.frame(maxWidth: 360, alignment: .leading).accessibilityIdentifier("card-picker")
                let account = state.snapshot.accounts.first { $0.id == card.accountID }
                let digits = currencyDigits(state.currency)
                MonthlyReport(state: state, input: card) { analytics, month, through, program -> [RecordedReward] in
                    guard let id = program.accountID else { return [] }
                    let entries = AppState.entries(in: analytics.snapshot, currency: analytics.currency, month: month,
                                                   through: through, allTime: false, selection: nil)
                        .filter { $0.accountID == id }
                        .sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
                    return program.rule(analytics.placements).recordedRewards(on: entries, accountID: id, fractionDigits: digits)
                } content: { activity in
                    HStack(alignment: .top, spacing: Space.x6) {
                        VStack(alignment: .leading, spacing: Space.x2) {
                            Caption("Estimated cashback")
                            if account != nil {
                                Text(money(activity.reduce(0) { $0 + $1.reward }, state.currency, cents: true))
                                    .font(PlanningType.number).accessibilityIdentifier("card-estimate")
                                Text("\(activity.count) eligible entries in \(state.selectionDate.formatted(.dateTime.month(.abbreviated).year()))")
                                    .font(.role(.body)).foregroundStyle(Color.textSecondary)
                            } else {
                                Text("Unlinked program").font(PlanningType.title)
                                Text("Link a credit account to estimate cashback on posted purchases.").font(.role(.body)).foregroundStyle(Color.textSecondary)
                            }
                            if let account {
                                PlanningRule().padding(.top, Space.x1)
                                PlanningDatum(label: "Credit account", value: account.name)
                                PlanningDatum(label: "Institution", value: account.institution)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        PlanningDetail {
                            Text("Program terms").font(.role(.bodyStrong))
                            PlanningDatum(label: "Base cashback", value: card.baseRate.formatted() + "%")
                            PlanningDatum(label: card.category, value: card.bonusRate.formatted() + "%")
                            if let cap = card.terms?.monthlySpendCap {
                                PlanningDatum(label: "Monthly bonus limit", value: planningAmount(cap, state.currency))
                            }
                            if let first = card.terms?.from, let last = card.terms?.through {
                                PlanningDatum(label: "Offer dates", value: first.formatted(date: .abbreviated, time: .omitted) + " – " + last.formatted(date: .abbreviated, time: .omitted))
                            }
                            PlanningDatum(label: "Annual fee", value: planningAmount(card.annualFee, state.currency))
                            PlanAction(text: "Edit program", icon: "pencil", id: "card-edit") { edit(card) }
                        }.frame(minWidth: 210, idealWidth: 265, maxWidth: 310)
                    }
                    if let account {
                        PlanningRule()
                        PlanningHeading(title: "Reward activity") {
                            PlanAction(text: "View transactions", icon: Destination.transactions.symbol, id: "card-ledger") {
                                state.openLedger(accountID: account.id, month: state.selectionDate)
                            }
                        }
                        if activity.isEmpty {
                            Text("No eligible posted purchases or categorized refunds in this period.").foregroundStyle(Color.textSecondary)
                        } else {
                            HStack { Caption("Purchase"); Spacer(); Caption("Cashback estimate") }
                            if activity.count > 8 {
                                Caption("The 8 most recent of \(activity.count) entries. The total above counts all \(activity.count).")
                            }
                            ForEach(Array(activity.prefix(8)), id: \.transaction.id) { item in
                                Button { state.openLedger(transaction: item.transaction) } label: {
                                    HStack(spacing: Space.x3) {
                                        Text(item.transaction.date.formatted(.dateTime.month(.abbreviated).day())).font(.role(.caption))
                                        Text(item.transaction.displayName).font(.role(.bodyStrong)).lineLimit(2)
                                        Spacer()
                                        Text(money(item.transaction.amount, state.currency, cents: true)).foregroundStyle(Color.textSecondary)
                                        Text(money(item.reward, state.currency, cents: true)).monospacedDigit().frame(minWidth: 62, alignment: .trailing)
                                        RowDisclosure()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.row).accessibilityIdentifier("card-entry-" + item.transaction.id)
                                PlanningRule()
                            }
                        }
                    }
                }
            } else {
                EmptyMessage(symbol: "creditcard", title: "How much could your card earn?",
                             detail: "Add your rewards rate and annual fee. Link the card to see an estimate based on your purchases.")
            }
        }.onChange(of: cards.map(\.id)) { previous, current in
            if let added = current.first(where: { !previous.contains($0) }) { selection = added }
        }
    }

}
