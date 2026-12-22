import FinanceCore
import Foundation

/// Cashback the bank actually paid, read from the ledger, to check estimates against.
public enum CashbackDeposits {
    /// Words banks use when they pay rewards out. Sign-up offers and refunds don't carry them.
    private static let wording = #"\b(cash ?back|cash ?rewards?|rewards? (redemption|redeemed|credit|deposit|payout|cash)|(redeem|redemption)\b.*\b(rewards?|cash|points))\b"#

    public static func isDeposit(_ row: LedgerTransaction) -> Bool {
        row.amount > 0 && !row.isPending && row.splitParentID == nil &&
            row.merchant.range(of: wording, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public struct Payout: Sendable, Equatable {
        public let transaction: LedgerTransaction
        /// The card it belongs to. Nil when more than one card at that bank could have paid it.
        public let card: String?
    }

    /// A payout on a card account belongs to that card. One into another account belongs to the only card
    /// held at the same bank.
    public static func find(in rows: [LedgerTransaction], accounts: [FinancialAccount], linked: [String: RewardCard]) -> [Payout] {
        let banks = Dictionary(accounts.map { ($0.id, SpendingCategory.key($0.institution)) }, uniquingKeysWith: { first, _ in first })
        return rows.filter(isDeposit).map { row in
            if let card = linked[row.accountID] { return Payout(transaction: row, card: card.id) }
            guard let bank = banks[row.accountID], !bank.isEmpty else { return Payout(transaction: row, card: nil) }
            // Every card account at the bank counts, linked or not: an unlinked one could have paid it.
            let candidates = accounts.filter { $0.kind == .credit && banks[$0.id] == bank }
            return Payout(transaction: row, card: candidates.count == 1 ? linked[candidates[0].id]?.id : nil)
        }
    }
}

/// Estimated cashback beside what the bank paid over the same dates.
public struct CashbackCheck: Sendable, Equatable {
    public let estimated: Decimal
    public let payouts: [LedgerTransaction]
    public var received: Decimal { payouts.reduce(0) { $0 + $1.amount } }
    /// Positive when the bank paid more than estimated.
    public var difference: Decimal { received - estimated }

    public init(estimated: Decimal, payouts: [LedgerTransaction]) {
        self.estimated = estimated
        self.payouts = payouts
    }
}
