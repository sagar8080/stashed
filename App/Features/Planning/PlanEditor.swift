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
            banner
            Text(editor.title).font(PlanningType.title).foregroundStyle(PS.ink)
            switch editor {
            case .budget:
                HStack(spacing: Space.x3) {
                    CategoryIcon(category: category, size: 32)
                    categoryPicker.labelsHidden().accessibilityLabel("Category")
                }
                bigAmount("Each month", field: "Monthly limit (\(state.currency))")
                if let usual = state.budgetSuggestions.first(where: { SpendingCategory.key($0.category) == SpendingCategory.key(category) }) {
                    HStack(spacing: Space.x2) {
                        Text("Usually about " + money(usual.typical, state.currency)).foregroundStyle(Color.textSecondary)
                        Button("Use " + money(usual.suggested, state.currency)) { value = NSDecimalNumber(decimal: usual.suggested).stringValue }
                            .controlSize(.small).accessibilityIdentifier("plan-usual")
                    }.font(.role(.body))
                }
            case .goal:
                TextField("Goal name", text: $name, prompt: Text("What are you saving for?")).accessibilityLabel("Goal name").textFieldStyle(.plain)
                    .font(.role(.title)).accessibilityIdentifier("plan-name")
                Rule()
                bigAmount("Target", field: "Target (\(state.currency))")
                HStack(spacing: Space.x4) {
                    small("Saved so far", text: $second, id: "plan-second")
                    small("Monthly contribution", text: $third, id: "plan-third")
                }
                Text(outlook).font(.role(.body)).foregroundStyle(Color.textSecondary).accessibilityIdentifier("plan-outlook")
            }
            HStack {
                if editing {
                    Button("Delete…", role: .destructive) { confirmDelete = true }.accessibilityIdentifier("plan-delete")
                }
                Spacer()
                Button("Cancel") { dismiss() }.accessibilityIdentifier("plan-cancel").keyboardShortcut(.cancelAction)
                Button("Save") { save() }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("plan-save").keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }.padding(Space.x6).frame(width: 440).background(PS.panel).tint(PS.accent)
        .onAppear { populate() }
        .confirmationDialog("Delete this item?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { delete() }.accessibilityIdentifier("plan-confirm-delete")
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The place this plan belongs to. A goal's balloon climbs as the amounts are typed.
    private var banner: some View {
        var scene = Scenery.terraces, progress = 0.0
        if case .goal = editor {
            scene = .lake
            if let target = parsedMoney(value, currency: state.currency), target > 0, let saved = parsedMoney(second, currency: state.currency) {
                progress = amountValue(saved / target)
            }
        }
        return SceneryView(scene: scene, progress: progress).frame(height: 132).padding([.horizontal, .top], -Space.x6)
    }

    private func bigAmount(_ label: String, field: String) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(label)
            HStack(alignment: .firstTextBaseline, spacing: Space.x1) {
                Text(money(0, state.currency).replacingOccurrences(of: "0", with: "")).foregroundStyle(Color.textSecondary).accessibilityHidden(true)
                TextField(field, text: $value, prompt: Text("0").foregroundStyle(Color.textTertiary)).accessibilityLabel(field).textFieldStyle(.plain).accessibilityIdentifier("plan-value")
            }.font(.role(.display))
        }
    }

    private func small(_ label: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(label)
            TextField(label, text: text).accessibilityLabel(label).labelsHidden().textFieldStyle(.roundedBorder).font(.role(.amount)).accessibilityIdentifier(id)
        }
    }

    /// What the amounts so far come to, as they are typed.
    private var outlook: String {
        guard let target = parsedMoney(value, currency: state.currency), target > 0, let saved = parsedMoney(second, currency: state.currency),
              let monthly = parsedMoney(third, currency: state.currency) else { return "Enter a target to see when you could reach it." }
        if saved >= target { return "Already reached." }
        guard let date = SavingsGoal(name: name, target: target, saved: saved, monthlyContribution: monthly).projectedDate(from: state.reference) else {
            return "Leave the monthly amount at 0 and drag the finish date on the chart later."
        }
        return "Reached around " + date.formatted(.dateTime.month(.wide).year()) + ", with no interest."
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
                let usual = state.budgetSuggestions.map(\.category).first { available.contains($0) }
                category = available.contains("Groceries") ? "Groceries" : usual ?? available.first ?? category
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

