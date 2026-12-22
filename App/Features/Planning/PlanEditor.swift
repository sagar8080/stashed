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
    case budget(BudgetLimit?), goal(SavingsPlan?)
    var id: String {
        switch self {
        case .budget(let model): "budget" + (model?.id.uuidString ?? "")
        case .goal(let model): "goal" + (model?.id.uuidString ?? "")
        }
    }
    var title: String {
        switch self {
        case .budget(let x): x == nil ? "New budget" : "Edit budget"
        case .goal(let x): x == nil ? "New savings goal" : "Edit savings goal"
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
        }
    }
    private var editing: Bool {
        switch editor { case .budget(let x): x != nil; case .goal(let x): x != nil }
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
            }
        }
        if written { dismiss() }
    }
    private func delete() {
        let written = state.updatePreferences { prefs in
            switch editor {
            case .budget(let x): prefs.budgets.removeAll { $0.id == x?.id }
            case .goal(let x): prefs.goals.removeAll { $0.id == x?.id }
            }
        }
        if written { dismiss() }
    }
}

