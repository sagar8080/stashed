import Foundation
import FinanceCore

// Assistants answer questions with tools that run on the Mac. Every reply a tool sends is built
// here, line by line, from the ledger: totals by month, rounded, with merchants, private
// category names and accounts replaced by ids. No merchant name, transaction date, exact
// amount, balance, account name or note is ever written into a reply. The exact figures stay
// in `AssistantSlots`, and code puts them back into the answer the person reads.

/// A figure referenced by the assistant, kept on the Mac with its exact value.
public struct AssistantFact: Equatable, Sendable {
    public enum Value: Equatable, Sendable {
        case money(Decimal)
        case count(Int)
        /// Percentage points, such as 38 for 38%.
        case percent(Decimal)
    }

    public let value: Value
    /// What the figure is, with real names and dates. Shown on the Mac only.
    public let label: String
}

/// The ids handed out in one conversation and what each stands for. Ids are numbered in the
/// order they were first sent, so they mean nothing outside the conversation.
public struct AssistantSlots: Equatable, Sendable {
    /// `[F1]` is `facts[0]`.
    public internal(set) var facts: [AssistantFact] = []
    /// `[M1]` is `merchants[0]`, as the person sees the name.
    public internal(set) var merchants: [String] = []
    /// `[C1]` is `categories[0]`: categories whose names could identify someone.
    public internal(set) var categories: [String] = []
    /// `[A1]` is `accounts[0]`.
    public internal(set) var accounts: [String] = []

    public init() {}
}

/// One reply sent to the model, exactly as it left. Logged before it is sent.
public struct AssistantStep: Codable, Equatable, Sendable {
    /// What was looked up, in the person's words.
    public let title: String
    /// Exactly what was sent.
    public let sent: String

    public init(title: String, sent: String) {
        self.title = title
        self.sent = sent
    }
}

/// A tool's reply and the ids known once it was made.
public struct AssistantReply: Sendable {
    public let step: AssistantStep
    public let slots: AssistantSlots
    /// What the tool worked out, with exact figures and real names, for the person to read.
    /// Never sent: the model gets `step.sent`.
    public let table: AssistantTable?
    /// A change to show the person on a card, or the one thing to ask them first. Never sent.
    public var proposal: ProposalReading?
}

/// A tool's result as the person reads it. It stays on the Mac.
public struct AssistantTable: Codable, Equatable, Sendable {
    public enum Cell: Codable, Equatable, Sendable {
        case text(String)
        case money(Decimal)
        /// How much something moved, shown signed.
        case change(Decimal)
        case count(Int)
        /// Percentage points, such as 38 for 38%.
        case percent(Decimal)
    }

    /// What was worked out, such as "Spending by month, September to November 2026 (Dining)".
    public let title: String
    public let columns: [String]
    public let rows: [[Cell]]
    /// The row that adds up the others.
    public let total: [Cell]?
    /// The rows are consecutive months with the amount in the second column, so they can be drawn as bars.
    public let isMonthly: Bool
    /// True for money in, where a rise is the good direction; false for spending.
    public let risingIsGood: Bool

    public let context: Context?

    public init(title: String, columns: [String], rows: [[Cell]], total: [Cell]? = nil, isMonthly: Bool = false, risingIsGood: Bool = false, context: Context? = nil) {
        self.context = context
        self.title = title
        self.columns = columns
        self.rows = rows
        self.total = total
        self.isMonthly = isMonthly
        self.risingIsGood = risingIsGood
    }
}

public enum AssistantMeasure: String, Codable, CaseIterable, Sendable { case spending, income }
public enum AssistantBreakdown: String, Codable, CaseIterable, Sendable { case none, category, merchant, month, account }

/// What a tool was asked for. Every field comes from the model, so each is checked.
public struct AssistantFilter: Equatable, Sendable {
    public var measure: AssistantMeasure
    /// Months as yyyy-MM. Empty means the current month.
    public var from: String
    public var to: String
    /// Category names or ids such as "C2".
    public var categories: [String]
    public var excludedCategories: [String]
    /// Merchant ids such as "M3".
    public var merchants: [String]
    /// Account ids such as "A1".
    public var accounts: [String]

    public init(measure: AssistantMeasure = .spending, from: String = "", to: String = "", categories: [String] = [],
                excludedCategories: [String] = [], merchants: [String] = [], accounts: [String] = []) {
        self.measure = measure
        self.from = from
        self.to = to
        self.categories = categories
        self.excludedCategories = excludedCategories
        self.merchants = merchants
        self.accounts = accounts
    }
}

/// The ledger as the tools read it, in one currency. Lives for one conversation.
public actor AssistantBook {
    public struct Account: Sendable {
        public let id: String
        public let name: String
        /// Such as "credit card". Sent beside the account's id.
        public let kind: String

        public init(id: String, name: String, kind: String) {
            self.id = id
            self.name = name
            self.kind = kind
        }
    }

    let currency: String
    let today: Date
    let calendar: Calendar
    /// Posted rows in this currency's accounts, without transfers, as Overview counts them.
    let rows: [LedgerTransaction]
    private let posted: [LedgerTransaction]
    private let hidden: [LedgerTransaction]
    private let invalidAccounts: Set<String>
    private let coverage: LedgerSnapshot
    let accounts: [Account]
    let recurring: [RecurringPayment]
    /// The person's category names as they wrote them, by `SpendingCategory.key`.
    let categoryNames: [String: String]
    private(set) var slots = AssistantSlots()
    private var merchantIDs: [String: Int] = [:]
    private var categoryIDs: [String: Int] = [:]
    /// The latest question, folded, so a merchant search can only use words the person typed.
    private var question = ""
    /// The question with its amounts as written, for checking a proposed change.
    private var wording = ""
    private var proposed = false
    /// What a proposed change may name. Nil when this book can only answer.
    private let proposals: ProposalBook?

    /// The longest range one request may cover.
    static let maximumMonths = 60
    /// Rows a breakdown sends before the rest are added up as "everything else".
    static let maximumRows = 12

    public init(snapshot: LedgerSnapshot, currency: String, accounts: [Account], categories: [String],
                recurring: [RecurringPayment], today: Date, calendar: Calendar = .current,
                hidden: [LedgerTransaction] = [], invalidSources: Set<TransactionKey> = [], proposals: ProposalBook? = nil) {
        self.proposals = proposals
        self.currency = CurrencyPrecision.isValid(currency) ? currency.uppercased() : "unknown"
        self.today = today
        self.calendar = calendar
        // Production passes the presented journal, including corrections and split
        // identities. Raw snapshots need the same classification as Overview.
        let projected = snapshot.transactions.contains { $0.economicKind != nil || $0.splitParentID != nil }
        let journal = projected ? nil : EconomicLedger(snapshot: snapshot, calendar: calendar)
        let source = journal?.presented.snapshot ?? snapshot
        let actual = Dictionary(grouping: source.accounts, by: \.id)
        var seen = Set<String>()
        let selected = accounts.compactMap { item -> Account? in
            guard let group = actual[item.id], group.count == 1, let account = group.first,
                  CurrencyPrecision.isValid(account.currency), account.currency.uppercased() == currency.uppercased(),
                  seen.insert(item.id).inserted else { return nil }
            let kind = account.kind == .credit ? "credit card" : account.kind.rawValue
            return Account(id: item.id, name: item.name, kind: kind)
        }
        let ids = Set(selected.map(\.id))
        self.accounts = selected
        let excluded = Set(hidden.map(\.ledgerKey))
        self.hidden = hidden.filter { ids.contains($0.accountID) && !$0.isPending && $0.date <= today }
        let visible = source.transactions.filter {
            ids.contains($0.accountID) && !$0.isPending && $0.date <= today && !excluded.contains($0.ledgerKey)
        }
        var invalid = Set(invalidSources.union(journal?.invalidSources ?? []).map(\.accountID))
        var known = Set<TransactionKey>()
        for row in visible where !known.insert(TransactionKey(row)).inserted ||
            !CurrencyPrecision.isExact(row.amount, currency: currency) || !row.date.timeIntervalSinceReferenceDate.isFinite {
            invalid.insert(row.accountID)
        }
        self.invalidAccounts = invalid
        var evidence = LedgerSnapshot(accounts: source.accounts.filter { ids.contains($0.id) })
        evidence.statementIntervals = source.statementIntervals
        evidence.balances = source.balances.filter { ids.contains($0.accountID) }
        self.coverage = evidence
        self.posted = visible
        rows = visible.filter(\.contributesToEarningsOrSpending)
        let charges = Dictionary(grouping: recurring.isEmpty ? [] : rows.filter { $0.amount < 0 }, by: \.accountID)
        self.recurring = recurring.filter { payment in
            guard ids.contains(payment.accountID), !invalid.contains(payment.accountID),
                  payment.currency.uppercased() == currency.uppercased(), payment.amount > 0,
                  payment.lastDate <= today, payment.nextDate.timeIntervalSinceReferenceDate.isFinite,
                  !SpendingCategory.isTransfer(payment.category), CurrencyPrecision.isExact(payment.amount, currency: currency)
            else { return false }
            // A schedule cached before an edit, a mask or a hidden charge
            // cannot introduce a merchant that is absent from the current book.
            return charges[payment.accountID]?.contains { row in
                row.amount == -payment.amount && row.merchant == payment.merchant &&
                    calendar.isDate(row.date, inSameDayAs: payment.lastDate) && row.merchantMatchKey == payment.merchantKey
            } == true
        }
        var names: [String: String] = [:]
        for name in categories + rows.map(CashTotals.expenseName) {
            let key = SpendingCategory.key(name)
            if !key.isEmpty, names[key] == nil, !SpendingCategory.isTransfer(name) { names[key] = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        categoryNames = names
        var slots = AssistantSlots()
        slots.accounts = selected.map(\.name)
        var categoryIDs: [String: Int] = [:]
        for key in names.keys.sorted() where Self.isPrivate(names[key]!) {
            slots.categories.append(names[key]!)
            categoryIDs[key] = slots.categories.count
        }
        self.slots = slots
        self.categoryIDs = categoryIDs
    }

    /// Only app-supplied labels can leave this process. A neutral-looking custom
    /// category can still identify a person, place or employer.
    private static let catalog = Dictionary(uniqueKeysWithValues:
        CategoryCatalog.groups.flatMap(\.categories).map { (SpendingCategory.key($0), $0) })

    static func isPrivate(_ name: String) -> Bool {
        catalog[SpendingCategory.key(name)] == nil
    }

    // MARK: What the model is told first

    /// The opening message: today's date, the currency, category names, accounts by kind and
    /// the months with data, then the question.
    public func opening(question: String) -> String { overview() + "\n\n" + followUp(question: question) }

    /// The same context without a question, for an app that connects to Stashed.
    public func overview() -> String {
        let months = rows.map(\.date)
        let range = months.min().flatMap { first in months.max().map { "\(month(first)) to \(month($0))" } } ?? "none"
        let categories = categoryNames.keys.sorted().map(categoryLabel)
        let accountLines = accounts.enumerated().map { "A\($0.offset + 1) (\($0.element.kind))" }
        return """
        Today: \(day(today)). Amounts are in \(currency).
        Categories: \(categories.isEmpty ? "none" : categories.joined(separator: "; "))
        Accounts: \(accountLines.isEmpty ? "none" : accountLines.joined(separator: "; "))
        Months with transactions: \(range)
        """
    }

    public func followUp(question: String) -> String {
        "Question: \"\(question.replacingOccurrences(of: "\"", with: "'"))\""
    }

    /// Replace complete private labels before the general question scrubber can
    /// remove just part of a name. Resolve overlaps against the original text,
    /// so "Main Checking" wins over "Checking" and IDs are never rewritten.
    public func maskPrivateLabels(in question: String) -> String {
        func compact(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        func partOfWord(_ char: Character) -> Bool { char.isLetter || char.isNumber || char == "_" }
        let source = compact(question)
        var candidates: [Range<String.Index>: [String]] = [:]
        func collect(_ names: [String], prefix: String) {
            for (offset, raw) in names.enumerated() {
                let name = compact(raw)
                guard !name.isEmpty else { continue }
                var cursor = source.startIndex
                while cursor < source.endIndex, let hit = source.range(of: name,
                    options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                    range: cursor..<source.endIndex, locale: Locale(identifier: "en_US_POSIX")) {
                    guard hit.upperBound > cursor else { break }
                    cursor = hit.upperBound
                    if hit.lowerBound > source.startIndex, partOfWord(source[source.index(before: hit.lowerBound)]) { continue }
                    if hit.upperBound < source.endIndex, partOfWord(source[hit.upperBound]) { continue }
                    candidates[hit, default: []].append(prefix + String(offset + 1))
                }
            }
        }
        collect(slots.categories, prefix: "C")
        collect(slots.accounts, prefix: "A")
        let sorted = candidates.keys.sorted {
            $0.lowerBound != $1.lowerBound ? $0.lowerBound < $1.lowerBound : $0.upperBound > $1.upperBound
        }
        var output = "", cursor = source.startIndex
        for hit in sorted where hit.lowerBound >= cursor {
            output += source[cursor..<hit.lowerBound]
            let names = candidates[hit] ?? []
            output += names.count == 1 ? names[0] : "an ambiguous private label"
            cursor = hit.upperBound
        }
        output += source[cursor...]
        return output
    }

    /// Remembers the question about to be sent, for the merchant search's check.
    public func setQuestion(_ text: String) {
        question = Self.fold(text)
        wording = text
        proposed = false
    }

    public func currentSlots() -> AssistantSlots { slots }

    public func factCount() -> Int { slots.facts.count }

    public func validates(_ raw: String, since factCount: Int) -> Bool {
        slots.validates(raw, since: factCount)
    }

    /// Remote tools must name the complete period. Do not swap dates or expand
    /// an invalid filter into a search of the entire workspace.
    public func accepts(_ filter: AssistantFilter) -> Bool {
        !filter.from.isEmpty && !filter.to.isEmpty && months(filter.from, filter.to).0 != nil &&
            filterProblem(filter) == nil
    }

    // MARK: Tools

    public func totals(_ filter: AssistantFilter, by breakdown: AssistantBreakdown) -> AssistantReply {
        let (range, problem) = months(filter.from, filter.to)
        guard let range else { return reply("Totals", problem ?? "That range of months can't be read.") }
        if let problem = filterProblem(filter) { return reply("Totals", problem) }
        let picked = select(filter, in: range)
        var lines = ["\(filter.measure == .spending ? "Spending" : "Money in"), \(rangeText(range))\(breakdown == .none ? "" : ", by \(breakdown.rawValue)") (\(currency), rounded)"]
        lines += partialNote(range)
        lines += picked.notes
        guard picked.missing.count < range.count else { return reply("Totals", lines.joined(separator: "\n")) }
        let total = value(of: picked.rows, filter.measure)
        let name = measureName(filter.measure)
        let size = Self.transactionCount(picked.rows)
        lines.append("Total: \(money(total, label: "\(name), \(rangeLabel(range))\(picked.scope)")), \(count(size, label: "Transactions, \(rangeLabel(range))\(picked.scope)"))")
        if filter.measure == .spending, total < 0 { lines.append("Refunds exceeded purchases in the selected activity.") }
        if breakdown == .category, size < picked.rows.count { lines.append("A split transaction may appear in several categories.") }
        let title = "\(name)\(breakdown == .none ? "" : " by \(breakdown.rawValue)"), \(rangeLabel(range))"
        var table = AssistantTable(title: title + picked.scope, columns: ["Period", name, "Transactions"],
                                   rows: [[.text(rangeLabel(range)), .money(total), .count(size)]], context: context(.total, filter, .none, range, picked, groups: [picked.rows]))
        if breakdown != .none {
            let observed = range.filter { !picked.missing.contains($0) }
            let groups = group(picked.rows, by: breakdown, range: observed, measure: filter.measure)
            for item in groups {
                lines.append("\(sentLabel(item, by: breakdown)): \(money(item.value, label: "\(item.label), \(rangeLabel(range))\(picked.scope)")), \(count(item.count, label: "Transactions, \(item.label), \(rangeLabel(range))\(picked.scope)"))")
            }
            if breakdown == .month, range.count > 1 {
                if picked.complete {
                    let average = CurrencyPrecision.rounded(total / Decimal(range.count), currency: currency)
                    lines.append("Average per month: \(money(average, label: "Average per month, \(rangeLabel(range))\(picked.scope)"))")
                } else {
                    lines.append("No monthly average. Full statement coverage is required for every month.")
                }
            }
            table = AssistantTable(title: title + picked.scope, columns: [Self.columnName(breakdown), name, "Transactions"],
                                   rows: groups.map { [.text($0.label), .money($0.value), .count($0.count)] },
                                   total: [.text("Total"), .money(total), .count(size)], isMonthly: breakdown == .month && picked.missing.isEmpty,
                                   risingIsGood: filter.measure == .income,
                                   context: context(breakdown == .month ? .trend : .composition, filter, breakdown, range, picked,
                                                    groups: groups.map(\.items)))
        }
        return reply(title, lines.joined(separator: "\n"), table: table)
    }

    public func compare(_ filter: AssistantFilter, first: (from: String, to: String), second: (from: String, to: String),
                        by breakdown: AssistantBreakdown) -> AssistantReply {
        let (a, aProblem) = months(first.from, first.to)
        let (b, bProblem) = months(second.from, second.to)
        guard let a, let b else { return reply("Comparison", aProblem ?? bProblem ?? "Those months can't be read.") }
        if let problem = filterProblem(filter) { return reply("Comparison", problem) }
        let rowsA = select(filter, in: a), rowsB = select(filter, in: b)
        let grouping = breakdown == .month ? AssistantBreakdown.none : breakdown
        var lines = ["\(filter.measure == .spending ? "Spending" : "Money in"), \(rangeText(a)) then \(rangeText(b))\(grouping == .none ? "" : ", by \(grouping.rawValue)") (\(currency), rounded)"]
        lines += partialNote(a) + partialNote(b) + rowsA.notes
        lines += rowsB.notes.filter { !rowsA.notes.contains($0) }
        guard rowsA.missing.isEmpty, rowsB.missing.isEmpty else {
            lines.append("A comparison needs evidence for both periods. No change calculated.")
            // Preserve the evidenced side without inventing a comparison or giving
            // a provider numeric facts for a question it cannot answer.
            var subtotal: AssistantTable?
            if grouping != .none, rowsA.missing.isEmpty || rowsB.missing.isEmpty {
                let available = rowsA.missing.isEmpty ? rowsA : rowsB
                let dates = rowsA.missing.isEmpty ? a : b
                let unknown = rowsA.missing.union(rowsB.missing).sorted().map(month).joined(separator: ", ")
                subtotal = .init(title: "\(measureName(filter.measure)), \(rangeLabel(dates))\(available.scope). Missing history for \(unknown)",
                    columns: ["Period", measureName(filter.measure), "Transactions"],
                    rows: [[.text(rangeLabel(dates)), .money(value(of: available.rows, filter.measure)), .count(Self.transactionCount(available.rows))]],
                    context: context(.total, filter, .none, dates, available, groups: [available.rows]))
            }
            return reply("Comparison", lines.joined(separator: "\n"), table: subtotal)
        }
        if a.count != b.count { lines.append("These periods have different lengths. Compare recorded totals only.") }
        let name = measureName(filter.measure)
        let scope = rowsA.complete && rowsB.complete ? rowsA.scope : rowsA.filterLabel + " · Recorded activity only"
        let totalA = value(of: rowsA.rows, filter.measure), totalB = value(of: rowsB.rows, filter.measure)
        lines.append("Total: " + change(totalA, totalB, label: "\(name)\(scope)", a: a, b: b))
        var tableRows: [[AssistantTable.Cell]] = []
        var left = [[LedgerTransaction]](), right = [[LedgerTransaction]]()
        if grouping != .none {
            let before = Dictionary(group(rowsA.rows, by: grouping, range: a, measure: filter.measure, limit: nil).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let after = Dictionary(group(rowsB.rows, by: grouping, range: b, measure: filter.measure, limit: nil).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let keys = Set(before.keys).union(after.keys).sorted { lhs, rhs in
                let l = abs((after[lhs]?.value ?? 0) - (before[lhs]?.value ?? 0)), r = abs((after[rhs]?.value ?? 0) - (before[rhs]?.value ?? 0))
                return l == r ? lhs < rhs : l > r
            }
            for key in keys.prefix(Self.maximumRows) {
                left.append(before[key]?.items ?? [])
                right.append(after[key]?.items ?? [])
                let item = after[key] ?? before[key]!
                let first = before[key]?.value ?? 0, second = after[key]?.value ?? 0
                lines.append("\(sentLabel(item, by: grouping)): " + change(first, second, label: item.label + scope, a: a, b: b))
                tableRows.append([.text(item.label), .money(first), .money(second), .change(second - first)])
            }
            if keys.count > Self.maximumRows {
                let omitted = keys.dropFirst(Self.maximumRows)
                left.append(omitted.flatMap { before[$0]?.items ?? [] })
                right.append(omitted.flatMap { after[$0]?.items ?? [] })
                let first = omitted.reduce(Decimal.zero) { $0 + (before[$1]?.value ?? 0) }
                let second = omitted.reduce(Decimal.zero) { $0 + (after[$1]?.value ?? 0) }
                lines.append("Everything else: " + change(first, second, label: "Everything else" + scope, a: a, b: b))
                tableRows.append([.text("Everything else"), .money(first), .money(second), .change(second - first)])
            }
        }
        let title = "\(name) compared, \(rangeLabel(a)) and \(rangeLabel(b))"
        let table = AssistantTable(title: title + scope,
                                   columns: [grouping == .none ? "" : Self.columnName(grouping), rangeLabel(a), rangeLabel(b), "Change"],
                                   rows: tableRows, total: [.text("Total"), .money(totalA), .money(totalB), .change(totalB - totalA)],
                                   risingIsGood: filter.measure == .income,
                                   context: context(.comparison, filter, grouping, b, rowsB, prior: a, earlier: rowsA,
                                                    groups: right, previous: left))
        return reply(title, lines.joined(separator: "\n"), table: table)
    }

    /// The search for an app the person connected, where the words are its whole question.
    public func findMerchants(named words: [String]) -> AssistantReply {
        setQuestion(words.joined(separator: " "))
        return findMerchants(words)
    }

    /// Merchants whose names contain words the person typed. The model can't search for a word
    /// that isn't in the question, so it can't probe for a merchant the person didn't name.
    public func findMerchants(_ words: [String]) -> AssistantReply {
        guard (1...12).contains(words.count), words.allSatisfy({ $0.utf8.count <= 128 }) else {
            return reply("Merchant search", "Use only a few words from the person's question.")
        }
        let folded = words.map(Self.fold).filter { $0.count >= 2 }
        let allowed = folded.filter { (" " + question + " ").contains(" " + $0 + " ") }
        let refused = Set(folded).subtracting(allowed)
        var lines: [String] = []
        if !refused.isEmpty { lines.append("Only words from the person's question can be searched for.") }
        var found: [String: [LedgerTransaction]] = [:]
        for row in rows {
            guard row.merchant != LedgerOverlay.privateLabel else { continue }
            let key = Self.merchantKey(row)
            let name = Self.fold(MerchantName.display(row.merchant))
            if allowed.contains(where: { name.contains($0) }) { found[key, default: []].append(row) }
        }
        if found.isEmpty { lines.append(allowed.isEmpty ? "Nothing was searched." : "No merchant matches.") }
        var tableRows: [[AssistantTable.Cell]] = []
        for (key, matches) in found.sorted(by: { ($0.value.count, $1.key) > ($1.value.count, $0.key) }).prefix(Self.maximumRows) {
            let category = Self.mostCommon(matches.map(CashTotals.expenseName))
            let dates = matches.map(\.date)
            let name = MerchantName.display(matches[0].merchant)
            let size = Self.transactionCount(matches)
            lines.append("\(merchant(key: key, row: matches[0])) (\(categoryLabel(category))): \(count(size, label: "Transactions, \(name)")), first \(month(dates.min()!)), latest \(month(dates.max()!))")
            tableRows.append([.text(name), .text(category), .count(size), .text(localDate(dates.min()!, .dateTime.month(.abbreviated).year())), .text(localDate(dates.max()!, .dateTime.month(.abbreviated).year()))])
        }
        return reply("Merchants matching your question", lines.joined(separator: "\n"),
                     table: tableRows.isEmpty ? nil : AssistantTable(title: "Merchants matching your question",
                                                                     columns: ["Merchant", "Category", "Transactions", "First", "Latest"], rows: tableRows))
    }

    /// Prepares a change for the person to approve. It saves nothing, and its reply says only whether a
    /// card is showing: no name, figure or reason from the ledger.
    public func propose(merchant: String = "", category: String = "", amount: String = "", name: String = "") -> AssistantReply {
        func refuse(_ why: String) -> AssistantReply { reply("A change", "No change was proposed. " + why) }
        guard let proposals else { return refuse("This conversation can only answer questions.") }
        guard !proposed else { return refuse("Only one change can be proposed for each request.") }
        var key: String?
        if !merchant.isEmpty {
            guard let index = Self.index(merchant, prefix: "M"), let match = merchantIDs.first(where: { $0.value == index })?.key else {
                return refuse("Use a merchant id such as M1 from find_merchants.")
            }
            key = match
        }
        var label: String?
        if !category.isEmpty {
            guard let match = resolveCategory(category), let known = categoryNames[match] else { return refuse("Use a category from the list.") }
            label = known
        }
        var value: Decimal?
        if !amount.isEmpty {
            if let index = Self.index(amount, prefix: "F") {
                guard index <= slots.facts.count, case .money(let exact) = slots.facts[index - 1].value, exact > 0 else { return refuse("That id isn't an amount.") }
                value = exact
            } else {
                // The person's own figure, never one the model worked out.
                let written = ProposalReader.amounts(in: wording, currency: currency), wanted = ProposalReader.amounts(in: amount, currency: currency)
                guard !written.wrongCurrency, !wanted.wrongCurrency, wanted.values.count == 1, written.values.contains(wanted.values[0]) else {
                    return refuse("Use an amount from the request or an id such as F1.")
                }
                value = wanted.values[0]
            }
        }
        let reading = ProposalReader(proposals).propose(merchant: key, category: label, amount: value, name: name, question: wording)
        guard reading != .none else { return refuse("The request doesn't ask for this change, or it doesn't fit the person's records.") }
        proposed = true
        var result: AssistantReply
        if case .change = reading { result = reply("A change to approve", "Stashed is showing the person a card for this change. Nothing changes unless they approve it.") }
        else { result = reply("A change to clear up", "Stashed is asking the person one question about this change. Nothing has changed.") }
        result.proposal = reading
        return result
    }

    public func largest(_ filter: AssistantFilter, limit: Int) -> AssistantReply {
        let (range, problem) = months(filter.from, filter.to)
        guard let range else { return reply("Largest", problem ?? "That range of months can't be read.") }
        if let problem = filterProblem(filter) { return reply("Largest", problem) }
        guard (1...10).contains(limit) else { return reply("Largest", "Choose a limit from 1 to 10.") }
        let picked = select(filter, in: range)
        let measured = picked.rows.filter { filter.measure == .spending ? $0.amount < 0 : $0.amount > 0 }
        let purchases = Dictionary(grouping: measured, by: \.ledgerKey).values.map { items in
            (items: items, amount: abs(value(of: items, filter.measure)))
        }
        let top = purchases.sorted { first, second in
            if first.amount != second.amount { return first.amount > second.amount }
            let a = first.items[0], b = second.items[0]
            if a.date != b.date { return a.date > b.date }
            return (a.accountID, a.id) < (b.accountID, b.id)
        }.prefix(limit)
        var lines = ["Largest \(filter.measure == .spending ? "purchases" : "payments in"), \(rangeText(range)) (\(currency), rounded; month only)"]
        lines += partialNote(range) + picked.notes
        guard picked.missing.count < range.count else { return reply("Largest", lines.joined(separator: "\n")) }
        if top.isEmpty { lines.append("None.") }
        var tableRows: [[AssistantTable.Cell]] = []
        for purchase in top {
            let row = purchase.items[0]
            let labels = Set(purchase.items.map(CashTotals.expenseName)).sorted()
            let name = MerchantName.display(row.merchant), date = localDate(row.date, .dateTime.month(.abbreviated).day().year())
            lines.append("\(month(row.date)): \(merchant(key: Self.merchantKey(row), row: row)) (\(labels.map(categoryLabel).joined(separator: ", "))), \(money(purchase.amount, label: "\(name), \(date)\(picked.scope)"))")
            tableRows.append([.text(date), .text(name), .text(labels.joined(separator: ", ")), .money(purchase.amount)])
        }
        let title = "Largest \(filter.measure == .spending ? "purchases" : "payments in"), \(rangeLabel(range))"
        return reply(title, lines.joined(separator: "\n"),
                     table: AssistantTable(title: title + picked.scope, columns: ["Date", "Merchant", "Category", "Amount"], rows: tableRows,
                                           context: context(.largest, filter, .none, range, picked, groups: top.map(\.items))))
    }

    // Internal only. No remote or generative tool exposes balance data.
    func reportedBalance() -> AssistantReply {
        let reports = LedgerAnalytics(snapshot: coverage, currency: currency, calendar: calendar).reportedAccounts(asOf: today)
        guard !reports.isEmpty, reports.count == accounts.count,
              reports.allSatisfy({ CurrencyPrecision.isExact($0.balance, currency: currency) }) else {
            return reply("Balances", "A current balance is missing.")
        }
        let rows: [[AssistantTable.Cell]] = reports.map { account in
            [.text(account.name), .money(account.balance), .text(localDate(account.asOf, .dateTime.month(.abbreviated).day().year()))]
        }
        let total = reports.reduce(Decimal.zero) { $0 + $1.balance }
        return reply("Reported balances", "", table: .init(title: "Latest reported net worth", columns: ["Account", "Balance", "Reported"],
                     rows: rows, total: [.text("Net worth"), .money(total), .text("")],
                     context: context(.balance, .init(), .account, lastDates: reports.map(\.asOf))))
    }

    public func recurringCharges() -> AssistantReply {
        var lines = ["Recurring charges Stashed found (\(currency), rounded)"]
        if recurring.isEmpty { lines.append("None.") }
        var tableRows: [[AssistantTable.Cell]] = []
        var dates = [Date]()
        for payment in recurring.sorted(by: { ($0.amount, $0.merchantKey) < ($1.amount, $1.merchantKey) }).prefix(20) {
            dates.append(payment.lastDate)
            let account = accounts.firstIndex { $0.id == payment.accountID }.map { "A\($0 + 1)" } ?? "an account"
            let key = MerchantName.key(payment.merchant)
            lines.append("\(merchant(key: key, display: payment.merchantName, row: nil)) (\(categoryLabel(payment.category))): \(payment.frequency.rawValue), \(money(abs(payment.amount), label: "\(payment.merchantName), \(payment.frequency.rawValue)")) on \(account), next \(month(payment.nextDate))")
            tableRows.append([.text(payment.merchantName), .text(payment.category), .text(payment.frequency.rawValue.capitalized),
                              .money(abs(payment.amount)), .text(localDate(payment.nextDate, .dateTime.month(.abbreviated).day().year()))])
        }
        return reply("Recurring charges", lines.joined(separator: "\n"),
                     table: AssistantTable(title: "Recurring charges", columns: ["Merchant", "Category", "How often", "Amount", "Next"], rows: tableRows,
                                           context: context(.recurring, lastDates: dates)))
    }

    // MARK: Selecting rows

    private func context(_ kind: AssistantTable.Context.Kind, _ filter: AssistantFilter = .init(),
                         _ grouping: AssistantBreakdown = .none, _ dates: [Date] = [], _ picked: Picked? = nil,
                         prior: [Date] = [], earlier: Picked? = nil,
                         groups: [[LedgerTransaction]] = [], previous: [[LedgerTransaction]] = [],
                         lastDates: [Date] = []) -> AssistantTable.Context {
        let allDates = Array(Set(prior + dates)).sorted()
        let ids = Set(filter.accounts.compactMap { Self.index($0, prefix: "A").map { accounts[$0 - 1].id } })
        let sources = accounts.filter { ids.isEmpty || ids.contains($0.id) }.map { account in
            var single = coverage
            single.accounts.removeAll { $0.id != account.id }
            let history = LedgerAnalytics(snapshot: single, currency: currency, calendar: calendar)
            let gaps = allDates.filter { start in
                guard let end = calendar.dateInterval(of: .month, for: start)?.end else { return true }
                return !history.hasStatementCoverage(from: start, through: min(today, end.addingTimeInterval(-1)))
            }
            return AssistantTable.Context.Source(account: account.name, missing: gaps.map(month))
        }
        func examples(_ items: [LedgerTransaction]) -> [AssistantTable.Context.Posting] {
            // Combine the selected splits of a single purchase. Never store raw descriptors or notes.
            let grouped = Dictionary(grouping: items, by: \.ledgerKey)
            return grouped.values.sorted {
                let a = $0[0], b = $1[0]
                if a.date != b.date { return a.date > b.date }
                return (a.accountID, a.id) < (b.accountID, b.id)
            }.prefix(3).map { parts in
                let row = parts[0]
                return .init(key: row.ledgerKey, date: row.date, label: MerchantName.display(row.merchant),
                             value: value(of: parts, filter.measure))
            }
        }
        return .init(kind: kind, measure: filter.measure, group: grouping, months: dates.map(month), prior: prior.map(month),
                     filters: picked?.filterLabel ?? "", complete: (picked?.complete ?? true) && (earlier?.complete ?? true),
                     covered: Set((picked?.full ?? []).map(month)), sources: sources,
                     evidence: groups.map(examples), previousEvidence: previous.map(examples), lastDates: lastDates,
                     exclusions: filter.excludedCategories.compactMap(resolveCategory).map { categoryNames[$0] ?? $0 },
                     unrestricted: filter.accounts.isEmpty && filter.merchants.isEmpty && filter.categories.isEmpty,
                     missing: (picked?.missing ?? []).sorted().map(month))
    }

    private struct Picked {
        var full = Set<Date>()
        let rows: [LedgerTransaction]
        let notes: [String]
        let filterLabel: String
        let missing: Set<Date>
        let complete: Bool
        var scope: String { filterLabel + (complete ? "" : " · Recorded activity only") }
    }

    private func filterProblem(_ filter: AssistantFilter) -> String? {
        guard CurrencyPrecision.isValid(currency), !accounts.isEmpty else { return "No supported accounts in this currency." }
        let inputs = [filter.categories, filter.excludedCategories, filter.merchants, filter.accounts]
        guard inputs.allSatisfy({ $0.count <= 128 && $0.allSatisfy { $0.utf8.count <= 128 } }) else {
            return "Too many filter values or an invalid label. Please narrow the question."
        }
        let included = filter.categories.compactMap(resolveCategory)
        let excluded = filter.excludedCategories.compactMap(resolveCategory)
        guard included.count == filter.categories.count, excluded.count == filter.excludedCategories.count else {
            return "There's no category matching one of those filters. Use only the listed names or category IDs."
        }
        guard Set(included).isDisjoint(with: excluded) else { return "A category cannot be both included and excluded." }
        for merchant in filter.merchants {
            guard let index = Self.index(merchant, prefix: "M"), merchantIDs.values.contains(index) else {
                return "Unknown merchant ID. Look up a merchant named in the question first."
            }
        }
        var ids = Set<String>()
        for account in filter.accounts {
            guard let index = Self.index(account, prefix: "A"), index <= accounts.count else {
                return "Unknown account ID. Use only accounts in this conversation."
            }
            ids.insert(accounts[index - 1].id)
        }
        if ids.isEmpty { ids = Set(accounts.map(\.id)) }
        if !ids.isDisjoint(with: invalidAccounts) {
            return "An account has invalid source amounts or conflicting records. Review the ledger before calculating totals."
        }
        return nil
    }

    /// Called only after the entire filter has been checked. No invalid term can
    /// disappear and accidentally widen a query.
    private func select(_ filter: AssistantFilter, in range: [Date]) -> Picked {
        guard let start = range.first, let last = range.last, let end = calendar.date(byAdding: .month, value: 1, to: last) else {
            return Picked(rows: [], notes: ["No usable dates."], filterLabel: "", missing: Set(range), complete: false)
        }
        var notes: [String] = [], labels: [String] = [], sent: [String] = []
        let categories = Set(filter.categories.compactMap(resolveCategory))
        let excluded = Set(filter.excludedCategories.compactMap(resolveCategory))
        for key in categories.sorted() {
            labels.append(categoryNames[key] ?? key)
            sent.append(categoryLabel(key))
        }
        var merchants = Set<String>()
        for token in filter.merchants {
            guard let index = Self.index(token, prefix: "M"), let key = merchantIDs.first(where: { $0.value == index })?.key,
                  merchants.insert(key).inserted else { continue }
            labels.append(slots.merchants[index - 1])
            sent.append("M\(index)")
        }
        var ids = Set<String>()
        for token in filter.accounts {
            guard let index = Self.index(token, prefix: "A"), ids.insert(accounts[index - 1].id).inserted else { continue }
            labels.append(accounts[index - 1].name)
            sent.append("A\(index)")
        }
        if ids.isEmpty { ids = Set(accounts.map(\.id)) }
        if !sent.isEmpty { notes.append("Only: \(sent.joined(separator: ", "))") }
        if !excluded.isEmpty {
            let ignored = excluded.sorted()
            labels.append("excluding " + ignored.map { categoryNames[$0] ?? $0 }.joined(separator: ", "))
            notes.append("Excluding: " + ignored.map(categoryLabel).joined(separator: ", "))
        }
        let label = labels.isEmpty ? "" : " (\(labels.joined(separator: ", ")))"
        let scoped = posted.filter { ids.contains($0.accountID) && $0.date >= start && $0.date < end }
        let activity = scoped.filter(\.contributesToEarningsOrSpending)
        let selected = activity.filter { row in
            let key = SpendingCategory.key(CashTotals.expenseName(row))
            return (categories.isEmpty || categories.contains(key)) && !excluded.contains(key) &&
                (merchants.isEmpty || merchants.contains(Self.merchantKey(row))) &&
                (CashTotals.isIncome(row) == (filter.measure == .income))
        }
        // An empty month requires statement evidence. A missing month cannot
        // silently become a zero, a denominator or a comparison baseline.
        let observed = Set(activity.compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
        var evidence = coverage
        evidence.accounts.removeAll { !ids.contains($0.id) }
        let analytics = LedgerAnalytics(snapshot: evidence, currency: currency, calendar: calendar)
        var missing = Set<Date>()
        var full = Set<Date>()
        var complete = true
        let obscured = hidden.filter { ids.contains($0.accountID) && $0.date >= start && $0.date < end }
        let unknown = scoped.filter { $0.economicKind == .unresolved }
        let affected = Set((obscured + unknown).compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
        for first in range {
            guard let monthEnd = calendar.dateInterval(of: .month, for: first)?.end else {
                missing.insert(first)
                complete = false
                continue
            }
            let close = Date(timeIntervalSinceReferenceDate: monthEnd.timeIntervalSinceReferenceDate.nextDown)
            let covered = !affected.contains(first) && analytics.hasStatementCoverage(from: first, through: min(today, close))
            if !covered && !observed.contains(first) { missing.insert(first) }
            if !covered || today < close { complete = false } else { full.insert(first) }
        }
        if !missing.isEmpty {
            notes.append("Unknown months: " + missing.sorted().map(month).joined(separator: ", ") + ". No verified activity. Do not assume zero.")
        }
        if !obscured.isEmpty { notes.append("Hidden postings are excluded.") }
        if !unknown.isEmpty { notes.append("Unresolved postings are excluded.") }
        if !complete { notes.append("Recorded activity only. Coverage is incomplete. Say so in your answer.") }
        return Picked(full: full, rows: selected, notes: notes, filterLabel: label, missing: missing, complete: complete)
    }

    private static func transactionCount(_ rows: [LedgerTransaction]) -> Int {
        Set(rows.map(\.ledgerKey)).count
    }

    // Masked merchants stay a single anonymous line. Their private identity is
    // used only in the local ledger, never to distinguish model-visible groups.
    private static func merchantKey(_ row: LedgerTransaction) -> String {
        MerchantName.key(row.merchant)
    }

    /// Net spending, as Overview shows it (refunds offset purchases), or money in.
    private func value(of rows: [LedgerTransaction], _ measure: AssistantMeasure) -> Decimal {
        measure == .spending ? rows.reduce(0) { $0 - $1.amount } : rows.reduce(0) { $0 + $1.amount }
    }

    private struct Group {
        let items: [LedgerTransaction]
        let key: String
        /// What the model reads, such as "M3 (Dining)" or "2026-10".
        let sent: String
        /// What the person reads.
        let label: String
        let value: Decimal
        let count: Int
    }

    private func group(_ rows: [LedgerTransaction], by breakdown: AssistantBreakdown, range: [Date], measure: AssistantMeasure,
                       limit: Int? = AssistantBook.maximumRows) -> [Group] {
        var buckets: [String: [LedgerTransaction]] = [:]
        for row in rows {
            let key: String = switch breakdown {
            case .category: SpendingCategory.key(CashTotals.expenseName(row))
            case .merchant: Self.merchantKey(row)
            case .month: month(row.date)
            case .account: row.accountID
            case .none: ""
            }
            buckets[key, default: []].append(row)
        }
        if breakdown == .month {
            return range.map { start in
                let key = month(start), items = buckets[key] ?? []
                return Group(items: items, key: key, sent: key, label: rangeLabel([start]), value: value(of: items, measure), count: Self.transactionCount(items))
            }
        }
        var groups: [Group] = buckets.map { makeGroup(key: $0.key, items: $0.value, by: breakdown, measure: measure) }
        groups.sort { (lhs: Group, rhs: Group) -> Bool in lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value }
        if let limit, groups.count > limit {
            let rest = groups[limit...]
            groups = Array(groups.prefix(limit))
            groups.append(Group(items: rest.flatMap(\.items), key: "", sent: "Everything else (\(rest.count) more)", label: "Everything else",
                                value: rest.reduce(0) { $0 + $1.value }, count: rest.reduce(0) { $0 + $1.count }))
        }
        return groups
    }

    private func sentLabel(_ item: Group, by breakdown: AssistantBreakdown) -> String {
        guard breakdown == .merchant, !item.key.isEmpty else { return item.sent }
        return "\(merchant(key: item.key, display: item.label, row: nil)) (\(item.sent))"
    }

    private func makeGroup(key: String, items: [LedgerTransaction], by breakdown: AssistantBreakdown, measure: AssistantMeasure) -> Group {
        let first = items[0]
        let total = value(of: items, measure)
        let size = Self.transactionCount(items)
        switch breakdown {
        case .category:
            let name = categoryNames[key] ?? CashTotals.expenseName(first)
            return Group(items: items, key: key, sent: categoryLabel(name), label: name, value: total, count: size)
        case .merchant:
            let category = categoryLabel(Self.mostCommon(items.map(CashTotals.expenseName)))
            return Group(items: items, key: key, sent: category, label: MerchantName.display(first.merchant), value: total, count: size)
        case .account:
            let index = accounts.firstIndex { $0.id == key } ?? 0
            return Group(items: items, key: key, sent: "A\(index + 1) (\(accounts[index].kind))", label: accounts[index].name, value: total, count: size)
        case .month, .none:
            return Group(items: items, key: key, sent: key, label: key, value: total, count: size)
        }
    }

    // MARK: Ids

    private func merchant(key: String, display: String? = nil, row: LedgerTransaction?) -> String {
        if let id = merchantIDs[key] { return "M\(id)" }
        slots.merchants.append(display ?? row.map { MerchantName.display($0.merchant) } ?? key)
        merchantIDs[key] = slots.merchants.count
        return "M\(slots.merchants.count)"
    }

    private func categoryLabel(_ name: String) -> String {
        let key = SpendingCategory.key(name)
        if let id = categoryIDs[key] { return "C\(id)" }
        if Self.isPrivate(name) {
            slots.categories.append(name)
            categoryIDs[key] = slots.categories.count
            return "C\(slots.categories.count)"
        }
        return Self.catalog[key] ?? "Uncategorized"
    }

    private func resolveCategory(_ text: String) -> String? {
        if let index = Self.index(text, prefix: "C") {
            return categoryIDs.first { $0.value == index }?.key
        }
        let key = SpendingCategory.key(text)
        guard categoryNames[key] != nil, categoryIDs[key] == nil else { return nil }
        return key
    }

    // MARK: Figures

    private func fact(_ value: AssistantFact.Value, label: String) -> String {
        slots.facts.append(AssistantFact(value: value, label: label))
        return "[F\(slots.facts.count)]"
    }

    private func money(_ amount: Decimal, label: String) -> String {
        "≈\(Self.estimate(amount)) \(fact(.money(amount), label: label))"
    }

    private func count(_ value: Int, label: String) -> String {
        "\(value) transaction\(value == 1 ? "" : "s") \(fact(.count(value), label: label))"
    }

    private func change(_ before: Decimal, _ after: Decimal, label: String, a: [Date], b: [Date]) -> String {
        let difference = after - before
        var text = "\(money(before, label: "\(label), \(rangeLabel(a))")) then \(money(after, label: "\(label), \(rangeLabel(b))"))"
        guard difference != 0 else { return text + ", no change" }
        let evidence = "\(difference > 0 ? "Increase" : "Decrease") in \(label), \(rangeLabel(a)) to \(rangeLabel(b))"
        text += ", \(difference > 0 ? "up" : "down") ≈\(Self.estimate(abs(difference))) \(fact(.money(abs(difference)), label: evidence))"
        if before > 0 {
            let percent = Self.whole(abs(difference) / before * 100)
            text += " (\(difference > 0 ? "+" : "-")\(percent)% \(fact(.percent(percent), label: evidence + " (rounded)")))"
        }
        return text
    }

    /// Rounding an already round amount reveals the original figure. Give a
    /// range instead, and keep the exact number only in the local fact.
    private static func estimate(_ amount: Decimal) -> String {
        let rounded = approximate(amount)
        guard amount != 0 else { return rounded }
        let sign = amount < 0 ? "-" : ""
        if abs(amount) < 1 { return sign + "<1" }
        guard rounded == NSDecimalNumber(decimal: amount).stringValue else { return rounded }
        if abs(amount) < 10 { return sign + "<10" }
        var step = Decimal(1)
        while step * 100 <= abs(amount) { step *= 10 }
        let lower = NSDecimalNumber(decimal: amount - step).stringValue
        let upper = NSDecimalNumber(decimal: amount + step).stringValue
        return lower + "…" + upper
    }

    /// Rounded to two significant figures at most without a binary float or an Int limit.
    static func approximate(_ amount: Decimal) -> String {
        guard !amount.isNaN else { return "unavailable" }
        var scale = 0, size = abs(amount)
        while size >= 100 {
            size /= 10
            scale -= 1
        }
        var value = amount, rounded = Decimal.zero
        NSDecimalRound(&rounded, &value, scale, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    static func whole(_ value: Decimal) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, 0, .plain)
        return result
    }

    // MARK: Months

    /// The months in a range, first to last, or why it can't be used.
    private func months(_ from: String, _ to: String) -> ([Date]?, String?) {
        guard let current = calendar.dateInterval(of: .month, for: today)?.start else { return (nil, "No reporting date.") }
        let first = from.isEmpty ? (to.isEmpty ? current : parseMonth(to)) : parseMonth(from)
        let last = to.isEmpty ? first : parseMonth(to)
        guard let first, let last else { return (nil, "Months must be written as yyyy-MM.") }
        guard first <= last else { return (nil, "The first month must be at or before the last month.") }
        guard last <= current else { return (nil, "Those months haven't happened yet.") }
        var range: [Date] = []
        var cursor = first
        while cursor <= last {
            guard range.count < Self.maximumMonths else { return (nil, "A question can cover at most 60 months.") }
            range.append(cursor)
            guard let next = calendar.date(byAdding: .month, value: 1, to: cursor),
                  let start = calendar.dateInterval(of: .month, for: next)?.start, start > cursor else {
                return (nil, "Those months can't be read.")
            }
            cursor = start
        }
        return (range, nil)
    }

    private func parseMonth(_ text: String) -> Date? {
        guard text.utf8.count == 7, text.wholeMatch(of: /[0-9]{4}-[0-9]{2}/) != nil,
              let year = Int(text.prefix(4)), let month = Int(text.suffix(2)),
              (1900...2200).contains(year), (1...12).contains(month),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: 1)) else { return nil }
        return calendar.dateInterval(of: .month, for: date)?.start
    }

    private func partialNote(_ range: [Date]) -> [String] {
        guard let last = range.last, calendar.isDate(last, equalTo: today, toGranularity: .month),
              let days = calendar.range(of: .day, in: .month, for: today) else { return [] }
        return ["\(month(today)) is in progress: day \(calendar.component(.day, from: today)) of \(days.count)."]
    }

    private func month(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year!, parts.month!)
    }

    private func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func rangeText(_ range: [Date]) -> String {
        range.count == 1 ? month(range[0]) : "\(month(range[0])) to \(month(range[range.count - 1]))"
    }

    /// The range as the person reads it, such as "October to November 2026".
    private func rangeLabel(_ range: [Date]) -> String {
        guard let first = range.first, let last = range.last else { return "" }
        if range.count == 1 { return localDate(first, .dateTime.month(.wide).year()) }
        let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
        return "\(localDate(first, sameYear ? .dateTime.month(.wide) : .dateTime.month(.wide).year())) to \(localDate(last, .dateTime.month(.wide).year()))"
    }

    private func measureName(_ measure: AssistantMeasure) -> String { measure == .spending ? "Spending" : "Money in" }

    private func reply(_ title: String, _ sent: String, table: AssistantTable? = nil) -> AssistantReply {
        AssistantReply(step: AssistantStep(title: title, sent: sent), slots: slots, table: table)
    }

    static func columnName(_ breakdown: AssistantBreakdown) -> String {
        switch breakdown {
        case .category: "Category"
        case .merchant: "Merchant"
        case .month: "Month"
        case .account: "Account"
        case .none: ""
        }
    }

    private func localDate(_ date: Date, _ style: Date.FormatStyle) -> String {
        var local = style
        local.calendar = calendar
        local.timeZone = calendar.timeZone
        return date.formatted(local)
    }

    // MARK: Helpers

    static func index(_ id: String, prefix: Character) -> Int? {
        var text = id
        if text.first == "[", text.last == "]" { text = String(text.dropFirst().dropLast()) }
        guard text.first?.uppercased() == String(prefix) else { return nil }
        text.removeFirst()
        guard let value = Int(text), value > 0, text == String(value) else { return nil }
        return value
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .map { $0.isLetter || $0.isNumber ? $0 : " " }.reduce(into: "") { $0.append($1) }
            .split(separator: " ").joined(separator: " ")
    }

    static func mostCommon(_ names: [String]) -> String {
        var counts: [String: Int] = [:]
        for name in names { counts[name, default: 0] += 1 }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
    }
}
