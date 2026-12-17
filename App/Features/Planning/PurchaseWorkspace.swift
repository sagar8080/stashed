import SwiftUI
import SafariServices
import FinanceCore
import FinanceIntelligence

struct PurchaseWorkspace: View {
    @Bindable var state: AppState
    @State private var selected: CardPreference?

    var body: some View {
        let amount = parsedMoney(state.purchaseAmount, currency: state.currency) ?? 0
        let cards = planningCards(state)
        let ranked = PurchaseOptimizer.rankedCards(amount: amount, category: state.purchaseCategory, cards: cards.map(\.rule), fractionDigits: currencyDigits(state.currency))
        let mine = state.preferences.budgets.filter { $0.isInCurrency(state.currency) }
        let limit = mine.first { SpendingCategory.key($0.category) == SpendingCategory.key(state.purchaseCategory) }
            ?? mine.first { CategoryCatalog.covers($0.category, category: state.purchaseCategory, placements: state.overlay.categoryGroups) }
        VStack(alignment: .leading, spacing: Space.x5) {
            PlanningHeading(title: "Purchase comparison") {
                PlanAction(text: "Safari settings", icon: "safari", id: "shop-safari") {
                    Task {
                        do {
                            try await SFSafariApplication.showPreferencesForExtension(withIdentifier: (Bundle.main.bundleIdentifier ?? "com.stashed.personal") + ".SafariWebExtension")
                        } catch {
                            state.errorMessage = "Open Safari Settings and select Extensions to enable Stashed."
                        }
                    }
                }
            }
            PlanningRule()
            HStack(alignment: .top, spacing: Space.x6) {
                VStack(alignment: .leading, spacing: Space.x3) {
                    if !state.purchaseMerchant.isEmpty {
                        Label(state.purchaseMerchant, systemImage: "globe").font(.role(.bodyStrong))
                    }
                    Caption("Purchase amount in " + state.currency)
                    TextField("0.00", text: $state.purchaseAmount)
                        .textFieldStyle(.plain).font(PlanningType.number).foregroundStyle(Color.text)
                        .accessibilityLabel("Purchase amount in " + state.currency).accessibilityIdentifier("shop-amount")
                    PlanningRule()
                    Picker("Category", selection: $state.purchaseCategory) {
                        ForEach(planningCategories(state: state, selected: state.purchaseCategory), id: \.self) { Text($0).tag($0) }
                    }.accessibilityIdentifier("shop-category")
                    if !state.purchaseAmount.isEmpty && amount <= 0 { Text("Enter an amount greater than zero.").font(.role(.caption)).foregroundStyle(Color.accent) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Space.x2)
                PlanningDetail {
                    Caption("Current-month budget")
                    if let limit {
                        MonthlyReport(state: state, input: limit.category, currentMonth: true) { analytics, month, through, name in
                            analytics.budgetActivity(category: name, month: month, through: through).spent
                        } content: { spent in
                            let remaining = limit.limit - spent - max(0, amount)
                            Text(planningAmount(abs(remaining), state.currency)).font(PlanningType.number)
                                .foregroundStyle(remaining < 0 ? Color.accent : Color.text)
                            Text(remaining < 0 ? "over the \(limit.category.lowercased()) limit" : "left in \(limit.category.lowercased())")
                                .font(.role(.body))
                            PlanningDatum(label: "Before purchase", value: planningAmount(limit.limit - spent, state.currency))
                        }
                    } else {
                        Text("No category limit").font(PlanningType.title).foregroundStyle(Color.text)
                        Text("Set a \(state.purchaseCategory.lowercased()) budget to see the effect of this purchase.").font(.role(.body))
                    }
                    PlanAction(text: "Open budgets", icon: Destination.budgets.symbol, id: "shop-budgets") {
                        state.selectionDate = state.reference
                        state.destination = .budgets
                    }
                }.frame(minWidth: 205, idealWidth: 270, maxWidth: 310)
            }
            PlanningRule()
            PlanningHeading(title: "Estimated cashback") {
                PlanAction(text: "Manage cards", icon: "creditcard", id: "shop-cards") { state.destination = .cards }
            }
            if cards.isEmpty {
                Text("Add a reward program in \(state.currency) to compare your cards.").foregroundStyle(Color.textSecondary)
            } else if let top = ranked.first {
                ForEach(ranked) { result in
                    Button { selected = cards.first { $0.rule.id == result.id } } label: {
                        HStack(spacing: Space.x4) {
                            VStack(alignment: .leading, spacing: Space.x1) {
                                Text(result.card.name).fontWeight(.semibold)
                                Text(result.card.rate(for: state.purchaseCategory).formatted(.percent) + " cashback")
                                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                            }.frame(minWidth: 105, idealWidth: 155, maxWidth: 205, alignment: .leading)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.dataContext)
                                    Rectangle().fill(result.reward == top.reward ? Color.accent : Color.dataNeutral)
                                        .frame(width: top.reward > 0 ? g.size.width * amountValue(result.reward / top.reward) : 0)
                                }
                            }.frame(height: 5).accessibilityHidden(true)
                            Text(money(result.reward, state.currency, cents: true)).font(.role(.bodyStrong)).monospacedDigit()
                            Image(systemName: "chevron.right").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }.padding(.vertical, Space.x1).contentShape(Rectangle())
                    }.buttonStyle(.row)
                        .accessibilityLabel(result.card.name + " cashback estimate")
                        .accessibilityValue(money(result.reward, state.currency, cents: true))
                        .accessibilityIdentifier("shop-reward-" + result.id)
                }
                Text("Based on the base and category rates recorded for your cards.").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            } else {
                Text("Enter the purchase amount to compare cashback across your cards.").foregroundStyle(Color.textSecondary)
            }
        }.sheet(item: $selected) { card in
            PurchaseTerms(state: state, card: card, amount: amount, category: state.purchaseCategory)
        }
    }
}

private struct PurchaseTerms: View {
    let state: AppState, card: CardPreference, amount: Decimal, category: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let result = PurchaseOptimizer.rankedCards(amount: amount, category: category, cards: [card.rule],
                                                   fractionDigits: currencyDigits(state.currency)).first
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack {
                Text(card.name).font(PlanningType.title)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("shop-detail-close")
            }
            PlanningRule()
            PlanningDatum(label: "Purchase amount", value: planningAmount(amount, state.currency))
            PlanningDatum(label: "Category", value: category)
            PlanningDatum(label: SpendingCategory.key(card.category) == SpendingCategory.key(category) ? "Category rate" : "Base rate",
                          value: card.rule.rate(for: category).formatted(.percent))
            if let result { PlanningDatum(label: "Estimated cashback", value: money(result.reward, state.currency, cents: true)) }
            PlanningRule()
            PlanningDatum(label: "Annual fee", value: planningAmount(card.annualFee, state.currency))
            Text("The estimate applies the recorded cashback rate to this purchase and excludes the annual fee.")
                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
        }.padding(Space.x6).frame(width: 360).background(Color.canvas)
    }
}
