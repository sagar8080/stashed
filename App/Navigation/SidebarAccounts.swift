import FinanceCore
import SwiftUI

/// What the sidebar can select: an area, or one account, which opens its transactions.
enum SidebarItem: Hashable {
    case area(Area)
    case account(String)
}

/// The sidebar's balance sheet, as desktop finance apps lay it out: accounts grouped by type,
/// each group's subtotal in its header and each account's latest balance beside its name.
/// Only accounts in the display currency are listed, so every subtotal adds up.
struct AccountGroup: Identifiable {
    enum Kind: String, CaseIterable {
        case cash = "Cash", credit = "Credit cards", investments = "Investments", loans = "Loans", other = "Other accounts"

        init(_ kind: AccountKind) {
            switch kind {
            case .checking, .savings: self = .cash
            case .credit: self = .credit
            case .investment: self = .investments
            case .loan: self = .loans
            case .other: self = .other
            }
        }
    }

    let kind: Kind
    let accounts: [FinancialAccount]
    var id: Kind { kind }
    var total: Decimal { accounts.reduce(0) { $0 + $1.balance } }

    static func groups(_ accounts: [FinancialAccount], currency: String) -> [AccountGroup] {
        let shown = accounts.filter { $0.currency.caseInsensitiveCompare(currency) == .orderedSame }
        let byKind = Dictionary(grouping: shown) { Kind($0.kind) }
        return Kind.allCases.compactMap { kind in
            byKind[kind].map { AccountGroup(kind: kind, accounts: $0.sorted { ($0.name, $0.id) < ($1.name, $1.id) }) }
        }
    }
}

/// One section per account type. Whole balances omit trailing zeros here. The Accounts
/// screen has the exact amounts. Debt shows its minus sign and stays neutral: owing on a card
/// is a state, not a loss.
struct SidebarAccountSections: View {
    let groups: [AccountGroup]
    let currency: String

    var body: some View {
        ForEach(groups) { group in
            Section {
                ForEach(group.accounts) { account in
                    HStack(spacing: Space.x2) {
                        // No icon: the section names the type, and the name needs the room.
                        Text(account.name).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Space.x2)
                        Text(money(account.balance, account.currency))
                            .font(.role(.amount)).foregroundStyle(.textSecondary)
                    }
                    .tag(SidebarItem.account(account.id))
                    .help([account.institution, "Balance as of " + account.asOf.formatted(date: .abbreviated, time: .omitted)]
                        .filter { !$0.isEmpty }.joined(separator: ", "))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sidebar-account-" + account.id)
                }
            } header: {
                HStack {
                    Text(group.kind.rawValue)
                    Spacer(minLength: Space.x2)
                    Text(money(group.total, currency)).monospacedDigit()
                }
                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Net worth at the foot of the sidebar, under the accounts it adds up. Opens Net Worth.
struct SidebarNetWorth: View {
    let total: Decimal?
    let currency: String
    /// Set when accounts in other currencies exist: the total covers this currency only, and says so.
    var partial = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline) {
                Text(partial ? "Net worth, " + currency + " only" : "Net worth").foregroundStyle(.textSecondary)
                Spacer(minLength: Space.x2)
                Text(total.map { money($0, currency) } ?? "—").font(.role(.amountStrong)).foregroundStyle(.text)
            }
            .font(.role(.body))
            .contentShape(Rectangle())
        }
        .buttonStyle(.row)
        .help("Every account in \(currency), at its latest balance")
        .accessibilityIdentifier("sidebar-net-worth")
    }
}
