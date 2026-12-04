import SwiftUI
import FinanceCore
import FinanceIntegrations

enum ImportAccountTarget: Hashable {
    case choose, create, existing(String)
}

struct ImportAccountDraft {
    var target: ImportAccountTarget = .choose
    var name = ""
    var balance = ""
    var currency = "USD"
    var institution = ""
    var kind: AccountKind?
    var asOf = Date()

    func account(in available: [FinancialAccount], manual: Bool) -> FinancialAccount? {
        guard let amount = parsedDecimal(balance) else { return nil }
        if case let .existing(id) = target, var account = available.first(where: { $0.id == id }) {
            account.balance = amount
            account.asOf = asOf
            return account
        }
        let code = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let org = institution.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let kind, (available.isEmpty || target == .create), !title.isEmpty, Locale.commonISOCurrencyCodes.contains(code),
              !available.contains(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame && $0.currency.uppercased() == code &&
                  (org.isEmpty || $0.institution.caseInsensitiveCompare(org) == .orderedSame) }) else { return nil }
        if manual {
            return FinancialAccount(id: "manual-" + UUID().uuidString, name: title, institution: org.isEmpty ? "Manual account" : org,
                                    kind: kind, currency: code, balance: amount, asOf: asOf)
        }
        return CardStatementImporter.account(name: title, institution: org.isEmpty ? "Statement import" : org, kind: kind,
                                             currency: code, closingBalance: amount, asOf: asOf)
    }
}

struct ImportAccountFields: View {
    @Binding var draft: ImportAccountDraft
    let available: [FinancialAccount]
    let manual: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !available.isEmpty {
                Picker("Destination account", selection: $draft.target) {
                    Text("Choose an account…").tag(ImportAccountTarget.choose)
                    ForEach(available) { account in
                        Text(account.name + " (" + account.currency + ")").tag(ImportAccountTarget.existing(account.id))
                    }
                    Divider()
                    Text("Create an account").tag(ImportAccountTarget.create)
                }.accessibilityIdentifier("import-account-target")
            }
            if draft.target != .choose || available.isEmpty {
                if draft.target == .create || available.isEmpty {
                    HStack {
                        input("Account name", prompt: "Everyday card", text: $draft.name, id: "import-account-name")
                        input("Institution", prompt: "Optional", text: $draft.institution, id: "import-institution")
                    }
                    HStack {
                        Picker("Account type", selection: $draft.kind) {
                            if !manual { Text("Choose type…").tag(AccountKind?.none) }
                            ForEach(AccountKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
                        }.accessibilityIdentifier("import-account-kind")
                        Spacer()
                        TextField("Currency", text: $draft.currency).frame(width: 64)
                            .accessibilityLabel("Currency code").accessibilityIdentifier("import-currency")
                    }
                }
                HStack(alignment: .bottom, spacing: 18) {
                    input(manual ? "Observed balance" : "Closing balance", prompt: "0.00", text: $draft.balance, id: "import-balance")
                    DatePicker(manual ? "As of" : "Statement end", selection: $draft.asOf, in: ...Date(), displayedComponents: .date)
                        .fixedSize().accessibilityIdentifier("import-closing-date")
                }
                let kind = available.first(where: { draft.target == .existing($0.id) })?.kind ?? draft.kind
                if kind == .credit || kind == .loan {
                    Text("Enter debt as a negative balance, for example −250.00.")
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func input(_ label: String, prompt: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.role(.caption)).foregroundStyle(Color.textSecondary)
            TextField(prompt, text: text).accessibilityLabel(label).accessibilityIdentifier(id)
        }
    }
}
