import Foundation
import FinanceCore

/// A purchase the person says should come back as a refund. Saved with the person's other
/// decisions in the encrypted ledger.
public struct ExpectedRefund: Identifiable, Codable, Equatable, Sendable {
    public var id: String { purchase.rowKey }
    public var purchase: TransactionKey
    /// What should come back. Nil means the whole purchase.
    public var amount: Decimal?
    public var markedOn: Date
    /// How long the person gives it before Stashed raises it.
    public var days: Int

    public init(purchase: TransactionKey, amount: Decimal? = nil, markedOn: Date, days: Int = 14) {
        self.purchase = purchase
        self.amount = amount
        self.markedOn = markedOn
        self.days = days
    }
}

public struct RefundStatus: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Credits from the merchant cover the expected amount.
        case received
        case waiting(daysLeft: Int)
        case overdue(days: Int)
        /// The purchase is no longer in the ledger.
        case purchaseMissing
    }

    public var id: String { expected.id }
    public let expected: ExpectedRefund
    public let purchase: LedgerTransaction?
    public let amount: Decimal
    public let received: Decimal
    public var outstanding: Decimal { max(0, amount - received) }
    public let state: State
    /// The credits counted toward this refund, newest first.
    public let credits: [LedgerTransaction]
}

/// Matches expected refunds to credits: money in from the same merchant on the same account,
/// on or after the purchase. A credit counts toward one refund only.
public enum RefundTracker {
    public static func status(of expected: [ExpectedRefund], in snapshot: LedgerSnapshot, asOf: Date, calendar: Calendar = .current) -> [RefundStatus] {
        let byKey = Dictionary(snapshot.transactions.filter { $0.splitParentID == nil }.map { (TransactionKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        var used = Set<TransactionKey>()
        let today = calendar.startOfDay(for: asOf)
        // Older purchases claim credits first.
        let ordered = expected.sorted { (byKey[$0.purchase]?.date ?? .distantFuture, $0.id) < (byKey[$1.purchase]?.date ?? .distantFuture, $1.id) }
        let statuses: [RefundStatus] = ordered.map { item in
            guard let purchase = byKey[item.purchase], purchase.amount < 0 else {
                return RefundStatus(expected: item, purchase: nil, amount: item.amount ?? 0, received: 0, state: .purchaseMissing, credits: [])
            }
            let amount = min(item.amount ?? -purchase.amount, -purchase.amount)
            let merchant = purchase.merchantMatchKey
            let candidates = snapshot.transactions.filter {
                $0.accountID == purchase.accountID && $0.amount > 0 && $0.splitParentID == nil && $0.date >= calendar.startOfDay(for: purchase.date) &&
                    $0.date <= asOf && $0.merchantMatchKey == merchant && !used.contains(TransactionKey($0))
            }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            var credits: [LedgerTransaction] = []
            // One credit for the exact amount is the refund; otherwise earlier credits add up to it.
            if let exact = candidates.first(where: { $0.amount == amount }) {
                credits = [exact]
            } else {
                var total: Decimal = 0
                for credit in candidates where total < amount {
                    // A credit a little over what was expected (tax, shipping) is still the refund. One far
                    // larger belongs to some other purchase.
                    guard total + credit.amount <= amount * 5 / 4 else { continue }
                    credits.append(credit)
                    total += credit.amount
                }
            }
            used.formUnion(credits.map(TransactionKey.init))
            let received = credits.reduce(Decimal.zero) { $0 + $1.amount }
            let waited = calendar.dateComponents([.day], from: calendar.startOfDay(for: item.markedOn), to: today).day ?? 0
            let state: RefundStatus.State = received >= amount ? .received : waited > item.days ? .overdue(days: waited - item.days) : .waiting(daysLeft: item.days - waited)
            return RefundStatus(expected: item, purchase: purchase, amount: amount, received: received, state: state,
                                credits: credits.sorted { ($0.date, $0.id) > ($1.date, $1.id) })
        }
        let order = Dictionary(expected.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return statuses.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    /// Refunds past their day, for Review.
    public static func problems(_ statuses: [RefundStatus], in snapshot: LedgerSnapshot) -> [PossibleProblem] {
        let currencies = Dictionary(snapshot.accounts.map { ($0.id, $0.currency.uppercased()) }, uniquingKeysWith: { first, _ in first })
        return statuses.compactMap { status in
            guard case .overdue(let days) = status.state, let purchase = status.purchase else { return nil }
            let code = currencies[purchase.accountID] ?? "USD"
            let part = status.received > 0 ? "\(status.received.formatted(.currency(code: code))) has come back so far. " : ""
            return PossibleProblem(
                id: "refund|" + status.id + "|\(status.credits.count)", kind: .refundOverdue, title: "Refund from \(MerchantName.display(purchase.merchant)) hasn’t arrived",
                subject: MerchantName.display(purchase.merchant), brief: "Refund \(days) \(days == 1 ? "day" : "days") overdue",
                detail: "You expected \(status.amount.formatted(.currency(code: code))) back within \(status.expected.days) days. \(part)It is \(days) \(days == 1 ? "day" : "days") past that.",
                evidence: [purchase] + status.credits)
        }
    }
}
