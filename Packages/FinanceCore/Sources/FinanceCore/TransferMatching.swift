import Foundation

/// Finds money that left one of the person's accounts and arrived in another.
public enum TransferMatcher {
    public struct Match: Equatable, Sendable {
        public let pair: TransferPair
        /// A clear match applies on its own. Any other waits for the person to confirm it,
        /// because a wrong match would hide real spending.
        public let isClear: Bool
    }

    /// Banks report posting days. A morning feed and an evening statement four dates apart
    /// can differ by more than 96 hours, particularly across daylight saving changes.
    public static let postingDays = 4
    public static let window: TimeInterval = TimeInterval(postingDays) * 86400
    static let hints: Set<String> = ["transfer", "xfer", "trnsfr", "tfr"]

    /// Pairs posted outflows with posted inflows of the same size and currency in another account,
    /// strongest evidence first and then closest dates. Each transaction joins at most one pair.
    public static func matches(_ rows: [LedgerTransaction], accounts: [FinancialAccount],
                               excluding rejected: Set<TransferPair> = [], calendar: Calendar = .current) -> [Match] {
        matches(rows, accounts: accounts, excluding: rejected, calendar: calendar, isFallbackCredit: { _ in false })
    }

    /// Only the overlay can distinguish a provisional card credit from a
    /// statement category or a decision made by the person.
    static func matches(_ rows: [LedgerTransaction], accounts: [FinancialAccount],
                        excluding rejected: Set<TransferPair>, calendar: Calendar, isFallbackCredit: (TransferPair) -> Bool) -> [Match] {
        let currencies = Dictionary(grouping: accounts, by: \.id).compactMapValues { group -> String? in
            guard group.count == 1, CurrencyPrecision.isValid(group[0].currency) else { return nil }
            return group[0].currency.uppercased()
        }
        let precision = currencies.mapValues(CurrencyPrecision.digits)
        let kinds = Dictionary(accounts.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        struct Side: Hashable { let currency: String; let size: Decimal }
        var inflows: [Side: [LedgerTransaction]] = [:]
        for row in rows where row.amount > 0 && !row.isPending {
            guard let code = currencies[row.accountID], let scale = precision[row.accountID],
                  CurrencyPrecision.isExact(row.amount, digits: scale), row.date.timeIntervalSinceReferenceDate.isFinite else { continue }
            inflows[Side(currency: code, size: row.amount), default: []].append(row)
        }
        // Binary search by posting date. Never materialize the Cartesian
        // product of two large groups of identical amounts.
        for key in inflows.keys where inflows[key]!.count > 1 {
            inflows[key]!.sort { $0.date == $1.date ? ledgerRowOrder($0, $1) : $0.date < $1.date }
        }
        struct Candidate { let gap: TimeInterval; let pair: TransferPair; let evidence: Evidence }
        var candidates: [Candidate] = []
        var crowded = [Side: [Int: Int]]()
        var bounds = [Date: DateInterval]()
        var descriptions = [TransactionKey: Description]()
        func facts(_ row: LedgerTransaction) -> Description {
            let key = TransactionKey(row)
            if let known = descriptions[key] { return known }
            let value = Description(row)
            descriptions[key] = value
            return value
        }
        for outflow in rows where outflow.amount < 0 && !outflow.isPending {
            guard let code = currencies[outflow.accountID], outflow.date.timeIntervalSinceReferenceDate.isFinite,
                  !outflow.amount.isNaN else { continue }
            let side = Side(currency: code, size: -outflow.amount)
            guard let bucket = inflows[side] else { continue }
            func bound(_ date: Date) -> Int {
                var lo = 0, hi = bucket.count
                while lo < hi {
                    let mid = lo + (hi - lo) / 2
                    if bucket[mid].date < date { lo = mid + 1 }
                    else { hi = mid }
                }
                return lo
            }
            let day = calendar.startOfDay(for: outflow.date)
            if bounds[day] == nil, let first = calendar.date(byAdding: .day, value: -postingDays, to: day),
               let after = calendar.date(byAdding: .day, value: postingDays + 1, to: day) {
                bounds[day] = DateInterval(start: calendar.startOfDay(for: first), end: calendar.startOfDay(for: after))
            }
            guard let interval = bounds[day] else { continue }
            let start = bound(interval.start), end = bound(interval.end)
            if end - start > 16 {
                // Very dense windows cannot safely prove uniqueness from a
                // truncated search. Mark every affected inflow as disputed.
                crowded[side, default: [:]][start, default: 0] += 1
                crowded[side, default: [:]][end, default: 0] -= 1
            }
            for inflow in bucket[start..<min(end, start + 16)] where inflow.accountID != outflow.accountID {
                let pair = TransferPair(outflow: TransactionKey(outflow), inflow: TransactionKey(inflow))
                guard !rejected.contains(pair) else { continue }
                let gap = abs(inflow.date.timeIntervalSince(outflow.date))
                let evidence = evidenceForPair(facts(outflow), facts(inflow), from: kinds[outflow.accountID],
                                               to: kinds[inflow.accountID], fallback: { isFallbackCredit(pair) })
                candidates.append(Candidate(gap: gap, pair: pair, evidence: evidence))
            }
        }
        // A truncated window cannot establish uniqueness, even if its visible candidates
        // would otherwise have strong evidence.
        var options: [TransactionKey: Int] = [:]
        for (side, changes) in crowded {
            var depth = 0
            for (index, item) in (inflows[side] ?? []).enumerated() {
                depth += changes[index, default: 0]
                if depth > 0 { options[TransactionKey(item)] = 2 }
            }
        }
        var plausible = options
        for candidate in candidates {
            options[candidate.pair.outflow, default: 0] += 1
            options[candidate.pair.inflow, default: 0] += 1
            if candidate.evidence != .contradicted {
                plausible[candidate.pair.outflow, default: 0] += 1
                plausible[candidate.pair.inflow, default: 0] += 1
            }
        }
        // A known purchase or a payment to a different account type cannot be a competing
        // leg of a corroborated transfer. Unexplained alternatives still prevent pairing.
        func clear(_ candidate: Candidate) -> Bool {
            let pair = candidate.pair
            switch candidate.evidence {
            case .reciprocal: return plausible[pair.outflow] == 1 && plausible[pair.inflow] == 1
            case .oneSided: return options[pair.outflow] == 1 && options[pair.inflow] == 1
            case .uncertain, .contradicted: return false
            }
        }
        candidates.sort {
            if $0.evidence != $1.evidence { return $0.evidence.rawValue > $1.evidence.rawValue }
            return $0.gap != $1.gap ? $0.gap < $1.gap : order($0.pair, $1.pair)
        }
        var used = Set<TransactionKey>()
        var result: [Match] = []
        for candidate in candidates where !used.contains(candidate.pair.outflow) && !used.contains(candidate.pair.inflow) {
            used.formUnion([candidate.pair.outflow, candidate.pair.inflow])
            result.append(Match(pair: candidate.pair, isClear: clear(candidate)))
        }
        return result
    }

    private enum Evidence: Int {
        case contradicted, uncertain, oneSided, reciprocal
    }

    /// A category alone cannot identify a peer. Keep contradictory evidence separate from
    /// an unexplained posting, which remains a potential competing leg.
    private struct Description {
        let text: String
        let outside: Bool
        let cardPayment: Bool
        let cardCredit: Bool
        let savings: Bool
        let transfer: Bool
        let payment: Bool
        let destination: AccountKind?
        let origin: AccountKind?

        init(_ row: LedgerTransaction) {
            let normalized = MerchantText.normalized(row.merchant)
            text = normalized
            let words = Set(normalized.split(separator: " ").map(String.init))
            let category = SpendingCategory.key(row.category)
            let movement = SpendingCategory.isTransfer(category)
            let provisional = category == "card credit"
            let contrary = (!movement && !LedgerHealth.isUncategorized(category) && category != "other" && !provisional) ||
                conflicts(words, text: normalized)
            cardCredit = provisional
            outside = contrary
            payment = !words.isDisjoint(with: paymentWords)
            let cardDebit = row.amount < 0 && !movement && !contrary &&
                !words.isDisjoint(with: cardWords) &&
                MerchantCategorizer.category(merchant: row.merchant, amount: row.amount) == "Credit Card Payment"
            cardPayment = (movement && category.contains("card")) || cardDebit
            transfer = movement || cardDebit || !words.isDisjoint(with: hints)
            savings = SpendingCategory.isSavingsTransfer(category)
            let padded = " " + normalized + " "
            func route(_ direction: String) -> AccountKind? {
                guard !words.isDisjoint(with: hints) else { return nil }
                if ["sav", "savings", "hysa"].contains(where: { padded.contains(" " + direction + " " + $0 + " ") }) { return .savings }
                if ["chk", "checking"].contains(where: { padded.contains(" " + direction + " " + $0 + " ") }) { return .checking }
                return nil
            }
            destination = route("to")
            origin = route("from")
        }

        func contradicts(from: AccountKind, to: AccountKind) -> Bool {
            if outside || (origin != nil && origin != from) || (destination != nil && destination != to) { return true }
            if savings && (from != .savings && to != .savings || to == .credit) { return true }
            return false
        }
    }

    private static func evidenceForPair(_ debit: Description, _ credit: Description, from: AccountKind?,
                                        to: AccountKind?, fallback: () -> Bool) -> Evidence {
        guard let from, let to else { return .uncertain }
        guard !debit.contradicts(from: from, to: to), !credit.contradicts(from: from, to: to) else { return .contradicted }
        // A payment increases the card balance (reduces debt). A card purchase or reversal
        // cannot explain a same-size deposit into checking or savings.
        if debit.cardPayment && to != .credit { return .contradicted }
        if credit.cardPayment && to != .credit && to != .loan { return .contradicted }
        if from == .credit { return .uncertain }
        if to == .credit {
            guard from == .checking || from == .savings, debit.transfer else { return .uncertain }
            if credit.cardCredit {
                // The overlay distinguishes an assigned refund from its own provisional label.
                guard debit.cardPayment, ["ach credit", "online ach credit", "thank you"].contains(credit.text),
                      fallback() else { return .uncertain }
                return .oneSided
            }
            if credit.payment || credit.transfer { return .reciprocal }
            return debit.cardPayment && credit.text == "thank you" ? .oneSided : .uncertain
        }
        if credit.cardCredit { return .uncertain }
        if debit.transfer && (credit.transfer || (to == .loan && credit.payment)) { return .reciprocal }
        if debit.transfer && ["deposit", "ach credit", "online ach credit"].contains(credit.text) { return .oneSided }
        if credit.transfer && ["ach debit", "online ach debit"].contains(debit.text) { return .oneSided }
        return .uncertain
    }

    private static let paymentWords: Set<String> = ["payment", "pmt", "autopay", "epay", "epayment"]
    private static let cardWords: Set<String> = [
        "card", "credit", "creditcard", "cardmember", "crcardpmt", "amex", "express", "citi", "discover", "applecard", "barclaycard"
    ]
    private static let incompatibleWords: Set<String> = [
        "refund", "refunded", "reimburse", "reimbursed", "reimbursement", "reversal", "reversed", "returned", "return",
        "chargeback", "adjustment", "fee", "fees", "interest", "reward", "rewards", "cashback", "payroll", "salary",
        "purchase", "venmo", "zelle", "paypal"
    ]

    private static func conflicts(_ words: Set<String>, text: String) -> Bool {
        let padded = " " + text + " "
        return !words.isDisjoint(with: incompatibleWords) || padded.contains(" cash app ") ||
            padded.contains(" apple cash ") || padded.contains(" cash back ")
    }

    /// True when a card or loan credit is a payment, excluding reversals and adjustments.
    static func readsAsPayment(_ merchant: String) -> Bool {
        let text = MerchantText.normalized(merchant)
        let words = Set(text.split(separator: " ").map(String.init))
        return !words.isDisjoint(with: paymentWords) && !conflicts(words, text: text)
    }

    static func order(_ first: TransferPair, _ second: TransferPair) -> Bool {
        (first.outflow.rowKey, first.inflow.rowKey) < (second.outflow.rowKey, second.inflow.rowKey)
    }
}
