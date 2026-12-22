import FinanceCore
import FinanceIntelligence
import SafariServices
import SwiftUI

/// Compares the cards held on one purchase. Amounts can arrive from the Safari extension.
struct PurchaseCalculator: View {
    @Bindable var state: AppState
    let plan: CardPlan

    var body: some View {
        let amount = parsedMoney(state.purchaseAmount, currency: state.currency) ?? 0
        let ranked = PurchaseOptimizer.rankedCards(amount: amount, category: state.purchaseCategory, merchant: state.purchaseMerchant, cards: plan.cards,
                                                   fractionDigits: currencyDigits(state.currency), date: plan.through, usage: plan.usage)
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Check a purchase", info: "Compares your cards on one amount, counting the limits already used.") {
                Button("Safari settings") { openSafari() }.accessibilityIdentifier("shop-safari")
                    .help("Turn on the Stashed extension to send a checkout total here")
            }
            HStack(spacing: Space.x3) {
                TextField("Amount in " + state.currency, text: $state.purchaseAmount).accessibilityLabel("Amount in " + state.currency).textFieldStyle(.roundedBorder).frame(width: 160)
                    .accessibilityIdentifier("shop-amount")
                Picker("Category", selection: $state.purchaseCategory) {
                    ForEach(planningCategories(state: state, selected: state.purchaseCategory), id: \.self) { Text($0).tag($0) }
                }.fixedSize().accessibilityIdentifier("shop-category")
                TextField("Merchant (optional)", text: $state.purchaseMerchant).accessibilityLabel("Merchant (optional)").textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    .accessibilityIdentifier("shop-merchant")
                Spacer(minLength: 0)
            }
            if !state.purchaseAmount.isEmpty && amount <= 0 { StatusLabel("Enter an amount greater than zero.", .attention) }
            if amount > 0 {
                VStack(spacing: 0) {
                    Rule()
                    ForEach(ranked) { result in
                        HStack(spacing: Space.x3) {
                            VStack(alignment: .leading, spacing: Space.x1) {
                                Text(result.card.name).font(.role(result.reward == ranked[0].reward ? .bodyStrong : .body))
                                Caption(explain(result, amount: amount))
                            }
                            Spacer(minLength: Space.x3)
                            Text((result.card.pointValue == nil ? "" : "~") + money(result.reward, state.currency, cents: true)).font(.role(.amountStrong)).accessibilityIdentifier("shop-reward-" + result.id)
                        }.padding(.vertical, Space.x3)
                        Rule()
                    }
                }
                budget(amount)
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("card-calculator")
    }

    private func explain(_ result: PurchaseReward, amount: Decimal) -> String {
        let rate = result.reward / amount
        func text(_ rate: Decimal) -> String { result.card.points(for: rate).map { cardRate($0, points: true) + " points" } ?? rateText(rate) }
        guard let rule = result.earning.rule else { return text(result.card.baseRate) + " on every purchase" }
        let bonus = text(rule.rate) + " on " + ruleNames(rule)
        // A limit partly used, or used up by this purchase, leaves a blended rate.
        return rate < rule.rate - Decimal(1) / 10000 ? bonus + ", up to the limit. About \(rateText(rate)) on this purchase" : bonus
    }

    /// What the purchase would leave in the budget that covers it.
    @ViewBuilder private func budget(_ amount: Decimal) -> some View {
        let budgets = state.preferences.budgets.filter { $0.isInCurrency(state.currency) }
        let match = budgets.first { SpendingCategory.key($0.category) == SpendingCategory.key(state.purchaseCategory) }
            ?? budgets.first { CategoryCatalog.covers($0.category, category: state.purchaseCategory, placements: state.overlay.categoryGroups) }
        if let match {
            MonthlyReport(state: state, input: PurchaseBudget(budget: match, rollover: state.budgetBook[match.id]), currentMonth: true) { analytics, month, through, plan in
                try analytics.standings(of: [plan.budget], rollovers: plan.rollover.map { [plan.budget.id: $0] } ?? [:], month: month, through: through, today: through)
            } content: { standings in
                let left = (standings.first?.left ?? 0) - amount
                Button {
                    state.selectionDate = state.reference
                    state.budgetRequest = match.id
                    state.destination = .budgets
                } label: {
                    HStack {
                        Text(left >= 0 ? "Leaves \(money(left, state.currency)) in \(match.category) this month"
                             : "Puts \(match.category) \(money(-left, state.currency)) over its limit this month")
                            .foregroundStyle(left < 0 ? Color.attention : Color.text)
                        Spacer()
                        RowDisclosure()
                    }.font(.role(.body)).padding(.vertical, Space.x2).contentShape(Rectangle())
                }.buttonStyle(.row).accessibilityIdentifier("shop-budgets")
            }
        }
    }

    private func openSafari() {
        Task {
            do {
                try await SFSafariApplication.showPreferencesForExtension(withIdentifier: (Bundle.main.bundleIdentifier ?? "com.stashed.personal") + ".SafariWebExtension")
            } catch {
                state.errorMessage = "Open Safari Settings and select Extensions to enable Stashed."
            }
        }
    }
}

private struct PurchaseBudget: Equatable, Sendable {
    let budget: BudgetLimit, rollover: BudgetRollover?
}
