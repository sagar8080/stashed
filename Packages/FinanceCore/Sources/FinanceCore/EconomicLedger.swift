import Foundation

public enum EconomicKind: String, Codable, Sendable, CaseIterable {
    case income, expense, savings, cardPayment, transfer, debtPrincipal, investment, valuation, unresolved

    public var isMovement: Bool {
        switch self {
        case .savings, .cardPayment, .transfer, .debtPrincipal, .investment: true
        default: false
        }
    }

    /// Shared by matching and journal construction so an inferred route cannot silently
    /// replace a different movement purpose the person explicitly chose.
    public static func paired(from source: AccountKind?, to destination: AccountKind?) -> Self {
        if destination == .credit { return .cardPayment }
        if destination == .savings || source == .savings { return .savings }
        if destination == .loan || source == .loan { return .debtPrincipal }
        if destination == .investment { return .investment }
        return .transfer
    }
}

public enum Ownership: String, Codable, Sendable { case owned, external, unknown }

public struct StatementInterval: Sendable, Equatable, Codable {
    public let accountID: String
    public let firstDay: Date
    public let lastDay: Date

    public init(accountID: String, firstDay: Date, lastDay: Date) {
        self.accountID = accountID
        self.firstDay = firstDay
        self.lastDay = lastDay
    }
}

public struct LedgerEvidence: Equatable, Sendable {
    public var ownership: [String: Ownership] = [:]
    public var intervals: [StatementInterval] = []
    public var overrides: [TransactionKey: EconomicKind] = [:]
    public init() {}
}

public struct Posting: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        case account(String), income, expense, clearing, valuation, unresolved
    }
    public let role: Role
    public let source: TransactionKey
    public let splitID: String?
    public let date: Date
    public let amount: Decimal
    public let currency: String
}

public struct JournalEvent: Equatable, Sendable, Identifiable {
    public enum Resolution: Equatable, Sendable { case observed, paired, missingPeer, unresolved }
    public enum Basis: Sendable {
        case confirmedPair, automaticPair, correction, statementAllocation, split, invalidLink, invalidSplit, classification
    }
    public let basis: Basis
    public let id: TransactionKey
    public let kind: EconomicKind
    public let resolution: Resolution
    public let postings: [Posting]
    public let observed: [LedgerTransaction]
    public let policyVersion: Int

    public var balances: Bool {
        guard let first = observed.first, let unit = postings.first?.currency, !unit.isEmpty else { return false }
        if resolution == .paired {
            guard kind.isMovement, observed.count == 2, first.accountID != observed[1].accountID,
                  first.amount < 0, observed[1].amount == -first.amount,
                  first.transferPeer == TransactionKey(observed[1]), observed[1].transferPeer == TransactionKey(first)
            else { return false }
        } else if observed.count != 1 { return false }
        // Verify both the bank leg and its exact counter-entry. A journal can
        // sum to zero while assigning two equal amounts to the wrong accounts.
        let direct = resolution == .paired && postings.count == 2
        guard direct || postings.count == 2 * observed.count else { return false }
        for (index, row) in observed.enumerated() {
            let position = direct ? index : 2 * index
            let leg = postings[position]
            guard leg.role == .account(row.accountID), leg.currency == unit, leg.source == row.ledgerKey,
                  !leg.amount.isNaN, leg.amount == row.amount, leg.date == row.date else { return false }
            if direct { continue }
            let other = postings[position + 1]
            let expected: Posting.Role = switch kind {
            case .income: .income
            case .expense: .expense
            case .valuation: .valuation
            case .unresolved: .unresolved
            default: .clearing
            }
            guard other.role == expected, other.currency == unit, other.amount == -leg.amount,
                  other.date == leg.date, other.source == leg.source, other.splitID == leg.splitID else { return false }
        }
        return true
    }
}

/// Pure projection. Resolve against the whole workspace once, then slice by date or account.
public struct EconomicLedger: Sendable {
    public static let policyVersion = 1
    public let presented: PresentedLedger
    public let events: [JournalEvent]
    public let sourceIndex: [TransactionKey: [Int]]
    public let evidence: LedgerEvidence
    public let invalidSources: Set<TransactionKey>
    let inputIssues: [LedgerInputIssue]
    let invalidPostings: [(key: TransactionKey, date: Date)]

    public init(snapshot: LedgerSnapshot, overlay: LedgerOverlay = .init(), calendar: Calendar = .current) {
        var source = snapshot
        source.accounts = overlay.corrected(source.accounts)
        source.accounts.removeAll { (overlay.evidence.ownership[$0.id] ?? .owned) != .owned }
        source.transactions.removeAll { (overlay.evidence.ownership[$0.accountID] ?? .owned) != .owned }
        var issues = [LedgerInputIssue]()
        let supplied = Set(source.accounts.map(\.id))
        let repeated = Set(Dictionary(grouping: source.accounts, by: \.id).filter { $0.value.count > 1 }.keys)
        for id in repeated { issues.append(.init(.record, id)) }
        source.accounts.removeAll { account in
            if repeated.contains(account.id) { return true }
            guard CurrencyPrecision.isValid(account.currency) else {
                issues.append(.init(.currency, account.id))
                return true
            }
            guard !account.id.isEmpty, account.asOf.timeIntervalSinceReferenceDate.isFinite else {
                issues.append(.init(.record, account.id, account.currency))
                return true
            }
            if !CurrencyPrecision.isExact(account.balance, currency: account.currency) {
                issues.append(.init(.amount, account.id, account.currency, date: account.asOf, isBalance: true))
                // A finite valuation may be more precise than a cash posting.
                // Keep the observation as supplied and flag it, never round it.
                return account.balance.isNaN || abs(account.balance) >= 1_000_000_000_000_000_000
            }
            return false
        }
        let accounts = Dictionary(uniqueKeysWithValues: source.accounts.map { ($0.id, $0) })
        let digits = accounts.mapValues { CurrencyPrecision.digits($0.currency) }
        var invalid = Set<TransactionKey>(), seen = Set<TransactionKey>()
        for row in source.transactions {
            let key = TransactionKey(row)
            guard let account = accounts[row.accountID], let scale = digits[row.accountID] else {
                if !supplied.contains(row.accountID) { issues.append(.init(.record, row.accountID, date: row.date)) }
                invalid.insert(key)
                continue
            }
            if !seen.insert(key).inserted || row.id.isEmpty || !row.date.timeIntervalSinceReferenceDate.isFinite {
                issues.append(.init(.record, row.accountID, account.currency))
                invalid.insert(key)
            } else if !CurrencyPrecision.isExact(row.amount, digits: scale) {
                if !row.isPending { issues.append(.init(.amount, row.accountID, account.currency, date: row.date)) }
                invalid.insert(key)
            }
        }
        source.transactions.removeAll { invalid.contains(TransactionKey($0)) }
        var recorded = [String: [Date: Decimal]]()
        var disputed = [String: Set<Date>]()
        source.balances.removeAll { balance in
            guard let account = accounts[balance.accountID], let scale = digits[balance.accountID] else {
                if !supplied.contains(balance.accountID), (overlay.evidence.ownership[balance.accountID] ?? .owned) == .owned {
                    issues.append(.init(.record, balance.accountID, date: balance.date, isBalance: true))
                }
                return true
            }
            guard balance.date.timeIntervalSinceReferenceDate.isFinite else {
                issues.append(.init(.record, balance.accountID, account.currency))
                return true
            }
            // The current report wins a tie and is already validated above.
            if balance.date == account.asOf { return balance.amount != account.balance }
            if !CurrencyPrecision.isExact(balance.amount, digits: scale) {
                issues.append(.init(.amount, balance.accountID, account.currency, date: balance.date, isBalance: true))
                if balance.amount.isNaN || abs(balance.amount) >= 1_000_000_000_000_000_000 { return true }
            }
            if let prior = recorded[balance.accountID]?[balance.date] {
                if prior != balance.amount, disputed[balance.accountID, default: []].insert(balance.date).inserted {
                    issues.append(.init(.record, balance.accountID, account.currency, date: balance.date, isBalance: true))
                }
                return true
            }
            recorded[balance.accountID, default: [:]][balance.date] = balance.amount
            return false
        }
        if !disputed.isEmpty {
            // Neither of two conflicting historical reports has priority. Keep
            // both in storage but neither as evidence for an opening or close.
            source.balances.removeAll { disputed[$0.accountID]?.contains($0.date) == true }
        }
        var rules = overlay
        // A stale split cannot define an identity for a newly imported row.
        rules.splits = rules.splits.filter { seen.contains($0.key) && !invalid.contains($0.key) }
        // Resolve before applying presentation aliases. Classify unlabeled input only once.
        rules.categoryAliases = [:]
        // Classification, splits and transfer matching use the actual descriptors.
        // Mask all presented rows and journal evidence only once the purpose is known.
        rules.privateMerchants = []
        rules.localCategories = [:]
        let labelSources = overlay.privateMerchantIDs.isEmpty && overlay.localCategories.isEmpty
            ? [:] : Dictionary(uniqueKeysWithValues: source.transactions.map { (TransactionKey($0), $0) })
        var lineOwners = [TransactionKey: TransactionKey]()
        var collisions = Set<TransactionKey>()
        for index in source.transactions.indices {
            var row = source.transactions[index]
            // Derived fields in a previously presented snapshot are never
            // evidence for a new match or a substitute for a stored decision.
            row.transferPeer = nil
            row.economicKind = nil
            row.splitParentID = nil
            let key = TransactionKey(row)
            if rules.splits[key] == nil, rules.edits[key]?.category == nil, rules.evidence.overrides[key] == nil,
               let lines = Self.printedAllocation(row) {
                rules.splits[key] = lines
            }
            if let lines = rules.splits[key] {
                let identities = lines.indices.map { lines[$0].identity ?? row.id + "#split-\($0 + 1)" }
                let collision = lines.indices.contains { index in
                    let generated = row.id + "#split-\(index + 1)"
                    let identity = identities[index]
                    return seen.contains(.init(accountID: row.accountID, transactionID: generated)) ||
                        identity.isEmpty || seen.contains(.init(accountID: row.accountID, transactionID: identity))
                }
                let precise = digits[row.accountID].map { scale in
                    lines.allSatisfy { CurrencyPrecision.isExact($0.amount, digits: scale) }
                } ?? false
                if !precise || !SplitLine.isValid(lines, total: row.amount) || collision || Set(identities).count != identities.count {
                    issues.append(.init(precise ? .record : .amount, row.accountID, accounts[row.accountID]?.currency, date: row.date))
                    invalid.insert(key)
                    rules.splits[key] = nil
                    rules.evidence.overrides[key] = .unresolved
                } else {
                    for id in identities {
                        let piece = TransactionKey(accountID: key.accountID, transactionID: id)
                        if let owner = lineOwners.updateValue(key, forKey: piece) {
                            collisions.insert(owner)
                            collisions.insert(key)
                        }
                    }
                }
            }
            if SpendingCategory.key(row.category).isEmpty {
                row.category = MerchantCategorizer.category(merchant: row.merchant, amount: row.amount)
            }
            source.transactions[index] = row
        }
        for key in collisions {
            issues.append(.init(.record, key.accountID, accounts[key.accountID]?.currency))
            invalid.insert(key)
            rules.splits[key] = nil
            rules.evidence.overrides[key] = .unresolved
        }
        var view = source.presented(with: rules, calendar: calendar)
        var rows = view.snapshot.transactions
        if !labelSources.isEmpty {
            for i in view.hidden.indices {
                if let original = labelSources[view.hidden[i].ledgerKey] {
                    overlay.applyLabels(to: &view.hidden[i], original: original)
                }
            }
            for i in rows.indices where rows[i].isPending {
                if let original = labelSources[rows[i].ledgerKey] { overlay.applyLabels(to: &rows[i], original: original) }
            }
        }
        let positions = Dictionary(rows.indices.map { (TransactionKey(rows[$0]), $0) }, uniquingKeysWith: { first, _ in first })
        let broken = Set(overlay.linkedTransfers.flatMap { pair -> [TransactionKey] in
            guard let a = positions[pair.outflow], let b = positions[pair.inflow],
                  rows[a].transferPeer == pair.inflow, rows[b].transferPeer == pair.outflow else {
                return [pair.outflow, pair.inflow]
            }
            return []
        })
        for key in broken {
            guard let index = positions[key] else { continue }
            issues.append(.init(.record, key.accountID, accounts[key.accountID]?.currency, date: rows[index].date))
        }
        var lineIDs = [TransactionKey: String]()
        for (key, lines) in rules.splits {
            for (index, line) in lines.enumerated() {
                let part = TransactionKey(accountID: key.accountID, transactionID: key.transactionID + "#split-\(index + 1)")
                lineIDs[part] = line.identity ?? part.transactionID
            }
        }
        // A split principal leg can settle independently of the fee on its parent.
        if !lineIDs.isEmpty {
            let candidates = rows.filter { item in
                guard item.transferPeer == nil, !item.isPending, !invalid.contains(item.ledgerKey),
                      !broken.contains(item.ledgerKey) else { return false }
                if item.splitParentID == nil {
                    return overlay.edits[item.ledgerKey]?.category == nil &&
                        (overlay.evidence.overrides[item.ledgerKey]?.isMovement ?? true) && !broken.contains(item.ledgerKey)
                }
                let piece = TransactionKey(item)
                let purpose = lineIDs[piece].flatMap { overlay.evidence.overrides[TransactionKey(accountID: item.accountID, transactionID: $0)] }
                return purpose?.isMovement ?? SpendingCategory.isTransfer(item.category)
            }
            for match in TransferMatcher.matches(candidates, accounts: source.accounts, excluding: overlay.rejectedTransfers,
                                                 calendar: calendar) where match.isClear {
                guard let outgoing = positions[match.pair.outflow], let incoming = positions[match.pair.inflow],
                      rows[outgoing].splitParentID != nil || rows[incoming].splitParentID != nil,
                      !overlay.rejectedTransfers.contains(.init(outflow: rows[outgoing].ledgerKey, inflow: rows[incoming].ledgerKey)) else { continue }
                let purpose = EconomicKind.paired(from: accounts[match.pair.outflow.accountID]?.kind,
                                                  to: accounts[match.pair.inflow.accountID]?.kind)
                guard [match.pair.outflow, match.pair.inflow].allSatisfy({ key in
                    let id = lineIDs[key].map { TransactionKey(accountID: key.accountID, transactionID: $0) } ?? key
                    return (overlay.evidence.overrides[id] ?? purpose) == purpose
                }) else { continue }
                rows[outgoing].transferPeer = match.pair.inflow
                rows[incoming].transferPeer = match.pair.outflow
            }
        }
        var journal = [JournalEvent](), bySource = [TransactionKey: [Int]]()
        var consumed = Set<TransactionKey>()
        for index in rows.indices.sorted(by: { ledgerRowOrder(rows[$0], rows[$1]) }) {
            let row = rows[index], key = TransactionKey(row)
            guard !row.isPending, !consumed.contains(key), let account = accounts[row.accountID] else { continue }
            var indices = [index]
            if let peer = row.transferPeer, let other = positions[peer], rows[other].transferPeer == key {
                indices = row.amount < 0 ? [index, other] : [other, index]
            }
            let first = rows[indices[0]]
            let paired = indices.count == 2
            let kind: EconomicKind
            if paired {
                kind = .paired(from: accounts[first.accountID]?.kind, to: accounts[rows[indices[1]].accountID]?.kind)
            } else if lineIDs[key] == row.ledgerKey.transactionID + "#allocation-principal",
                      overlay.splits[row.ledgerKey] == nil {
                kind = .debtPrincipal
            } else if invalid.contains(row.ledgerKey) {
                kind = .unresolved
            } else if broken.contains(key) {
                if let corrected = overlay.evidence.overrides[key] { kind = corrected }
                else if overlay.edits[key]?.category != nil { kind = Self.classify(row, account: account.kind, edited: true) }
                else { kind = .unresolved }
            } else {
                let overrideKey = lineIDs[key].map { TransactionKey(accountID: key.accountID, transactionID: $0) } ?? key
                kind = overlay.evidence.overrides[overrideKey] ?? Self.classify(row, account: account.kind,
                    edited: overlay.edits[row.ledgerKey]?.category != nil || row.splitParentID != nil)
            }
            let sameDay = paired && calendar.isDate(first.date, inSameDayAs: rows[indices[1]].date)
            var postings = [Posting]()
            for position in indices {
                let item = rows[position], itemKey = TransactionKey(item)
                consumed.insert(itemKey)
                rows[position].economicKind = kind
                rows[position].category = overlay.category(item.category)
                if let original = labelSources[item.ledgerKey] { overlay.applyLabels(to: &rows[position], original: original) }
                func leg(_ role: Posting.Role, _ amount: Decimal) -> Posting {
                    Posting(role: role, source: item.ledgerKey, splitID: lineIDs[itemKey], date: item.date,
                            amount: amount, currency: account.currency.uppercased())
                }
                postings.append(leg(.account(item.accountID), item.amount))
                if !sameDay {
                    let role: Posting.Role = switch kind {
                    case .expense: .expense
                    case .income: .income
                    case .valuation: .valuation
                    case .unresolved: .unresolved
                    default: .clearing
                    }
                    postings.append(leg(role, -item.amount))
                }
                bySource[item.ledgerKey, default: []].append(journal.count)
            }
            let resolution: JournalEvent.Resolution = paired ? .paired :
                (kind.isMovement ? .missingPeer : (kind == .unresolved ? .unresolved : .observed))
            let eventID = lineIDs[TransactionKey(first)].map { TransactionKey(accountID: first.accountID, transactionID: $0) } ?? TransactionKey(first)
            let basis: JournalEvent.Basis
            if paired {
                let pair = TransferPair(outflow: TransactionKey(first), inflow: TransactionKey(rows[indices[1]]))
                basis = overlay.linkedTransfers.contains(pair) ? .confirmedPair : .automaticPair
            } else if broken.contains(key) { basis = .invalidLink }
            else if invalid.contains(row.ledgerKey) { basis = .invalidSplit }
            else if overlay.evidence.overrides[eventID] != nil { basis = .correction }
            else if row.splitParentID != nil { basis = overlay.splits[row.ledgerKey] == nil ? .statementAllocation : .split }
            else { basis = .classification }
            journal.append(JournalEvent(basis: basis, id: eventID, kind: kind, resolution: resolution,
                                        postings: postings, observed: indices.map { rows[$0] }, policyVersion: Self.policyVersion))
        }
        // Compare the original parent with the actual account postings, independently
        // of the projected rows that also supply the category and flow summaries.
        for row in source.transactions where !row.isPending {
            let key = TransactionKey(row)
            guard overlay.edits[key]?.isHidden != true else { continue }
            var amount = Decimal.zero, count = 0
            for index in bySource[key] ?? [] {
                for posting in journal[index].postings where posting.source == key && posting.role == .account(row.accountID) {
                    if posting.date == row.date {
                        amount += posting.amount
                        count += 1
                    }
                }
            }
            if count != (rules.splits[key]?.count ?? 1) || amount != row.amount {
                invalid.insert(key)
                issues.append(.init(.record, row.accountID, accounts[row.accountID]?.currency, date: row.date))
            }
        }
        view.snapshot.transactions = rows
        var verified = overlay.evidence
        let intervals = (overlay.evidence.intervals.isEmpty ? snapshot.statementIntervals ?? [] : overlay.evidence.intervals)
            .filter { accounts[$0.accountID] != nil && $0.firstDay.timeIntervalSinceReferenceDate.isFinite &&
                $0.lastDay.timeIntervalSinceReferenceDate.isFinite && $0.firstDay <= $0.lastDay }
        verified.intervals = intervals
        evidence = verified
        view.snapshot.statementIntervals = intervals.isEmpty ? nil : intervals
        presented = view
        events = journal
        sourceIndex = bySource
        invalidSources = invalid
        invalidPostings = invalid.isEmpty ? [] : snapshot.transactions.compactMap { row in
            let key = TransactionKey(row)
            return !row.isPending && invalid.contains(key) ? (key, row.date) : nil
        }
        inputIssues = issues
    }

    /// Returns the contribution for the specific visible split, not its siblings.
    public func event(for row: LedgerTransaction) -> JournalEvent? {
        let key = TransactionKey(row)
        return sourceIndex[row.ledgerKey]?.lazy.map { events[$0] }.first { event in
            event.observed.contains { TransactionKey($0) == key }
        }
    }

    // Only accept amounts explicitly labeled on the source row. Preserve the
    // original key and never derive interest or fees from a balance difference.
    private static func printedAllocation(_ row: LedgerTransaction) -> [SplitLine]? {
        guard row.amount < 0, row.merchant.localizedCaseInsensitiveContains("principal") else { return nil }
        let pattern = #/(?i)\b(principal|interest|fee)\s*[:=]\s*\$?([0-9]+(?:\.[0-9]{1,4})?)\b/#
        var lines = [SplitLine](), labels = Set<String>()
        for match in row.merchant.matches(of: pattern) {
            let label = match.1.lowercased()
            guard labels.insert(label).inserted,
                  let amount = Decimal(string: String(match.2), locale: Locale(identifier: "en_US_POSIX")), amount > 0 else { return nil }
            let category = label == "principal" ? "Transfer" : (label == "interest" ? "Interest Charges" : "Fees")
            var line = SplitLine(category: category, amount: -amount)
            line.identity = row.id + "#allocation-" + label
            lines.append(line)
        }
        guard labels.contains("principal"), SplitLine.isValid(lines, total: row.amount) else { return nil }
        return lines
    }

    private static func classify(_ row: LedgerTransaction, account: AccountKind, edited: Bool) -> EconomicKind {
        let category = SpendingCategory.key(row.category)
        if SpendingCategory.isSavingsTransfer(category) { return .savings }
        if !edited {
            let words = " " + MerchantText.normalized(row.merchant) + " "
            if !words.contains(" fee "), !words.contains(" interest "),
               [" transfer to savings ", " transfer from savings ", " transfer to hysa ", " transfer from hysa ",
                " transfer to sav ", " transfer from sav "].contains(where: words.contains) { return .savings }
            if words.contains(" interest charge ") || words.contains(" finance charge ") || words.contains(" service fee ") { return .expense }
            if words.contains(" loan proceeds ") || words.contains(" principal payment ") { return .debtPrincipal }
            if words.contains(" refund ") || words.contains(" reimbursement ") { return .expense }
            if words.contains(" credit card payment ") || words.contains(" card payment ") { return .cardPayment }
            if (LedgerHealth.isUncategorized(category) || SpendingCategory.isDeclaredIncome(category)),
               words.contains(" interest earned ") || words.contains(" payroll ") { return .income }
        }
        if SpendingCategory.isTransfer(category) {
            if account == .loan { return .debtPrincipal }
            return category.contains("payment") ? .cardPayment : .transfer
        }
        if category == "loan payment" || category == "mortgage" || category == "car payment" { return .unresolved }
        if category == "investments" { return .investment }
        if ["", "uncategorized", "unassigned"].contains(category) {
            if account == .credit && row.amount < 0 { return .expense }
            return .unresolved
        }
        return CashTotals.isIncome(row) ? .income : .expense
    }
}
