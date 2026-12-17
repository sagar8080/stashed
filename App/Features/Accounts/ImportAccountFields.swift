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
    /// The last four digits of the account number, where the person or the statement gave them.
    var suffix = ""
    var asOf = Date()

    func account(in available: [FinancialAccount], manual: Bool) -> FinancialAccount? {
        let unit: String
        if case let .existing(id) = target, let record = available.first(where: { $0.id == id }) { unit = record.currency }
        else { unit = currency.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard var amount = parsedMoney(balance, currency: unit) else { return nil }
        // A statement prints what is owed on a card or loan as a plain number. Typed that way it is a debt,
        // not an asset. Only an explicit plus sign records a balance in your favour.
        let debt: Bool
        if case let .existing(id) = target { debt = available.first { $0.id == id }.map { $0.kind == .credit || $0.kind == .loan } ?? false }
        else { debt = kind == .credit || kind == .loan }
        if debt, amount > 0, !balance.trimmingCharacters(in: .whitespaces).hasPrefix("+") { amount = -amount }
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

extension AccountKind {
    /// The name a person would use for this kind of account.
    var title: String {
        switch self {
        case .checking: "Checking"
        case .savings: "Savings"
        case .credit: "Credit card"
        case .investment: "Investment"
        case .loan: "Loan"
        case .other: "Other"
        }
    }
}

struct ImportAccountFields: View {
    @Binding var draft: ImportAccountDraft
    let available: [FinancialAccount]
    let manual: Bool
    /// Last four digits already recorded for each account.
    var suffixes: [String: String] = [:]
    var fixedBalance = false
    var fixedDate = false

    private func label(_ account: FinancialAccount) -> String {
        let ending = suffixes[account.id].map { ", ending " + $0 } ?? ""
        return account.name + " (" + account.kind.title + ending + ", " + account.currency + ")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if !available.isEmpty {
                Picker("Destination account", selection: $draft.target) {
                    Text("Choose an account…").tag(ImportAccountTarget.choose)
                    ForEach(available) { account in
                        Text(label(account)).tag(ImportAccountTarget.existing(account.id))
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
                            ForEach(AccountKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                        }.accessibilityIdentifier("import-account-kind")
                        if !manual {
                            TextField("Last 4 digits", text: $draft.suffix).frame(width: 104)
                                .accessibilityLabel("Last four digits of the account number").accessibilityIdentifier("import-account-suffix")
                        }
                        Spacer()
                        TextField("Currency", text: $draft.currency).frame(width: 64)
                            .accessibilityLabel("Currency code").accessibilityIdentifier("import-currency")
                    }
                }
                HStack(alignment: .bottom, spacing: Space.x5) {
                    input(manual ? "Observed balance" : "Closing balance", prompt: "0.00", text: $draft.balance, id: "import-balance").disabled(fixedBalance)
                    DatePicker(manual ? "As of" : "Statement end", selection: $draft.asOf, in: ...Date(), displayedComponents: .date)
                        .fixedSize().disabled(fixedDate).accessibilityIdentifier("import-closing-date")
                }
                let kind = available.first(where: { draft.target == .existing($0.id) })?.kind ?? draft.kind
                if kind == .credit || kind == .loan {
                    Text("Enter what you owe, for example 250.00. It is recorded as a debt of −250.00. If the account is in credit, type a plus sign first: +50.00.")
                        .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func input(_ label: String, prompt: String, text: Binding<String>, id: String) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Text(label).font(.role(.caption)).foregroundStyle(Color.textSecondary)
            TextField(prompt, text: text).accessibilityLabel(label).accessibilityIdentifier(id)
        }
    }
}
