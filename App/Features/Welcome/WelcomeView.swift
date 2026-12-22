import FinanceCore
import SwiftUI

/// The first thing anyone sees: what Stashed is, and one button. It shows only while this Mac has no workspace.
struct WelcomeView: View {
    let state: AppState

    var body: some View {
        SceneryPanel(scene: .harbour, wordsLow: true) {
            VStack(alignment: .leading, spacing: Space.x4) {
                HStack(spacing: Space.x2) {
                    StashedMark().frame(width: 28, height: 28)
                    Text("Stashed").font(.role(.figure))
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                Text("Your money, in one place that only you can open").font(.role(.figureLead))
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 420, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: Space.x2) {
                    Label("Encrypted on this Mac, opened with Touch ID", systemImage: "touchid")
                    Label("No Stashed account, and nothing sent to us", systemImage: "hand.raised")
                }.font(.role(.body))
                HStack(spacing: Space.x4) {
                    Button("Set up Stashed") { Task { await state.openPersonal() } }
                        .buttonStyle(SceneryAction()).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("unlock-personal").disabled(state.isBusy)
                    Button("Restore from Backup…") { state.showingRestore = true }
                        .buttonStyle(TextLink()).disabled(state.isBusy).accessibilityIdentifier("restore-backup")
                }.padding(.top, Space.x2)
            }.foregroundStyle(Color.text)
        }
        .frame(maxWidth: 900, maxHeight: 560).padding(Metrics.screenInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain).accessibilityIdentifier("welcome")
    }
}

/// An open workspace with nothing in it: three ways to fill it, the quickest first.
struct FirstAccountView: View {
    let state: AppState
    let wide: Bool
    @State private var over = false

    var body: some View {
        VStack(alignment: .leading, spacing: PS.gap) {
            SceneryPanel(scene: .harbour, wordsLow: true) {
                VStack(alignment: .leading, spacing: Space.x3) {
                    Spacer(minLength: 0)
                    Text("Your first account").font(.role(.figureLead)).accessibilityAddTraits(.isHeader)
                    Text("Bring in your records and Stashed works out what is safe to spend, what is due and what needs a look.")
                        .font(.role(.body)).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }.foregroundStyle(Color.text)
            }.frame(height: 240)
            if wide { HStack(alignment: .top, spacing: PS.gap) { choices }.fixedSize(horizontal: false, vertical: true) }
            else { VStack(spacing: PS.gap) { choices } }
        }
    }

    @ViewBuilder private var choices: some View {
        choice("link", "Link your banks", "Posted transactions and balances, kept up to date by SimpleFIN.") {
            Button("Connect a bank") { state.add(.bank) }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("first-bank")
        }
        choice("tray.and.arrow.down", "Drop in statements", "PDF, CSV, OFX or QFX, as many as you like.", lit: over) {
            Button("Import a statement") { state.add(.file) }.accessibilityIdentifier("first-statement")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !state.isBusy, urls.contains(where: StatementDocument.supports) else { return false }
            state.addStatements(urls)
            return true
        } isTargeted: { over = $0 }
        choice("square.and.pencil", "Type a balance", "For an account no bank reports.") {
            Button("Add a balance") { state.add(.manual) }.accessibilityIdentifier("first-balance")
        }
    }

    private func choice(_ symbol: String, _ title: String, _ detail: String, lit: Bool = false,
                        @ViewBuilder action: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Image(systemName: symbol).pulseSymbol().accessibilityHidden(true)
            Text(title).font(PS.heading)
            Text(detail).font(.role(.body)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }.pulseCard(lit ? PS.tint : PS.panel)
    }
}

/// Which setup steps the person has put away.
struct FirstSteps: WorkspaceFeature {
    static let key = "first-steps"
    var skipped: Set<String> = []

    init() {}
    init(from decoder: any Decoder) throws {
        skipped = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Set<String>.self, forKey: .skipped) ?? []
    }
}

/// After the first records arrive: a budget, the bills and a goal, each proposed from what the ledger already
/// shows. One step at a time, and gone when they are done or put away.
struct SetupPanel: View {
    let state: AppState
    let suggestions: [BudgetSuggestion]
    @State private var chosen: [String: Decimal] = [:]
    @State private var left: Set<String> = []

    enum Step: String, CaseIterable { case budgets, bills, goal }

    static func steps(_ state: AppState, suggestions: [BudgetSuggestion]) -> [Step] {
        let skipped = state.feature(FirstSteps.self).skipped, preferences = state.preferences
        return Step.allCases.filter { step in
            guard !skipped.contains(step.rawValue) else { return false }
            switch step {
            case .budgets: return !suggestions.isEmpty && !preferences.budgets.contains { $0.isInCurrency(state.currency) }
            case .bills: return !state.recurringToReview.isEmpty && state.reviewDecisions.bills.isEmpty
            case .goal: return !preferences.goals.contains { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }
            }
        }
    }

    var body: some View {
        let steps = Self.steps(state, suggestions: suggestions)
        if let step = steps.first {
            VStack(alignment: .leading, spacing: Space.x4) {
                HStack(alignment: .firstTextBaseline) {
                    SectionHeader(title(step), info: info(step)) {
                        HStack(spacing: Space.x3) {
                            if steps.count > 1 { Caption(AppState.count(steps.count - 1, "more step")) }
                            Button("Not now") { state.updateFeature(FirstSteps.self) { $0.skipped.insert(step.rawValue) } }
                                .buttonStyle(TextLink()).accessibilityIdentifier("setup-skip")
                        }
                    }
                }
                switch step {
                case .budgets: budgets
                case .bills: bills
                case .goal: goal
                }
            }
            .reportSurface().id(step).transition(.opacity).motion(.disclosure, value: step)
            .accessibilityElement(children: .contain).accessibilityIdentifier("setup-" + step.rawValue)
        }
    }

    private func title(_ step: Step) -> String {
        switch step {
        case .budgets: "Start with a budget"
        case .bills: "Are these your bills?"
        case .goal: "Save toward something"
        }
    }

    private func info(_ step: Step) -> String? {
        switch step {
        case .budgets: "Each starting amount is your middle month, rounded up, from the last \(suggestions.first?.months.count ?? 3) whole months. Change any of them, now or later."
        case .bills: "Charges that came at a regular interval. Confirmed ones count in the forecast and in reminders."
        case .goal: nil
        }
    }

    // MARK: Budgets

    private var offered: [BudgetSuggestion] { Array(suggestions.filter { $0.current == nil }.sorted { $0.typical > $1.typical }.prefix(4)) }

    private var budgets: some View {
        let picked = offered.filter { !left.contains($0.id) }
        return VStack(alignment: .leading, spacing: Space.x3) {
            VStack(spacing: 0) {
                Rule()
                ForEach(offered) { item in
                    let on = !left.contains(item.id)
                    HStack(spacing: Space.x3) {
                        Toggle(item.category, isOn: Binding(get: { on }, set: { if $0 { left.remove(item.id) } else { left.insert(item.id) } }))
                            .toggleStyle(.checkbox).labelsHidden().accessibilityIdentifier("setup-budget-" + item.id)
                        CategoryIcon(category: item.category, size: 28)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.category).font(.role(.bodyStrong)).lineLimit(1)
                            Caption("Usually " + money(item.typical, state.currency) + " a month")
                        }
                        Spacer(minLength: Space.x2)
                        AmountStepper(label: item.category + " budget", value: chosen[item.id] ?? item.suggested, currency: state.currency, step: 10,
                                      identifier: "setup-amount-" + item.id) { chosen[item.id] = $0; return true }
                            .disabled(!on).opacity(on ? 1 : 0.45)
                    }.padding(.vertical, Space.x2)
                    Rule()
                }
            }
            Button("Set " + AppState.count(picked.count, "budget")) { save(picked) }
                .buttonStyle(PulseAction(primary: true)).disabled(picked.isEmpty).accessibilityIdentifier("setup-save-budgets")
        }
    }

    private func save(_ picked: [BudgetSuggestion]) {
        let code = state.currency
        state.updatePreferences { preferences in
            for item in picked where !preferences.budgets.contains(where: { $0.isInCurrency(code) && SpendingCategory.key($0.category) == item.id }) {
                preferences.budgets.append(BudgetLimit(category: item.category, limit: chosen[item.id] ?? item.suggested, currency: code))
            }
        }
    }

    // MARK: Bills

    private var bills: some View {
        let found = state.recurringToReview.sorted { $0.amount > $1.amount }
        return VStack(alignment: .leading, spacing: Space.x3) {
            VStack(spacing: 0) {
                Rule()
                ForEach(found.prefix(5)) { bill in
                    HStack(spacing: Space.x3) {
                        MerchantMark(name: bill.merchantName, category: bill.category, size: 28)
                        Text(bill.merchantName).font(.role(.bodyStrong)).lineLimit(1)
                        Spacer(minLength: Space.x2)
                        Text("~" + money(bill.amount, bill.currency, cents: true)).font(.role(.amount))
                        Button("Not a bill") { state.announce(state.setAside(bill)) }.controlSize(.small)
                            .accessibilityLabel(bill.merchantName + " is not a bill")
                    }.padding(.vertical, Space.x2)
                    Rule()
                }
            }
            HStack(spacing: Space.x3) {
                Button("Confirm " + AppState.count(min(5, found.count), "bill")) { state.announce(state.confirm(Array(found.prefix(5)))) }
                    .buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("setup-confirm-bills")
                if found.count > 5 { Button("See all \(found.count)") { state.destination = .review }.buttonStyle(TextLink()) }
            }
        }
    }

    // MARK: A goal

    private var goal: some View {
        HStack(spacing: Space.x5) {
            SceneryView(scene: .lake, progress: 0.2).frame(width: 220, height: 124)
                .clipShape(RoundedRectangle(cornerRadius: Radius.container, style: .continuous))
            VStack(alignment: .leading, spacing: Space.x3) {
                Text("A trip, a cushion, a deposit. Name an amount and drag its finish date.").font(.role(.body))
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set a goal") { state.destination = .savings }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("setup-goal-open")
            }
        }
    }
}
