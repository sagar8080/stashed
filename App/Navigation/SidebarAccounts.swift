import FinanceCore
import SwiftUI

/// The sidebar's balance sheet, as desktop finance apps lay it out: accounts grouped by type,
/// each group's subtotal in its header and each account's latest balance beside its name.
/// Only accounts in the display currency are listed, so every subtotal adds up.
struct AccountGroup: Identifiable {
    enum Kind: String, CaseIterable {
        case cash = "Cash", credit = "Credit cards", investments = "Investments", property = "Property", loans = "Loans", other = "Other accounts"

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
        let byKind = Dictionary(grouping: shown) { $0.isProperty ? .property : Kind($0.kind) }
        return Kind.allCases.compactMap { kind in
            byKind[kind].map { AccountGroup(kind: kind, accounts: $0.sorted { ($0.name, $0.id) < ($1.name, $1.id) }) }
        }
    }
}

/// Loaded only while the user has opened the disclosure. The amount has
/// priority over the name, with a second line for wide currency formats.
struct SidebarAccountSections: View {
    let groups: [AccountGroup]
    let open: (String) -> Void

    var body: some View {
        ForEach(groups) { group in
            Text(group.kind.rawValue).font(.role(.caption)).foregroundStyle(.textSecondary)
                .padding(.top, Space.x2).padding(.horizontal, Space.x2)
                .accessibilityAddTraits(.isHeader)
            ForEach(group.accounts) { account in
                let balance = money(account.balance, account.currency, cents: true)
                Button { open(account.id) } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.x2) {
                            Text(account.name).fixedSize()
                            Spacer(minLength: 0)
                            Text(balance).monospacedDigit().fixedSize()
                        }
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(account.name).lineLimit(1)
                            Text(balance).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                                .foregroundStyle(.textSecondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.font(PS.small).padding(.horizontal, Space.x2).padding(.vertical, Space.x1)
                        .frame(minHeight: 28)
                }.buttonStyle(.row)
                .help([account.name, account.institution, balance, account.asOf.formatted(date: .abbreviated, time: .omitted)]
                    .filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityLabel(account.name).accessibilityValue(balance)
                .accessibilityIdentifier("sidebar-account-" + account.id)
            }
        }
    }
}
