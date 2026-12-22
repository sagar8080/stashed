import SwiftUI
import ServiceManagement
import FinanceServices
import FinanceCore

struct SettingsView: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    @AppStorage("menuBarEnabled") private var menuBarEnabled = true
    @AppStorage("autoSync") private var autoSync = true
    @AppStorage(AppUpdates.weekly) private var updateChecks = false
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var localError: String?
    @State private var confirmingDisconnect = false
    @State private var privateName = ""

    @State private var tab = 0
    @AppStorage("stashedAppearance") private var appearance = "system"

    var body: some View {
        if state.workspaceHidden {
            EmptyMessage(symbol: "eye.slash", title: "Workspace hidden",
                         detail: "Show your workspace to use Settings.")
                .frame(width: 580, height: 576).background(PS.canvas)
        } else {
            preferences
        }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Settings").font(PS.title).accessibilityAddTraits(.isHeader)
            PulseTabs(labels: ["Banking", "General", "Alerts", "Assistants", "Privacy", "Backups"], value: $tab)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x4) {
                    switch tab {
                    case 0: banking
                    case 1: general
                    case 2: AlertSettingsSection(state: state) { localError = $0 }
                    case 3: IntelligenceSettingsSection(state: state)
                    case 4: privacy
                    default: VaultSettingsSection(state: state)
                    }
                }.reportSurface()
            }.id(tab)
        }
        .padding(PS.gap).frame(width: 580, height: 576).background(PS.canvas).foregroundStyle(PS.ink)
        .toggleStyle(.switch).tint(PS.accent)
        .preferredColorScheme(appearance == "system" ? nil : appearance == "dark" ? .dark : .light)
        .onChange(of: tab) { privateName = "" }
        .alert("Settings", isPresented: Binding(get: { localError != nil }, set: { if !$0 { localError = nil } })) {
            Button("OK") { localError = nil }
        } message: { Text(localError ?? "") }
        .onChange(of: state.isLocked) { if state.isLocked { privateName = ""; localError = nil; confirmingDisconnect = false } }
        .onChange(of: state.isSample) { privateName = "" }
        .onDisappear { privateName = ""; localError = nil; confirmingDisconnect = false }
        .confirmationDialog("Disconnect SimpleFIN?", isPresented: $confirmingDisconnect) {
            Button("Disconnect", role: .destructive) { state.disconnect() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Disconnecting removes the saved bank connection from this Mac.") }
    }

    private var banking: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Label("Bank connections", systemImage: "building.columns").font(PS.heading)
            LabeledContent("Workspace", value: state.isSample ? "Sample" : (state.isReady ? "Personal" : "Locked"))
            Rule()
            LabeledContent("SimpleFIN", value: state.hasConnection ? "Connected" : "Not connected")
            if let last = state.preferences.lastSync {
                LabeledContent("Last synchronized", value: last.formatted(date: .abbreviated, time: .shortened))
            }
            if state.hasConnection {
                HStack {
                    Button("Sync now") { Task { await state.synchronize(); if let message = state.errorMessage { localError = message; state.errorMessage = nil } } }
                    Button("Disconnect…") { confirmingDisconnect = true }
                }.disabled(state.isBusy)
            } else {
                Button("Connect SimpleFIN…") { openWindow(id: "workspace"); state.add(.bank) }
                    .disabled(state.isBusy || state.isLocked)
            }
            if state.hasConnection {
                Toggle("Refresh while unlocked", isOn: Binding(get: { autoSync }, set: {
                    if state.personalReady { autoSync = $0 }
                })).disabled(!state.personalReady)
            }
            Rule()
            LabeledContent("Plaid", value: plaidLabel)
            if state.bankPaused { BankResumeRow(state: state) }
            if let banks = state.plaid?.banks {
                ForEach(banks) { bank in
                    LabeledContent(bank.title, value: bankStatus(bank))
                }
            }
            Button(state.plaid == nil && !state.hasLegacyPlaid && !state.plaidUnavailable ? "Connect with Plaid…" : "Manage Plaid connections…") { openWindow(id: "workspace"); state.add(.plaid) }
                .disabled(state.isBusy || state.isLocked || state.showingAddData)
            if let directory = state.plaid {
                Picker("Plaid updates while unlocked", selection: Binding<Bool?>(get: { directory.automaticReads }, set: {
                    state.setPlaidAutomaticReads($0)
                })) {
                    Text("Manual only").tag(Optional(false))
                    Text("Finish pending imports").tag(Optional<Bool>.none)
                    Text("Finish imports and refresh periodically").tag(Optional(true))
                }.disabled(!state.personalReady || state.isBusy)
                Text(directory.automaticReads == false
                     ? "Choose Sync in Manage Plaid connections to finish history and category updates."
                     : "Stashed checks up to four times for unfinished history and category updates. You can also sync manually.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Label("On this Mac", systemImage: "macwindow").font(PS.heading)
            Picker("Appearance", selection: $appearance) {
                Text("Match Mac").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            Toggle("Show Stashed in the menu bar", isOn: $menuBarEnabled)
            Toggle("Show net worth in the menu bar menu", isOn: Binding(get: {
                state.personalReady && state.preferences.showMenuBalance == true
            }, set: { enabled in
                guard state.personalReady else { return }
                state.updatePreferences { $0.showMenuBalance = enabled }
            })).disabled(!state.personalReady || !menuBarEnabled)
            Toggle("Open at login", isOn: Binding(get: { loginEnabled }, set: { enabled in
                do {
                    if enabled { try SMAppService.mainApp.register() }
                    else { try SMAppService.mainApp.unregister() }
                    loginEnabled = SMAppService.mainApp.status == .enabled
                    if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                } catch { localError = error.localizedDescription }
            }))
            Toggle("Show figures in the desktop widget", isOn: Binding(get: { state.feature(DeskSettings.self).isOn }, set: { state.setDesk($0) }))
                .disabled(!state.personalReady || !state.deskAvailable).accessibilityIdentifier("widget-figures")
            Text(state.deskAvailable || state.isSample
                 ? "While Stashed is unlocked, safe to spend and your next three bills leave the encrypted workspace so the widget can read them. They’re removed when it locks."
                 : "Needs a signed copy of Stashed.")
                .font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.x1) {
                Toggle("Check for updates every week", isOn: $updateChecks).accessibilityIdentifier("weekly-updates")
                InfoSign("Asks GitHub for the latest release and sends nothing about you or your workspace. You download new versions yourself.", about: "update checks")
            }
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Label("Privacy and locking", systemImage: "lock.shield").font(PS.heading)
            if state.isReady && !state.isLocked {
                HStack(spacing: Space.x1) {
                    Text("Private merchants").font(.role(.bodyStrong))
                    InfoSign("Enter a merchant’s billing name to show matching past and future transactions as “\(LedgerOverlay.privateLabel)”. You can also turn Private merchant on or off in a transaction.", about: "private merchants")
                }
                HStack {
                    SecureField("Merchant name", text: $privateName)
                        .accessibilityIdentifier("private-merchant-name")
                    let isPrivate = state.overlay.privateMerchants.contains(MerchantName.key(privateName))
                    Button(isPrivate ? "Remove mask" : "Make private") {
                        if state.setPrivateMerchant(!isPrivate, named: privateName) { privateName = "" }
                    }.disabled(state.isBusy || privateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text(AppState.count(state.overlay.privateMerchants.count, "private merchant"))
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            }
            LabeledContent("Personal workspace", value: "Touch ID at unlock")
            if state.personalReady {
                Picker("Lock after inactivity", selection: Binding(get: { state.lockMinutes }, set: state.setLockMinutes)) {
                    ForEach(AppState.lockDelays, id: \.self) { minutes in
                        Text("\(minutes) minutes").tag(minutes)
                    }
                }
                .accessibilityIdentifier("workspace-lock-delay")
            }
            Text("Stashed always locks when you close the workspace window, lock your Mac or put the display to sleep.")
                .font(.role(.body)).foregroundStyle(Color.textSecondary)
            if !state.isSample && state.isReady {
                Button("Lock workspace") { state.lock() }.accessibilityIdentifier("lock-personal")
            }
        }
    }

    private func bankStatus(_ bank: PlaidDirectory.Bank) -> String {
        if state.plaidReviews[bank.id] != nil { return "Review accounts" }
        if (state.plaidProblems[bank.id] != nil && state.plaidProblems[bank.id] != AppState.plaidPause) || state.plaidRecovery[bank.id] != nil || bank.manualSyncRequired == true {
            return "Needs attention"
        }
        if bank.needsCatchUp { return bank.pendingWork }
        return bank.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Setup in progress"
    }

    private var plaidLabel: String {
        if state.hasLegacyPlaid || state.plaidUnavailable { return "Needs attention" }
        let count = state.plaid?.banks.filter(\.connected).count ?? 0
        if count == 0 { return state.plaid == nil ? "Not connected" : "Setup in progress" }
        return count == 1 ? "1 bank link" : "\(count) bank links"
    }
}

