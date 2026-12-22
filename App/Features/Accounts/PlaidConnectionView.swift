import FinanceCore
import FinanceIntegrations
import SwiftUI

/// Credentials live in masked setup fields until submission. Only the
/// authenticated helper receives them. Persistent connection metadata is separate.
struct PlaidConnectionView: View {
    @Bindable var state: AppState
    @Environment(\.openURL) private var openURL
    @State private var environment = PlaidEnvironment.sandbox
    @State private var details = false
    @State private var upgrading: PlaidDirectory.Bank?
    @State private var clientID = ""
    @State private var forgetting: PlaidDirectory.Bank?
    @State private var password = ""
    @State private var replacingKey = false
    @State private var removing: PlaidDirectory.Bank?
    @State private var removingLegacy = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Picker("Connection", selection: $environment) {
                Text("Sandbox").tag(PlaidEnvironment.sandbox)
                Text("Personal (Production)").tag(PlaidEnvironment.production)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("plaid-environment")
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x3) {
                    if environment == .sandbox { sandbox } else { production }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 336)
            if state.isBusy { ProgressView().controlSize(.small) }
        }
        .disabled(state.isBusy)
        .onAppear {
            if state.sandboxPreview == nil && (state.plaid != nil || state.hasLegacyPlaid) { environment = .production }
        }
        .onChange(of: environment) { clear(); state.errorMessage = nil }
        .onDisappear { clear() }
        .onChange(of: state.isLocked) { if state.isLocked { clear() } }
        .confirmationDialog("Have you verified that Plaid access is revoked?", isPresented: Binding(
            get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }), presenting: forgetting) { bank in
                Button("Forget local reference", role: .destructive) { Task { await state.disconnectPlaid(bank.id, forget: true) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Check your Plaid Dashboard first. Forgetting removes the local reference only. It cannot revoke remote access or restore a Trial slot.")
            }
        .confirmationDialog("Add investments and loan details?", isPresented: Binding(
            get: { upgrading != nil }, set: { if !$0 { upgrading = nil } }
        ), presenting: upgrading) { bank in
            Button("I confirm free Trial access. Enable available details") {
                Task {
                    if let url = await state.changeDetails(bank.id, action: .begin) { openURL(url) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Enable read-only investment and loan details supported by this connection. If Plaid needs more permission, a browser will open. Paid plans may be charged per product. macOS may ask once for Keychain access.")
        }
        .confirmationDialog("Remove this bank link?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { bank in
                Button("Remove link", role: .destructive) { Task { await state.disconnectPlaid(bank.id) } }
                Button("Cancel", role: .cancel) {}
            } message: { bank in
                Text("Revoke Plaid access for \(bank.title). Imported transactions stay in this workspace. Removing a link does not restore a Trial slot.")
            }
        .confirmationDialog("Remove old credentials from this workspace?", isPresented: $removingLegacy) {
            Button("Remove old credentials", role: .destructive) { state.removeLegacyPlaid() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Revoke the old bank link in Plaid first. This removes only the saved credentials. Prior backups and imported transactions remain unchanged.")
        }
    }

    private func clear() {
        clientID = ""
        password = ""
        replacingKey = false
    }

    @ViewBuilder private var production: some View {
        if state.plaidUnavailable {
            Label("The saved bank connections could not be read. Reopen the workspace before making changes.", systemImage: "exclamationmark.triangle")
        } else if state.hasLegacyPlaid {
            Label("Previous Plaid connection paused", systemImage: "lock")
                .font(.role(.bodyStrong))
            Text("Stashed has paused the older connection. Revoke the previous link in your developer dashboard, then remove its saved credentials here. Review earlier imports for any Sandbox data.")
                .foregroundStyle(Color.textSecondary)
            Link("Open Plaid Dashboard", destination: URL(string: "https://dashboard.plaid.com/")!)
            Button("Remove old credentials…") { removingLegacy = true }
        } else if let directory = state.plaid {
            HStack {
                if let server = directory.server {
                    Label(server.absoluteString, systemImage: "server.rack").lineLimit(1)
                } else {
                    Label("Read-only on this Mac", systemImage: "lock.shield")
                        .font(.role(.bodyStrong))
                }
                Spacer()
                Button(directory.server == nil ? "Update credentials" : "Update server key") {
                    clientID = ""
                    password = ""
                    replacingKey.toggle()
                }
            }
            if replacingKey {
                if directory.server == nil {
                    credentials
                    Button("Verify and update") { rotate() }.disabled(incomplete)
                } else {
                    SecureField("Private server key", text: $password).textFieldStyle(.roundedBorder)
                    Button("Save to Keychain") {
                        state.updatePlaidPassword(password)
                        password = ""
                        replacingKey = state.errorMessage != nil
                    }.disabled(password.isEmpty)
                }
            }
            Text(directory.automaticReads == false
                 ? "Manual updates only. Choose Sync to check for older transactions and category updates."
                 : "While unlocked, Stashed checks for unfinished history and category updates. Change this in Settings.")
                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            if directory.server == nil, directory.automaticReads != true {
                Button("Enable periodic sync while unlocked") { state.setPlaidAutomaticReads(true) }
            }
            ForEach(directory.banks) { bank in
                Divider()
                bankRow(bank)
            }
            if directory.banks.allSatisfy(\.connected) {
                if directory.server == nil { optionalDetails }
                Button("Link another institution", systemImage: "plus") { start() }
                    .buttonStyle(PulseAction(primary: true))
            }
        } else {
            Label("Read-only bank access", systemImage: "lock.shield")
                .font(.role(.bodyStrong))
            Text("Choose which accounts to share in Plaid. Stashed reads balances and posted transactions. It cannot make payments, transfer funds or change your bank accounts.")
                .foregroundStyle(Color.textSecondary)
            Text("After you confirm sign-in, Stashed checks for unfinished history and categories while unlocked. Periodic refresh stays off unless enabled in Settings.")
                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            setup
        }
    }

    private func bankRow(_ bank: PlaidDirectory.Bank) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack {
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(bank.title).font(.role(.bodyStrong))
                    if !bank.connected {
                        Text("Finish signing in on the existing Plaid tab, then choose “I’ve finished” here.")
                            .foregroundStyle(Color.textSecondary)
                    }
                    if bank.needsCatchUp {
                        Text(bank.pendingWork).foregroundStyle(Color.attention)
                    }
                }
                Spacer()
                Button(bank.connected ? "Sync" : "I’ve finished") {
                    state.errorMessage = nil
                    Task { await state.refreshPlaid(bank.id) }
                }
                Button(bank.connected ? "Disconnect…" : "Cancel link…") { removing = bank }
            }
            if bank.connected {
                BankActivityView(state: state, bank: bank)
                if let issue = bank.detailIssue { Text(issue).foregroundStyle(Color.attention) }
                else if bank.trialDetails == true { Text("Updates enabled for supported details").foregroundStyle(Color.textSecondary) }
                if state.plaid?.server == nil {
                    if let expiry = bank.pendingDetails, expiry > .now {
                        HStack {
                            Button("I’ve finished in Plaid. Enable Trial details") {
                                Task { _ = await state.changeDetails(bank.id, action: .finish) }
                            }
                            Button("Cancel update") { Task { _ = await state.changeDetails(bank.id, action: .cancel) } }
                        }
                    } else {
                        Button(bank.trialDetails == true ? "Review investment and loan access…" : "Add investment and loan details…") {
                            upgrading = bank
                        }
                    }
                }
            }
            if let problem = state.plaidRecovery[bank.id] {
                Text(problem.localizedDescription).foregroundStyle(Color.attention)
                HStack {
                    Link("Check Plaid Dashboard", destination: URL(string: "https://dashboard.plaid.com/")!)
                    Button("I verified revocation…") { forgetting = bank }
                }
            } else if let review = state.plaidReviews[bank.id] {
                PlaidMatchForm(state: state, bank: bank, review: review)
                    .id(review.delta.nextCursor)
            } else if let issue = state.plaidProblems[bank.id], issue != AppState.plaidPause {
                Text(issue).foregroundStyle(Color.attention)
            } else if bank.manualSyncRequired == true {
                Text("Automatic checks paused. Choose Sync to review this bank before continuing.").foregroundStyle(Color.attention)
            } else if bank.needsCatchUp {
                Text(state.willCheckPlaid(bank)
                     ? "Stashed will check again while unlocked. Your edits take priority."
                     : "Choose Sync to check again. Your edits take priority.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }
        }
    }

    @ViewBuilder private var sandbox: some View {
        Label("Sandbox preview", systemImage: "testtube.2").font(.role(.bodyStrong))
        Text("Test data stays in memory until you lock the workspace. It never enters your personal accounts, reports or backups.")
            .foregroundStyle(Color.textSecondary)
        if let preview = state.sandboxPreview {
            if !preview.connected {
                Text("Finish the test sign-in in your browser, then return here.")
            } else {
                Text("\(preview.accounts.count) test accounts and \(preview.postings.count) posted transactions")
                    .font(.role(.bodyStrong))
                ForEach(preview.accounts) { account in
                    LabeledContent(account.name, value: money(account.balance, account.currency, cents: true))
                }
                Divider()
                ForEach(preview.postings.values.sorted { $0.date > $1.date }.prefix(12), id: \.ledgerKey) { row in
                    if let account = preview.accounts.first(where: { $0.id == row.accountID }) {
                        LabeledContent(row.merchant, value: signedMoney(row.amount, account.currency, cents: true))
                    }
                }
            }
            HStack {
                Button(preview.connected ? "Refresh preview" : "I’ve finished") {
                    state.errorMessage = nil
                    Task { await state.sandboxAction() }
                }.buttonStyle(PulseAction(primary: true))
                Button("End test") {
                    state.errorMessage = nil
                    Task { await state.sandboxAction(remove: true) }
                }
            }
        } else { setup }
    }

    private var incomplete: Bool {
        clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var credentials: some View {
        Grid(alignment: .leading, horizontalSpacing: Space.x3, verticalSpacing: Space.x2) {
            GridRow {
                Text("Client ID")
                SecureField("Plaid client ID", text: $clientID)
                    .accessibilityIdentifier("plaid-identifier-field")
            }
            GridRow {
                Text("Secret")
                SecureField(environment == .sandbox ? "Sandbox secret" : "Production or Trial secret", text: $password)
                    .accessibilityIdentifier("plaid-access-field")
            }
        }
        .textFieldStyle(.roundedBorder)
        .privacySensitive()
    }

    private var optionalDetails: some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Toggle("I’ve confirmed free Trial access. Include investments and liabilities.", isOn: $details)
            Text("For this new connection only. Reads supported holdings, trades and loan terms on manual sync. Upgrading Plaid to a paid plan can start subscription charges.")
                .font(PS.small).foregroundStyle(PS.secondary)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            credentials
            if environment == .production {
                optionalDetails
                Text("The bank helper encrypts your keys on this Mac. Your first sync runs after approval. Periodic refresh is off by default.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            } else {
                Text("Use your Sandbox secret and a test institution. Never enter a Production secret here.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }
            HStack {
                Button(environment == .sandbox ? "Open Sandbox Link" : "Continue to Plaid") { start() }
                    .buttonStyle(PulseAction(primary: true)).disabled(incomplete)
                    .accessibilityIdentifier("plaid-continue")
                Link("Find my keys", destination: URL(string: "https://dashboard.plaid.com/developers/keys")!)
            }
        }
    }

    private func rotate() {
        let identifier = clientID, key = password
        clear()
        state.errorMessage = nil
        Task {
            let success = await state.updatePlaidCredentials(clientID: identifier, secret: key)
            if !success, state.personalReady { replacingKey = true }
        }
    }

    private func start() {
        let mode = environment
        let include = details && mode == .production && state.plaid?.server == nil
        details = false
        let session = state.session
        let reuse = mode == .production && state.plaid != nil
        let identifier = reuse ? "" : clientID, key = reuse ? "" : password
        clear()
        state.errorMessage = nil
        Task {
            guard let url = await state.startPlaid(clientID: identifier, secret: key, environment: mode, trialDetails: include),
                  session == state.session, state.personalReady else { return }
            openURL(url, completion: state.plaidBrowserCompletion(for: mode))
        }
    }
}

private struct PlaidMatchForm: View {
    @Bindable var state: AppState
    let bank: PlaidDirectory.Bank
    let review: PlaidMatchReview
    @State private var choices = [String: String]()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Label("Match accounts before importing", systemImage: "arrow.left.arrow.right")
                .font(.role(.bodyStrong))
            Text("Choose the account that already holds each bank’s statements. Create a new account only if it is missing. No rows from this update have been posted.")
                .foregroundStyle(Color.textSecondary)
            ForEach(review.unmapped) { remote in
                let suffix = review.delta.suffixes[remote.id].map { " • \($0)" } ?? ""
                Text(remote.institution + " / " + remote.name + suffix)
                Picker("Destination", selection: Binding(get: { choices[remote.id] ?? "" }, set: { choices[remote.id] = $0 })) {
                    Text("Select an account").tag("")
                    ForEach(state.rawSnapshot.accounts.filter { $0.kind == remote.kind && $0.currency.uppercased() == remote.currency.uppercased() }) { saved in
                        Text("\(saved.institution) / \(saved.name)  \(money(saved.balance, saved.currency, cents: true))").tag(saved.id)
                    }
                    if !state.rawSnapshot.accounts.contains(where: { $0.id == remote.id }) {
                        Text("Create a new account").tag(remote.id)
                    }
                }
            }
            Button("Confirm and sync") {
                let mapping = choices
                state.errorMessage = nil
                Task { await state.refreshPlaid(bank.id, mapping: mapping) }
            }.buttonStyle(PulseAction(primary: true))
                .disabled(review.unmapped.contains { (choices[$0.id] ?? "").isEmpty } || Set(choices.values).count != review.unmapped.count)
        }
    }
}
