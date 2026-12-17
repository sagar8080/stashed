import Foundation

/// Classify only the entries included in this cash-flow period. Equal dollar
/// amounts alone do not establish that two accounts exchanged money.
public struct TransferBreakdown: Sendable {
    public struct Group: Identifiable, Sendable {
        public enum ID: Hashable, Sendable {
            case linked(from: String, to: String)
            case single(account: String, incoming: Bool, description: String, category: String, peer: String?)
        }
        public let id: ID
        public let rows: [LedgerTransaction]
        public let amount: Decimal
        public let title: String
        public let detail: String
    }

    /// Magnitudes for the gross amounts, including both sides of linked payments.
    public let sent: Decimal
    public let received: Decimal
    /// Payments classified by the ledger, separate from other transfers. Paired
    /// internal payments are neutral and already represented by their account route.
    public let cardPayments: Decimal
    public let cardPaymentCount: Int
    public let toSavings: Decimal
    public let fromSavings: Decimal
    public let otherSent: Decimal
    public let incoming: Decimal
    public let linked: [Group]
    public let unpaired: [Group]
    public var net: Decimal { received - sent }

    public func group(_ id: Group.ID) -> Group? {
        switch id {
        case .linked: linked.first { $0.id == id }
        case .single: unpaired.first { $0.id == id }
        }
    }

    public init(flow: MonthlyCashFlow, accounts: [String: String]) {
        let rows = flow.transfers
        let keys = Set(rows.map(TransactionKey.init))
        func key(_ row: LedgerTransaction) -> Group.ID {
            let id = TransactionKey(row)
            if let peer = row.transferPeer, flow.linkedKeys.contains(id) {
                return row.amount < 0 ? .linked(from: row.accountID, to: peer.accountID)
                    : .linked(from: peer.accountID, to: row.accountID)
            }
            // A linked payment can straddle a month boundary. Retain the visible
            // side without silently pulling another period's amount into this one.
            let peer = row.transferPeer.flatMap { !keys.contains($0) ? $0.accountID : nil }
            return .single(account: row.accountID, incoming: row.amount > 0,
                           description: MerchantName.key(row.merchant), category: SpendingCategory.key(row.category), peer: peer)
        }

        sent = rows.reduce(0) { $0 - min(0, $1.amount) }
        received = rows.reduce(0) { $0 + max(0, $1.amount) }
        var pairs: [Group] = [], singles: [Group] = []
        for (id, entries) in Dictionary(grouping: rows, by: key) {
            switch id {
            case .linked(let from, let to):
                let principal = entries.reduce(Decimal.zero) { $0 + max(0, $1.amount) }
                pairs.append(Group(id: id, rows: entries, amount: principal,
                                   title: accounts[from] ?? "Source account", detail: "To " + (accounts[to] ?? "Destination account")))
            case .single(let account, let incoming, _, let category, let peer):
                let name = MerchantName.display(entries[0].merchant)
                let accountName = accounts[account] ?? "Account"
                let kind = SpendingCategory.isSavingsTransfer(category) ? "Savings" : (category.contains("payment") ? "Card payment" : "Transfer")
                let note = peer.map { "Other side outside view" + (accounts[$0].map { " in " + $0 } ?? "") } ?? kind
                let detail = (incoming ? "Into " : "From ") + accountName + "  /  " + note
                singles.append(Group(id: id, rows: entries, amount: entries.reduce(0) { $0 + $1.amount },
                                     title: name.isEmpty ? kind : name, detail: detail))
            }
        }
        func ranked(_ lhs: Group, _ rhs: Group) -> Bool {
            if abs(lhs.amount) != abs(rhs.amount) { return abs(lhs.amount) > abs(rhs.amount) }
            return ledgerRowOrder(lhs.rows[0], rhs.rows[0])
        }
        cardPayments = -flow.amount(for: .cardPayments)
        cardPaymentCount = flow.transactions(for: .cardPayments).count
        toSavings = -flow.amount(for: .savingsOut)
        fromSavings = flow.amount(for: .savingsIn)
        otherSent = -flow.amount(for: .transfersOut)
        incoming = flow.amount(for: .transfersIn)
        linked = pairs.sorted(by: ranked)
        unpaired = singles.sorted(by: ranked)
    }
}
