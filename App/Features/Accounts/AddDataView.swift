import SwiftUI
import FinanceCore
import FinanceIntegrations

func parsedDecimal(_ text: String) -> Decimal? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "−", with: "-")
        .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
    guard value.count <= 32, value.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil else { return nil }
    return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
}

struct AddDataView: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var manual = ImportAccountDraft(kind: .checking)
    private var personalReady: Bool { !state.isSample && state.isReady }
    private var availableAccounts: [FinancialAccount] {
        // A statement can go into a connected account too: rows the bank already reported are recognised and left out.
        state.snapshot.accounts.filter { !$0.isEnteredByHand }
            .sorted { ($0.name, $0.institution, $0.id) < ($1.name, $1.institution, $1.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack {
                Caption("Personal workspace")
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle").font(.role(.heading)) }
                    .buttonStyle(.row).accessibilityLabel("Close").disabled(state.isBusy)
            }
            Text(state.source == .file ? (state.statementBatch.isBatch ? "Import statements" : "Import a statement") :
                    state.source == .bank ? "Connect a bank" : state.source == .plaid ? "Connect through Plaid" : "Record a balance")
                .font(PS.amount).foregroundStyle(PS.ink)
            Picker("Data source", selection: $state.source) {
                Text("Statement").tag(DataSource.file)
                Text("SimpleFIN").tag(DataSource.bank)
                Text("Plaid").tag(DataSource.plaid)
                Text("Manual balance").tag(DataSource.manual)
            }.pickerStyle(.segmented).labelsHidden().disabled(state.isBusy)
            Divider()
            switch state.source {
            case .file:
                StatementImportView(state: state, accounts: availableAccounts) { dismiss() }
            case .bank:
                VStack(alignment: .leading, spacing: Space.x3) {
                    if state.hasConnection {
                        Label("SimpleFIN is connected", systemImage: "checkmark.circle").font(.role(.bodyStrong))
                        Text("Sync posted transactions and current balances.").foregroundStyle(Color.textSecondary)
                    } else {
                        Text("Get a single-use setup token from SimpleFIN Bridge to connect your bank in read-only mode.")
                        Link("Get a setup token ↗", destination: URL(string: "https://bridge.simplefin.org/simplefin/create")!)
                        SecureField("Setup token", text: $token).textFieldStyle(.roundedBorder)
                    }
                    formFooter(state.hasConnection ? "Sync now" : "Connect bank",
                               disabled: !state.hasConnection && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        Task {
                            state.errorMessage = nil
                            if state.hasConnection { await state.synchronize() }
                            else if await state.connect(token: token) { token = "" }
                            if state.errorMessage == nil, state.hasConnection { dismiss() }
                        }
                    }
                }
            case .plaid:
                if state.personalReady {
                    PlaidConnectionView(state: state)
                } else {
                    Button("Open personal workspace") { Task { await state.openPersonal() } }.disabled(state.isBusy)
                }
            case .manual:
                if personalReady {
                    ImportAccountFields(draft: $manual, available: availableAccounts, manual: true)
                    formFooter("Save balance", disabled: manual.account(in: availableAccounts, manual: true) == nil) {
                        guard let account = manual.account(in: availableAccounts, manual: true) else { return }
                        Task {
                            if await state.importData(origin: ImportSource(.manual, label: "Account added by hand"),
                                                     { try ManualAccountProvider(account: account).snapshot }) { dismiss() }
                        }
                    }
                } else {
                    Button("Open personal workspace") { Task { await state.openPersonal() } }.disabled(state.isBusy)
                }
            }
            if let error = state.errorMessage {
                Label(error, systemImage: "exclamationmark.circle").font(.role(.body)).foregroundStyle(Color.attention).textSelection(.enabled)
            }
        }
        .padding(Space.x6).frame(width: 654)
        .foregroundStyle(PS.ink).tint(PS.accent).background(PS.panel)
        .interactiveDismissDisabled(state.isBusy)
        .task(id: state.source) {
            if state.source == .manual, !personalReady { await state.openPersonal() }
        }
        .onChange(of: state.source) { state.errorMessage = nil }
        .onDisappear { state.errorMessage = nil }
    }

    private func formFooter(_ title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Label("Stored on this Mac", systemImage: "lock").font(.role(.caption)).foregroundStyle(Color.textSecondary)
            Spacer()
            if state.isBusy { ProgressView().controlSize(.small) }
            Button(title, action: action).buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction)
                .disabled(disabled || state.isBusy)
        }.padding(.top, Space.x2)
    }
}
