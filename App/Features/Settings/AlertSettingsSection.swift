import FinanceCore
import FinanceIntelligence
import FinanceServices
import SwiftUI
import UserNotifications

/// Every notification Stashed can send, in one place.
struct AlertSettingsSection: View {
    @Bindable var state: AppState
    /// Shows a problem over the settings window.
    let report: (String) -> Void
    @AppStorage("paymentReminders") private var reminders = false
    @AppStorage("forecastReminders") private var forecastReminders = false
    @State private var updating = false
    @State private var history: AlertHistory?
    @State private var denied = false

    /// What the counts depend on: the ledger, the currency, the budgets and what the person set aside.
    private struct Key: Equatable {
        let revision: UInt64
        let currency: String
        let budgets: [BudgetLimit]
        let decisions: ReviewDecisions
    }

    private var open: Bool { state.isReady && !state.isLocked }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x1) {
                Label("When something happens", systemImage: "bell").font(PS.heading)
                InfoSign("Stashed looks when you unlock it and after each sync or import. Turning an alert on starts from now: nothing already in your records sets it off.", about: "alerts")
                Spacer()
                if state.currencies.count > 1 { Caption("Limits in " + state.currency) }
            }
            if denied {
                HStack {
                    Label("Notifications are off for Stashed on this Mac.", systemImage: "bell.slash").foregroundStyle(Color.caution)
                    Spacer()
                    Button("Open System Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                    }.controlSize(.small)
                }.font(.role(.body))
            }
            if open {
                ForEach(LedgerAlertKind.allCases, id: \.self) { kind in
                    Rule()
                    AlertRuleRow(kind: kind, currency: state.currency, history: history, rule: state.alertRules[kind]) { rule in
                        await save(kind, rule)
                    }.id(kind.rawValue + state.currency)
                }
            } else { Caption("Unlock your workspace to choose alerts.") }
            Rule()
            Label("Before something is due", systemImage: "calendar.badge.clock").font(PS.heading).padding(.top, Space.x2)
            Toggle(isOn: Binding(get: { reminders }, set: setReminders)) { line("Upcoming payments") }
                .disabled(state.isSample || !state.isReady || updating).accessibilityIdentifier("payment-reminders")
            if reminders {
                Toggle(isOn: $forecastReminders) { line("The day before a forecast goes under what you keep") }
                    .disabled(state.isSample || !state.isReady || updating)
                    .onChange(of: forecastReminders) { Task { await state.refreshReminders() } }
            }
            Rule()
            Toggle(isOn: Binding(get: { state.feature(AlertSettings.self).showsDetails }, set: { state.setAlertDetails($0) })) {
                line("Show names and amounts in alerts")
            }
                .disabled(!open).accessibilityIdentifier("alert-details")
            Text("Anyone near your Mac can read a notification, even on a locked screen.")
                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
        }
        .task(id: Key(revision: state.ledgerRevision, currency: state.currency, budgets: state.preferences.budgets, decisions: state.reviewDecisions)) {
            guard open else { history = nil; return }
            let key = Key(revision: state.ledgerRevision, currency: state.currency, budgets: state.preferences.budgets, decisions: state.reviewDecisions)
            let context = state.alertContext, currency = state.currency
            history = try? await state.screenReport(for: key) { context.history(in: currency) }
        }
        .task { if state.bankAccess != nil { denied = await AlertNotifications.permission() == .denied } }
    }

    private func line(_ text: String) -> some View { Text(text).frame(maxWidth: .infinity, alignment: .leading) }

    /// Asks for permission the first time something is turned on, and not before.
    private func save(_ kind: LedgerAlertKind, _ rule: AlertRule) async {
        if rule.isOn, state.alertRules[kind]?.isOn != true, state.bankAccess != nil, !state.isSample {
            let allowed = (try? await AlertNotifications.requestPermission()) ?? false
            denied = !allowed
            guard allowed else { report("Allow notifications for Stashed in System Settings to receive alerts."); return }
        }
        guard open else { return }
        state.setAlert(kind, to: rule)
    }

    private func setReminders(_ enabled: Bool) {
        guard !updating, !state.isSample, state.isReady else { return }
        updating = true
        Task {
            defer { updating = false }
            if !enabled {
                reminders = false
                forecastReminders = false
                await PaymentNotifications.clear()
                return
            }
            do {
                let granted = try await AlertNotifications.requestPermission()
                guard !state.isSample, state.isReady else { return }
                denied = !granted
                guard granted else {
                    report("Allow notifications for Stashed in System Settings to receive payment reminders.")
                    return
                }
                reminders = true
                try await PaymentNotifications.refresh(state.snapshot, now: .now, excluding: state.reviewDecisions.notBills)
            } catch {
                reminders = false
                forecastReminders = false
                await PaymentNotifications.clear()
                if !state.isLocked { report("Payment reminders could not be enabled.") }
            }
        }
    }
}

/// One alert: its switch, and once on, a limit set against the last three months.
private struct AlertRuleRow: View {
    let kind: LedgerAlertKind
    let currency: String
    let history: AlertHistory?
    let rule: AlertRule?
    let save: (AlertRule) async -> Void
    @State private var limit: Decimal?

    private var percent: Bool { kind == .budget || kind == .priceRise }

    /// Limits people think in, up to the first one past everything in the last three months.
    private var steps: [Decimal] {
        let scale: Decimal = currencyDigits(currency) == 0 ? 100 : 1
        let offered: [Decimal]
        switch kind {
        case .budget: return stride(from: 50, through: 100, by: 5).map { Decimal($0) }
        case .priceRise: return [1, 2, 3, 5, 8, 10, 15, 20, 25]
        case .newRecurring: offered = [1, 5, 10, 15, 20, 25, 50, 75, 100, 200, 500, 1000, 2000]
        case .largeCharge:
            offered = [10, 20, 30, 40, 50, 75, 100, 125, 150, 200, 250, 300, 400, 500, 750, 1000, 1500, 2000, 3000, 4000, 5000, 7500, 10_000, 20_000, 50_000]
        case .lowBalance:
            offered = [25, 50, 100, 150, 200, 250, 300, 400, 500, 750, 1000, 1500, 2000, 3000, 4000, 5000, 7500, 10_000, 15_000, 20_000, 50_000, 100_000]
        }
        let scaled = offered.map { $0 * scale }
        let top = max(rule?.limit ?? 0, history?.values(kind).max() ?? 0)
        return Array(scaled.prefix(max(8, (scaled.firstIndex { $0 >= top } ?? scaled.count - 1) + 1)))
    }

    private var start: Decimal {
        let scale: Decimal = currencyDigits(currency) == 0 ? 100 : 1
        switch kind {
        case .largeCharge, .lowBalance: return history?.suggested(kind, steps: steps) ?? (kind == .largeCharge ? 200 : 100) * scale
        case .budget: return 80
        case .newRecurring: return scale
        case .priceRise: return 5
        }
    }

    private var shown: Decimal { limit ?? rule?.limit ?? start }

    private var title: String {
        switch kind {
        case .largeCharge: "Large charge"
        case .lowBalance: "Low balance"
        case .budget: "Budget nearly used"
        case .newRecurring: "New recurring charge"
        case .priceRise: "Recurring charge goes up"
        }
    }

    private var words: String {
        let figure = percent ? "\(shown)%" : money(shown, currency)
        switch kind {
        case .lowBalance: return "Under " + figure
        case .budget: return figure + " spent"
        case .largeCharge, .newRecurring, .priceRise: return figure + " or more"
        }
    }

    private var fired: String? {
        guard let count = history?.count(kind, limit: shown) else { return nil }
        return switch count {
        case 0: "Wouldn’t have fired in the last 3 months"
        case 1: "Would have fired once in the last 3 months"
        default: "Would have fired \(count) times in the last 3 months"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Toggle(isOn: Binding(get: { rule?.isOn ?? false }, set: { on in
                let next = AlertRule(isOn: on, limit: shown)
                Task { await save(next) }
            })) { Text(title).font(.role(.bodyStrong)).frame(maxWidth: .infinity, alignment: .leading) }
                .accessibilityIdentifier("alert-" + kind.rawValue)
            if let rule, rule.isOn {
                LimitTrack(label: title + " limit", steps: steps, marks: history?.values(kind) ?? [], below: kind == .lowBalance,
                           identifier: "alert-" + kind.rawValue + "-limit", spoken: [words, fired].compactMap(\.self).joined(separator: ". "),
                           value: Binding(get: { shown }, set: { limit = $0 }))
                HStack {
                    Text(words).font(.role(.amountStrong))
                    Spacer()
                    if let fired { Caption(fired) }
                }
            }
        }
        // Saves once the slider rests, however it was moved.
        .task(id: limit) {
            guard let limit, let rule, limit != rule.limit else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await save(AlertRule(isOn: rule.isOn, limit: limit))
        }
    }
}
