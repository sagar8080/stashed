import SwiftUI
import FinanceCore
import FinanceStorage
import FinanceIntelligence

struct BankActivityView: View {
    let state: AppState
    let bank: PlaidDirectory.Bank
    @State private var expanded = false
    @State private var date = Date()
    @State private var account = ""
    @State private var amount = ""
    @State private var evidence: DepositEvidence?
    @State private var trial = false
    @State private var confirming = false

    private var receipt: PlaidReceipt? { state.plaidReceipts[bank.id] }
    private var accounts: [FinancialAccount] {
        state.snapshot.accounts.filter { state.plaidAccountIDs[bank.id]?.contains($0.id) == true }
    }
    private var selected: FinancialAccount? { accounts.first { $0.id == account } ?? accounts.first }
    private var parsed: Decimal? { parsedMoney(amount, currency: selected?.currency ?? "") }
    private var blocked: Bool {
        bank.manualSyncRequired == true || state.plaid?.keychainPaused == true ||
            state.plaidReviews[bank.id] != nil || state.plaidRecovery[bank.id] != nil
    }
    private var outcome: String {
        guard let receipt else { return "No sync receipt yet" }
        if receipt.added + receipt.changed + receipt.removed + receipt.matched == 0 { return "No new entries from Plaid" }
        return "\(receipt.added) new, \(receipt.changed) updated, \(receipt.removed) removed, \(receipt.matched) matched"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            if receipt != nil { Text(outcome).font(.role(.bodyStrong)) }
            if bank.checkAfterRefresh != nil && !blocked && state.nextPlaidCheck(bank) != nil {
                Text("Refresh requested. Stashed will check for new entries once more while unlocked.")
            }
            stamp("Plaid checked bank", receipt?.bankSuccess)
            stamp("Stashed checked Plaid", receipt?.committed ?? bank.lastSync)
            if receipt?.statusKnown == false && receipt?.bankSuccess != nil {
                Text("Showing the previous bank check. Current status unavailable.")
            }
            if let failed = receipt?.bankFailure, failed > (receipt?.bankSuccess ?? .distantPast) {
                stamp("Last failed bank check", failed).foregroundStyle(Color.attention)
            }
            if !blocked && receipt != nil && state.feedDelayed(bank.id, since: Date().addingTimeInterval(-36 * 3600)) {
                Label("Bank data may be delayed.", systemImage: "clock").foregroundStyle(Color.attention)
            }
            if bank.retryCount ?? 0 >= 5 { Text("Updates delayed. Stashed will try again at the next regular check.") }
            ForEach(state.missingPay(bank), id: \.incident) { pay in
                HStack {
                    Text("Expected deposit not found for \(pay.day.formatted(date: .abbreviated, time: .omitted))")
                    Spacer()
                    Button("Check") { account = pay.account; date = pay.day; expanded = true }
                    Button("Dismiss") { state.dismissPay(bank, pay: pay) }
                }
            }
            DisclosureGroup("Sync details") {
                VStack(alignment: .leading, spacing: Space.x2) {
                    stamp("Last attempt", bank.lastAttempt)
                    stamp("Latest posting change", receipt?.lastChange)
                    stamp("Balance observed on this Mac", receipt?.observedBalance)
                    if let date = state.nextPlaidCheck(bank) { stamp("Next eligible check", date) }
                    else { Text(blocked ? "Automatic checks paused" : "No automatic check scheduled") }
                    if let failure = receipt?.bankFailure { stamp("Last failed bank check", failure) }
                    if let receipt {
                        DisclosureGroup("Redacted support summary") {
                            Text("Last successful bank check " +
                                 (receipt.bankSuccess?.formatted(date: .abbreviated, time: .shortened) ?? "unknown") +
                                 ". Last local sync " + receipt.committed.formatted(date: .abbreviated, time: .shortened) +
                                 ". " + outcome + ".")
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ForEach(accounts) { item in
                        if let gap = state.bankGaps.last(where: { $0.accountID == item.id }) {
                            Text("\(item.name) has a possible timing gap of \(evidenceMoney(gap.difference, item.currency, signed: true)) between \(gap.from.formatted(date: .abbreviated, time: .omitted)) and \(gap.to.formatted(date: .abbreviated, time: .omitted)). Bank cutoffs may differ.")
                        }
                    }
                    if !blocked, state.plaid?.server == nil, !state.defaults.bool(forKey: "disablePlaidTrialRefresh") {
                        refreshControl
                    }
                }.padding(.top, Space.x2)
            }
            if !accounts.isEmpty {
                DisclosureGroup("Find a missing deposit", isExpanded: $expanded) {
                    lookup.padding(.top, Space.x2)
                }
            }
        }
        .font(.role(.caption))
        .onChange(of: account) { evidence = nil }
        .onChange(of: date) { evidence = nil }
        .onChange(of: amount) { evidence = nil }
        .onChange(of: receipt?.committed) { evidence = nil }
        .onDisappear { amount = ""; account = ""; date = Date(); evidence = nil; trial = false }
    }

    private func stamp(_ label: String, _ time: Date?) -> some View {
        HStack {
            Text(label).foregroundStyle(Color.textSecondary)
            Spacer()
            if let time {
                Text(time.formatted(.relative(presentation: .named))).help(time.formatted(date: .complete, time: .standard))
                Text(time.formatted(date: .abbreviated, time: .shortened))
            } else { Text("Unknown") }
        }
    }

    @ViewBuilder private var refreshControl: some View {
        if let until = [bank.refreshCooldown, bank.throttledUntil].compactMap({ $0 }).max(), until > Date() {
            stamp("Refresh available after", until)
        } else {
            Toggle("I verified this team is currently on the free Plaid Trial", isOn: $trial)
            Text("Paid plans can charge for each refresh. If unsure, leave this off and use Sync.")
            Button("Request bank refresh…") { confirming = true }
                .disabled(!trial || state.isBusy)
                .alert("Request one Trial refresh?", isPresented: $confirming) {
                    Button("Cancel", role: .cancel) { trial = false }
                    Button("Refresh once") {
                        guard trial else { return }
                        trial = false
                        Task { await state.trialRefresh(bank.id, confirmed: true) }
                    }
                } message: { Text("Plaid will ask this bank for updates. A refresh can return no new entries. Stashed won’t retry it automatically.") }
        }
    }

    @ViewBuilder private var lookup: some View {
        if let item = selected {
            VStack(alignment: .leading, spacing: Space.x2) {
                Picker("Account", selection: Binding(get: { item.id }, set: { account = $0 })) {
                    ForEach(accounts) { Text(state.label(for: $0)).tag($0.id) }
                }
                DatePicker("Posted", selection: $date, in: ...Date(), displayedComponents: .date)
                TextField("Optional amount in " + item.currency, text: $amount).accessibilityLabel("Optional amount in " + item.currency).textFieldStyle(.roundedBorder)
                Button("Check local records") { check(item.id) }
                    .disabled(!amount.isEmpty && (parsed ?? 0) <= 0)
                if let evidence {
                    Text(evidence.message).fixedSize(horizontal: false, vertical: true)
                    if evidence.mayVerify {
                        if !blocked, state.plaid?.server == nil, !state.defaults.bool(forKey: "disablePlaidRepair") {
                            Button("Verify history and recover a confirmed posting") { check(item.id, verify: true) }
                            Text("Only bank history is requested. The date and amount stay on this Mac.")
                        }
                    } else {
                        Button("View transactions") {
                            state.showingAddData = false
                            if let row = evidence.row { state.openLedger(transaction: row) }
                            else { state.openLedger(accountID: item.id, day: date) }
                        }
                    }
                }
            }.disabled(state.isBusy)
        }
    }

    private func check(_ id: String, verify: Bool = false) {
        let day = date, value = parsed, generation = state.session
        evidence = nil
        Task {
            _ = await state.performOperation(protectedAccess: verify) {
                if verify, let interval = Calendar.current.dateInterval(of: .day, for: day) {
                    try await state.syncPlaidBank(bank.id)
                    let local = try await state.depositEvidence(bank: bank, account: id, day: day, amount: value)
                    if local.mayVerify {
                        let outcome = try await state.compareHistory(bank.id, account: id, days: interval.start..<interval.end, amount: value)
                        if outcome == .review || outcome == .verified {
                            evidence = DepositEvidence(message: outcome == .review ? "History incomplete or ambiguous. Review the account in Transactions." : "Match found. Comparison mode left records unchanged.")
                            return
                        }
                    }
                }
                let result = try await state.depositEvidence(bank: bank, account: id, day: day, amount: value)
                if state.session == generation && state.personalReady { evidence = result }
            }
            if verify && state.session == generation { state.schedulePlaidCatchUp() }
        }
    }
}
