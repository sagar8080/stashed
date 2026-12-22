import SwiftUI
import FinanceCore

private let standardCategories = ["Groceries", "Dining", "Shopping", "Housing", "Utilities", "Transport", "Subscriptions", "Health", "Entertainment", "Other"]

@MainActor
func planningCategories(state: AppState, selected: String) -> [String] {
    let names = standardCategories + state.preferences.budgets.filter { $0.isInCurrency(state.currency) }.map(\.category) +
        state.planningCategoryNames
    var choices = [SpendingCategory.key(selected): selected]
    // A group can be budgeted as a whole, so spending groups are offered beside their categories.
    let groups = state.categoryGroups.map(\.name).filter { !["Income", "Transfers", "Adjustments", CategoryCatalog.customGroup].contains($0) }
    for name in groups + names {
        let key = SpendingCategory.key(name)
        if !key.isEmpty, choices[key] == nil, state.overlay.hiddenCategories[key] == nil { choices[key] = name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    return choices.values.sorted()
}

enum PlanEditor: Identifiable {
    case budget(BudgetLimit?), goal(SavingsPlan?), card(CardPreference?)
    var id: String {
        switch self {
        case .budget(let model): "budget" + (model?.id.uuidString ?? "")
        case .goal(let model): "goal" + (model?.id.uuidString ?? "")
        case .card(let model): "card" + (model?.id.uuidString ?? "")
        }
    }
    var title: String {
        switch self {
        case .budget(let x): x == nil ? "New budget" : "Edit budget"
        case .goal(let x): x == nil ? "New savings goal" : "Edit savings goal"
        case .card(let x): x == nil ? "Add a rewards card" : "Edit rewards card"
        }
    }
}

struct PlanEditorView: View {
    let state: AppState, editor: PlanEditor
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var category = "Groceries"
    @State private var value = ""
    @State private var second = ""
    @State private var third = ""
    @State private var fee = "0"
    @State private var cap = ""
    @State private var promo = false
    @State private var begins = Date()
    @State private var ends = Date()
    @State private var accountID = ""
    @State private var confirmDelete = false
    var categories: [String] {
        planningCategories(state: state, selected: category)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.x5) {
            Text(editor.title).font(PlanningType.title).foregroundStyle(PS.ink)
            Form {
                switch editor {
                case .budget:
                    categoryPicker
                    TextField("Monthly limit (\(state.currency))", text: $value).accessibilityIdentifier("plan-value")
                case .goal:
                    TextField("Goal name", text: $name).accessibilityIdentifier("plan-name")
                    TextField("Target (\(state.currency))", text: $value).accessibilityIdentifier("plan-value")
                    TextField("Saved so far", text: $second).accessibilityIdentifier("plan-second")
                    TextField("Monthly contribution", text: $third).accessibilityIdentifier("plan-third")
                case .card:
                    TextField("Card name", text: $name).accessibilityIdentifier("plan-name")
                    TextField("Base cashback (%)", text: $value).accessibilityIdentifier("plan-value")
                    categoryPicker
                    TextField("Category cashback (%)", text: $second).accessibilityIdentifier("plan-second")
                    TextField("Monthly bonus spend limit (optional)", text: $cap)
                    Toggle("Limited-time category rate", isOn: $promo)
                    if promo {
                        DatePicker("Starts", selection: $begins, displayedComponents: .date)
                        DatePicker("Through", selection: $ends, displayedComponents: .date)
                    }
                    Picker("Account", selection: $accountID) {
                        Text("Unlinked").tag("")
                        ForEach(state.snapshot.accounts.filter { $0.kind == .credit && $0.currency.uppercased() == state.currency }) { Text(state.label(for: $0)).tag($0.id) }
                    }.accessibilityIdentifier("plan-account")
                    TextField("Annual fee (\(state.currency))", text: $fee).accessibilityIdentifier("plan-fee")
                }
            }.textFieldStyle(.roundedBorder)
            HStack {
                if editing {
                    Button("Delete…", role: .destructive) { confirmDelete = true }.accessibilityIdentifier("plan-delete")
                }
                Spacer()
                Button("Cancel") { dismiss() }.accessibilityIdentifier("plan-cancel").keyboardShortcut(.cancelAction)
                Button("Save") { save() }.accessibilityIdentifier("plan-save").keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(Space.x6).frame(width: 440).background(PS.panel).tint(PS.accent)
        .onAppear { populate() }
        .confirmationDialog("Delete this item?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { delete() }.accessibilityIdentifier("plan-confirm-delete")
            Button("Cancel", role: .cancel) {}
        }
    }

    private var categoryPicker: some View {
        Picker("Category", selection: $category) { ForEach(categories, id: \.self) { Text($0).tag($0) } }.accessibilityIdentifier("plan-category")
    }
    private var valid: Bool {
        guard let first = parsedDecimal(value) else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch editor {
        case .budget(let prior):
            return parsedMoney(value, currency: state.currency) != nil && first > 0 && !state.preferences.budgets.contains { $0.isInCurrency(state.currency) && SpendingCategory.key($0.category) == SpendingCategory.key(category) && $0.id != prior?.id }
        case .goal:
            guard parsedMoney(value, currency: state.currency) != nil, let saved = parsedMoney(second, currency: state.currency),
                  let monthly = parsedMoney(third, currency: state.currency) else { return false }
            return !trimmed.isEmpty && first > 0 && saved >= 0 && monthly >= 0
        case .card(let prior):
            guard let bonus = parsedDecimal(second), let annual = parsedMoney(fee, currency: state.currency),
                  cap.isEmpty || (parsedMoney(cap, currency: state.currency) ?? 0) > 0,
                  !promo || Calendar.current.startOfDay(for: begins) <= Calendar.current.startOfDay(for: ends) else { return false }
            return !trimmed.isEmpty && (0...100).contains(first) && (0...100).contains(bonus) && annual >= 0 &&
                (accountID.isEmpty || !state.preferences.cards.contains { $0.accountID == accountID && $0.id != prior?.id })
        }
    }
    private var editing: Bool {
        switch editor { case .budget(let x): x != nil; case .card(let x): x != nil; case .goal(let x): x != nil }
    }
    private func populate() {
        func str(_ n: Decimal) -> String { NSDecimalNumber(decimal: n).stringValue }
        switch editor {
        case .budget(let x):
            if let x { category = x.category; value = str(x.limit) }
            else {
                let available = categories.filter { item in
                    !state.preferences.budgets.contains { $0.isInCurrency(state.currency) && SpendingCategory.key($0.category) == SpendingCategory.key(item) }
                }
                category = available.contains("Groceries") ? "Groceries" : available.first ?? category
            }
        case .goal(let x):
            if let x { name = x.name; value = str(x.target); second = str(x.saved); third = str(x.monthly) }
            else { second = "0"; third = "0" }
        case .card(let x):
            if let x {
                cap = x.terms?.monthlySpendCap.map(str) ?? ""
                promo = x.terms?.from != nil
                begins = x.terms?.from ?? Date()
                ends = x.terms?.through ?? Date()
                name = x.name; value = str(x.baseRate); category = x.category; second = str(x.bonusRate); fee = str(x.annualFee); accountID = x.accountID ?? "" }
            else {
                let available = state.snapshot.accounts.filter { account in
                    account.kind == .credit && account.currency.uppercased() == state.currency && !state.preferences.cards.contains { $0.accountID == account.id }
                }
                if available.count == 1 { accountID = available[0].id }
            }
        }
    }
    private func save() {
        guard valid, let first = parsedDecimal(value) else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = state.updatePreferences { prefs in
            switch editor {
            case .budget(let x):
                let item = BudgetLimit(id: x?.id ?? UUID(), category: category, limit: first, currency: state.currency)
                if let i = prefs.budgets.firstIndex(where: { $0.id == item.id }) { prefs.budgets[i] = item }
                else { prefs.budgets.append(item) }
            case .goal(let x):
                guard let saved = parsedMoney(second, currency: state.currency),
                      let monthly = parsedMoney(third, currency: state.currency) else { return }
                let item = SavingsPlan(id: x?.id ?? UUID(), name: title, target: first, saved: saved, monthly: monthly, currency: state.currency)
                if let i = prefs.goals.firstIndex(where: { $0.id == item.id }) { prefs.goals[i] = item }
                else { prefs.goals.append(item) }
            case .card(let x):
                guard let bonus = parsedDecimal(second), let annual = parsedMoney(fee, currency: state.currency) else { return }
                var item = CardPreference(id: x?.id ?? UUID(), name: title, baseRate: first, category: category, bonusRate: bonus, accountID: accountID.isEmpty ? nil : accountID, annualFee: annual, currency: state.currency)
                if !cap.isEmpty || promo {
                    item.terms = BonusTerms(monthlySpendCap: parsedMoney(cap, currency: state.currency),
                                            from: promo ? begins : nil, through: promo ? ends : nil)
                }
                if let i = prefs.cards.firstIndex(where: { $0.id == item.id }) { prefs.cards[i] = item }
                else { prefs.cards.append(item) }
            }
        }
        if written { dismiss() }
    }
    private func delete() {
        let written = state.updatePreferences { prefs in
            switch editor {
            case .budget(let x): prefs.budgets.removeAll { $0.id == x?.id }
            case .goal(let x): prefs.goals.removeAll { $0.id == x?.id }
            case .card(let x): prefs.cards.removeAll { $0.id == x?.id }
            }
        }
        if written { dismiss() }
    }
}

