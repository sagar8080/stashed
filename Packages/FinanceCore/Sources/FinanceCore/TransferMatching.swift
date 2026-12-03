import Foundation

/// Finds money that left one of the person's accounts and arrived in another.
public enum TransferMatcher {
    public struct Match: Equatable, Sendable {
        public let pair: TransferPair
        /// A clear match applies on its own. Any other waits for the person to confirm it,
        /// because a wrong match would hide real spending.
        public let isClear: Bool
    }

    /// The longest gap between the two sides, since transfers between banks take a few business days.
    public static let window: TimeInterval = 4 * 86400
    static let hints: Set<String> = ["transfer", "xfer", "trnsfr", "tfr", "payment", "pmt", "autopay", "epay"]

    /// Pairs posted outflows with posted inflows of the same size and currency in another account,
    /// closest dates first. Each transaction joins at most one pair.
    public static func matches(_ rows: [LedgerTransaction], accounts: [FinancialAccount],
                               excluding rejected: Set<TransferPair> = []) -> [Match] {
        let currencies = Dictionary(accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        let kinds = Dictionary(accounts.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        struct Side: Hashable { let currency: String; let size: Decimal }
        var inflows: [Side: [LedgerTransaction]] = [:]
        for row in rows where row.amount > 0 && !row.isPending {
            guard let code = currencies[row.accountID] else { continue }
            inflows[Side(currency: code, size: row.amount), default: []].append(row)
        }
        struct Candidate { let gap: TimeInterval; let pair: TransferPair; let outflow: LedgerTransaction; let inflow: LedgerTransaction }
        var candidates: [Candidate] = []
        for outflow in rows where outflow.amount < 0 && !outflow.isPending {
            guard let code = currencies[outflow.accountID] else { continue }
            for inflow in inflows[Side(currency: code, size: -outflow.amount)] ?? [] where inflow.accountID != outflow.accountID {
                let gap = abs(inflow.date.timeIntervalSince(outflow.date))
                let pair = TransferPair(outflow: TransactionKey(outflow), inflow: TransactionKey(inflow))
                guard gap <= window, !rejected.contains(pair) else { continue }
                candidates.append(Candidate(gap: gap, pair: pair, outflow: outflow, inflow: inflow))
            }
        }
        // A side with more than one possible partner is never matched on its own.
        var options: [TransactionKey: Int] = [:]
        for candidate in candidates {
            options[candidate.pair.outflow, default: 0] += 1
            options[candidate.pair.inflow, default: 0] += 1
        }
        candidates.sort { $0.gap != $1.gap ? $0.gap < $1.gap : order($0.pair, $1.pair) }
        var used = Set<TransactionKey>()
        var result: [Match] = []
        for candidate in candidates where !used.contains(candidate.pair.outflow) && !used.contains(candidate.pair.inflow) {
            used.formUnion([candidate.pair.outflow, candidate.pair.inflow])
            let unique = options[candidate.pair.outflow] == 1 && options[candidate.pair.inflow] == 1
            result.append(Match(pair: candidate.pair, isClear: unique && hasEvidence(candidate.outflow, candidate.inflow, kinds)))
        }
        return result
    }

    /// Matching amounts and dates alone can be coincidence. A transfer category on either side,
    /// transfer wording, or a payment into a card or loan account makes the match clear.
    static func hasEvidence(_ outflow: LedgerTransaction, _ inflow: LedgerTransaction, _ kinds: [String: AccountKind]) -> Bool {
        if SpendingCategory.isTransfer(outflow.category) || SpendingCategory.isTransfer(inflow.category) { return true }
        if let kind = kinds[inflow.accountID], kind == .credit || kind == .loan { return true }
        let words = Set((MerchantText.normalized(outflow.merchant) + " " + MerchantText.normalized(inflow.merchant)).split(separator: " ").map(String.init))
        return !words.isDisjoint(with: hints)
    }

    static func order(_ first: TransferPair, _ second: TransferPair) -> Bool {
        (first.outflow.rowKey, first.inflow.rowKey) < (second.outflow.rowKey, second.inflow.rowKey)
    }
}
