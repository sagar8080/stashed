import SwiftUI
import SafariServices
import FinanceCore
import FinanceIntelligence

struct PurchaseWorkspace: View {
    @Bindable var state: AppState
    @State private var selected: CardPreference?

    var body: some View {
        let amount = parsedDecimal(state.purchaseAmount) ?? 0
        let cards = planningCards(state)
        let ranked = PurchaseOptimizer.rankedCards(amount: amount, category: state.purchaseCategory, cards: cards.map(\.rule), fractionDigits: currencyDigits(state.currency))
        let limit = state.preferences.budgets.first { $0.currency == state.currency && SpendingCategory.key($0.category) == SpendingCategory.key(state.purchaseCategory) }
        VStack(alignment: .leading, spacing: 18) {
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
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    if !state.purchaseMerchant.isEmpty {
                        Label(state.purchaseMerchant, systemImage: "globe").font(.headline)
                    }
                    OverviewCaption(title: "Purchase amount · " + state.currency)
                    TextField("0.00", text: $state.purchaseAmount)
                        .textFieldStyle(.plain).font(PlanningType.number).foregroundStyle(OverviewStyle.ink)
                        .accessibilityLabel("Purchase amount in " + state.currency).accessibilityIdentifier("shop-amount")
                    PlanningRule()
                    Picker("Category", selection: $state.purchaseCategory) {
                        ForEach(planningCategories(state: state, selected: state.purchaseCategory), id: \.self) { Text($0).tag($0) }
                    }.accessibilityIdentifier("shop-category")
                    if !state.purchaseAmount.isEmpty && amount <= 0 { Text("Enter an amount greater than zero.").font(.caption).foregroundStyle(OverviewStyle.accent) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                PlanningDetail {
                    OverviewCaption(title: "Current-month budget")
                    if let limit {
                        let spent = state.analytics.budgetActivity(category: limit.category, month: state.reference, through: state.reference).spent
                        let remaining = limit.limit - spent - max(0, amount)
                        Text(planningAmount(abs(remaining), state.currency)).font(PlanningType.number)
                            .foregroundStyle(remaining < 0 ? OverviewStyle.accent : OverviewStyle.ink)
                        Text(remaining < 0 ? "over the \(limit.category.lowercased()) limit" : "left in \(limit.category.lowercased())")
                            .font(.callout)
                        PlanningDatum(label: "Before purchase", value: planningAmount(limit.limit - spent, state.currency))
                    } else {
                        Text("No category limit").font(PlanningType.title).foregroundStyle(OverviewStyle.ink)
                        Text("Set a \(state.purchaseCategory.lowercased()) budget to see the effect of this purchase.").font(.callout)
                    }
                    PlanAction(text: "Open budgets", icon: "arrow.up.right", id: "shop-budgets") {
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
                Text("Add a reward program in \(state.currency) to compare your cards.").foregroundStyle(OverviewStyle.muted)
            } else if let top = ranked.first {
                ForEach(ranked) { result in
                    Button { selected = cards.first { $0.rule.id == result.id } } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(result.card.name).fontWeight(.semibold)
                                Text(result.card.rate(for: state.purchaseCategory).formatted(.percent) + " cashback")
                                    .font(.caption).foregroundStyle(OverviewStyle.muted)
                            }.frame(minWidth: 105, idealWidth: 155, maxWidth: 205, alignment: .leading)
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Rectangle().fill(OverviewStyle.rule.opacity(0.45))
                                    Rectangle().fill(result.reward == top.reward ? OverviewStyle.accent : OverviewStyle.muted.opacity(0.54))
                                        .frame(width: top.reward > 0 ? g.size.width * amountValue(result.reward / top.reward) : 0)
                                }
                            }.frame(height: 5).accessibilityHidden(true)
                            Text(money(result.reward, state.currency, cents: true)).font(.headline).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(OverviewStyle.muted)
                        }.padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(result.card.name + " cashback estimate")
                        .accessibilityValue(money(result.reward, state.currency, cents: true))
                        .accessibilityIdentifier("shop-reward-" + result.id)
                }
                Text("Based on the base and category rates recorded for your cards.").font(.caption).foregroundStyle(OverviewStyle.muted)
            } else {
                Text("Enter the purchase amount to compare cashback across your cards.").foregroundStyle(OverviewStyle.muted)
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
        VStack(alignment: .leading, spacing: 14) {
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
                .font(.caption).foregroundStyle(OverviewStyle.muted)
        }.padding(22).frame(width: 360).background(OverviewStyle.paper)
    }
}
