import Foundation
import FinanceCore

// Claude answers questions with tools that run on the Mac. Every reply a tool sends is built
// here, line by line, from the ledger: totals by month, rounded, with merchants, private
// category names and accounts replaced by ids. No merchant name, transaction date, exact
// amount, balance, account name or note is ever written into a reply. The exact figures stay
// in `AssistantSlots`, and code puts them back into the answer the person reads.

/// A figure Claude was given, kept on the Mac with its exact value.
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

    public init(title: String, columns: [String], rows: [[Cell]], total: [Cell]? = nil, isMonthly: Bool = false, risingIsGood: Bool = false) {
        self.title = title
        self.columns = columns
        self.rows = rows
        self.total = total
        self.isMonthly = isMonthly
        self.risingIsGood = risingIsGood
    }
}

public enum AssistantMeasure: String, CaseIterable, Sendable { case spending, income }
public enum AssistantBreakdown: String, CaseIterable, Sendable { case none, category, merchant, month, account }

/// What a tool was asked for. Every field comes from the model, so each is checked.
public struct AssistantFilter: Equatable, Sendable {
    public var measure: AssistantMeasure
    /// Months as yyyy-MM. Empty means the current month.
    public var from: String
    public var to: String
    /// Category names or ids such as "C2".
    public var categories: [String]
    /// Merchant ids such as "M3".
    public var merchants: [String]
    /// Account ids such as "A1".
    public var accounts: [String]

    public init(measure: AssistantMeasure = .spending, from: String = "", to: String = "", categories: [String] = [],
                merchants: [String] = [], accounts: [String] = []) {
        self.measure = measure
        self.from = from
        self.to = to
        self.categories = categories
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
    let accounts: [Account]
    let recurring: [RecurringPayment]
    /// The person's category names as they wrote them, by `SpendingCategory.key`.
    let categoryNames: [String: String]
    private(set) var slots = AssistantSlots()
    private var merchantIDs: [String: Int] = [:]
    private var categoryIDs: [String: Int] = [:]
    /// The latest question, folded, so a merchant search can only use words the person typed.
    private var question = ""

    /// The longest range one request may cover.
    static let maximumMonths = 60
    /// Rows a breakdown sends before the rest are added up as "everything else".
    static let maximumRows = 12

    public init(snapshot: LedgerSnapshot, currency: String, accounts: [Account], categories: [String],
                recurring: [RecurringPayment], today: Date, calendar: Calendar = .current) {
        self.currency = currency.uppercased()
        self.today = today
        self.calendar = calendar
        let ids = Set(accounts.map(\.id))
        self.accounts = accounts
        rows = snapshot.transactions.filter { ids.contains($0.accountID) && !$0.isPending && !SpendingCategory.isTransfer($0.category) }
        self.recurring = recurring.filter { ids.contains($0.accountID) }
        var names: [String: String] = [:]
        for name in categories + rows.map(CashTotals.expenseName) {
            let key = SpendingCategory.key(name)
            if !key.isEmpty, names[key] == nil, !SpendingCategory.isTransfer(name) { names[key] = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        categoryNames = names
        var slots = AssistantSlots()
        slots.accounts = accounts.map(\.name)
        var categoryIDs: [String: Int] = [:]
        for key in names.keys.sorted() where Self.isPrivate(names[key]!) {
            slots.categories.append(names[key]!)
            categoryIDs[key] = slots.categories.count
        }
        self.slots = slots
        self.categoryIDs = categoryIDs
    }

    /// A category name that could identify someone ("Gifts for Maya") or that reads like
    /// instructions goes as an id. Long names do too, since a category name is a label.
    static func isPrivate(_ name: String) -> Bool {
        name.count > 32 || PrivacyGate.readsLikeInstructions(name) || name.contains { $0.isNumber } ||
            (!PrivacyGate.isKnownBrand(MerchantName.key(name)) && PrivacyGate.containsPersonalName(name))
    }

    // MARK: What the model is told first

    /// The opening message: today's date, the currency, category names, accounts by kind and
    /// the months with data, then the question.
    public func opening(question: String) -> String {
        let months = rows.map(\.date)
        let range = months.min().flatMap { first in months.max().map { "\(month(first)) to \(month($0))" } } ?? "none"
        let categories = categoryNames.keys.sorted().map(categoryLabel)
        let accountLines = accounts.enumerated().map { "A\($0.offset + 1) (\($0.element.kind))" }
        return """
        Today: \(day(today)). Amounts are in \(currency).
        Categories: \(categories.isEmpty ? "none" : categories.joined(separator: "; "))
        Accounts: \(accountLines.isEmpty ? "none" : accountLines.joined(separator: "; "))
        Months with transactions: \(range)

        \(followUp(question: question))
        """
    }

    public func followUp(question: String) -> String {
        "Question: \"\(question.replacingOccurrences(of: "\"", with: "'"))\""
    }

    /// Remembers the question about to be sent, for the merchant search's check.
    public func setQuestion(_ text: String) {
        question = Self.fold(text)
    }

    public func currentSlots() -> AssistantSlots { slots }

    // MARK: Tools

    public func totals(_ filter: AssistantFilter, by breakdown: AssistantBreakdown) -> AssistantReply {
        let (range, problem) = months(filter.from, filter.to)
        guard let range else { return reply("Totals", problem ?? "That range of months can't be read.") }
        let picked = select(filter, in: range)
        var lines = ["\(filter.measure == .spending ? "Spending" : "Money in"), \(rangeText(range))\(breakdown == .none ? "" : ", by \(breakdown.rawValue)") (\(currency), rounded)"]
        lines += partialNote(range)
        lines += picked.notes
        let total = value(of: picked.rows, filter.measure)
        let name = measureName(filter.measure)
        lines.append("Total: \(money(total, label: "\(name), \(rangeLabel(range))\(picked.scope)")), \(count(picked.rows.count, label: "Transactions, \(rangeLabel(range))\(picked.scope)"))")
        let title = "\(name)\(breakdown == .none ? "" : " by \(breakdown.rawValue)"), \(rangeLabel(range))"
        var table = AssistantTable(title: title + picked.scope, columns: ["Period", name, "Transactions"],
                                   rows: [[.text(rangeLabel(range)), .money(total), .count(picked.rows.count)]])
        if breakdown != .none {
            let groups = group(picked.rows, by: breakdown, range: range, measure: filter.measure)
            for item in groups {
                lines.append("\(item.sent): \(money(item.value, label: "\(item.label), \(rangeLabel(range))")), \(count(item.count, label: "Transactions, \(item.label), \(rangeLabel(range))"))")
            }
            if breakdown == .month, range.count > 1 {
                lines.append("Average per month: \(money(total / Decimal(range.count), label: "Average per month, \(rangeLabel(range))\(picked.scope)"))")
            }
            table = AssistantTable(title: title + picked.scope, columns: [Self.columnName(breakdown), name, "Transactions"],
                                   rows: groups.map { [.text($0.label), .money($0.value), .count($0.count)] },
                                   total: [.text("Total"), .money(total), .count(picked.rows.count)], isMonthly: breakdown == .month,
                                   risingIsGood: filter.measure == .income)
        }
        return reply(title, lines.joined(separator: "\n"), table: table)
    }

    public func compare(_ filter: AssistantFilter, first: (from: String, to: String), second: (from: String, to: String),
                        by breakdown: AssistantBreakdown) -> AssistantReply {
        let (a, aProblem) = months(first.from, first.to)
        let (b, bProblem) = months(second.from, second.to)
        guard let a, let b else { return reply("Comparison", aProblem ?? bProblem ?? "Those months can't be read.") }
        let rowsA = select(filter, in: a), rowsB = select(filter, in: b)
        let grouping = breakdown == .month ? AssistantBreakdown.none : breakdown
        var lines = ["\(filter.measure == .spending ? "Spending" : "Money in"), \(rangeText(a)) then \(rangeText(b))\(grouping == .none ? "" : ", by \(grouping.rawValue)") (\(currency), rounded)"]
        lines += partialNote(a) + partialNote(b) + rowsA.notes
        let name = measureName(filter.measure)
        let totalA = value(of: rowsA.rows, filter.measure), totalB = value(of: rowsB.rows, filter.measure)
        lines.append("Total: " + change(totalA, totalB, label: "\(name)\(rowsA.scope)", a: a, b: b))
        var tableRows: [[AssistantTable.Cell]] = []
        if grouping != .none {
            let before = Dictionary(group(rowsA.rows, by: grouping, range: a, measure: filter.measure, limit: nil).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let after = Dictionary(group(rowsB.rows, by: grouping, range: b, measure: filter.measure, limit: nil).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
            let keys = Set(before.keys).union(after.keys).sorted { lhs, rhs in
                let l = abs((after[lhs]?.value ?? 0) - (before[lhs]?.value ?? 0)), r = abs((after[rhs]?.value ?? 0) - (before[rhs]?.value ?? 0))
                return l == r ? lhs < rhs : l > r
            }
            for key in keys.prefix(Self.maximumRows) {
                let item = after[key] ?? before[key]!
                let first = before[key]?.value ?? 0, second = after[key]?.value ?? 0
                lines.append("\(item.sent): " + change(first, second, label: item.label, a: a, b: b))
                tableRows.append([.text(item.label), .money(first), .money(second), .change(second - first)])
            }
            if keys.count > Self.maximumRows { lines.append("\(keys.count - Self.maximumRows) smaller changes not listed.") }
        }
        let title = "\(name) compared, \(rangeLabel(a)) and \(rangeLabel(b))"
        let table = AssistantTable(title: title + rowsA.scope,
                                   columns: [grouping == .none ? "" : Self.columnName(grouping), rangeLabel(a), rangeLabel(b), "Change"],
                                   rows: tableRows, total: [.text("Total"), .money(totalA), .money(totalB), .change(totalB - totalA)],
                                   risingIsGood: filter.measure == .income)
        return reply(title, lines.joined(separator: "\n"), table: table)
    }

    /// Merchants whose names contain words the person typed. The model can't search for a word
    /// that isn't in the question, so it can't probe for a merchant the person didn't name.
    public func findMerchants(_ words: [String]) -> AssistantReply {
        let folded = words.map(Self.fold).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 2 }
        let allowed = folded.filter { question.contains($0) }
        let refused = Set(folded).subtracting(allowed)
        var lines: [String] = []
        if !refused.isEmpty { lines.append("Only words from the person's question can be searched for.") }
        var found: [String: [LedgerTransaction]] = [:]
        for row in rows {
            let key = MerchantName.key(row.merchant)
            if allowed.contains(where: { key.contains($0) || Self.fold(row.merchant).contains($0) }) { found[key, default: []].append(row) }
        }
        if found.isEmpty { lines.append(allowed.isEmpty ? "Nothing was searched." : "No merchant matches.") }
        var tableRows: [[AssistantTable.Cell]] = []
        for (key, matches) in found.sorted(by: { ($0.value.count, $1.key) > ($1.value.count, $0.key) }).prefix(Self.maximumRows) {
            let category = Self.mostCommon(matches.map(CashTotals.expenseName))
            let dates = matches.map(\.date)
            let name = MerchantName.display(matches[0].merchant)
            lines.append("\(merchant(key: key, row: matches[0])) (\(categoryLabel(category))): \(count(matches.count, label: "Transactions, \(name)")), first \(month(dates.min()!)), latest \(month(dates.max()!))")
            tableRows.append([.text(name), .text(category), .count(matches.count), .text(Self.shortMonth(dates.min()!)), .text(Self.shortMonth(dates.max()!))])
        }
        return reply("Merchants matching your question", lines.joined(separator: "\n"),
                     table: tableRows.isEmpty ? nil : AssistantTable(title: "Merchants matching your question",
                                                                     columns: ["Merchant", "Category", "Transactions", "First", "Latest"], rows: tableRows))
    }

    public func largest(_ filter: AssistantFilter, limit: Int) -> AssistantReply {
        let (range, problem) = months(filter.from, filter.to)
        guard let range else { return reply("Largest", problem ?? "That range of months can't be read.") }
        let picked = select(filter, in: range)
        let measured = picked.rows.filter { filter.measure == .spending ? !CashTotals.isIncome($0) && $0.amount < 0 : CashTotals.isIncome($0) && $0.amount > 0 }
        let top = measured.sorted { (abs($0.amount), $0.date) > (abs($1.amount), $1.date) }.prefix(min(max(limit, 1), 10))
        var lines = ["Largest \(filter.measure == .spending ? "purchases" : "payments in"), \(rangeText(range)) (\(currency), rounded; month only)"]
        lines += picked.notes
        if top.isEmpty { lines.append("None.") }
        var tableRows: [[AssistantTable.Cell]] = []
        for row in top {
            let name = MerchantName.display(row.merchant), date = row.date.formatted(.dateTime.month(.abbreviated).day().year())
            lines.append("\(month(row.date)): \(merchant(key: MerchantName.key(row.merchant), row: row)) (\(categoryLabel(CashTotals.expenseName(row)))), \(money(abs(row.amount), label: "\(name), \(date)"))")
            tableRows.append([.text(date), .text(name), .text(CashTotals.expenseName(row)), .money(abs(row.amount))])
        }
        let title = "Largest \(filter.measure == .spending ? "purchases" : "payments in"), \(rangeLabel(range))"
        return reply(title, lines.joined(separator: "\n"),
                     table: AssistantTable(title: title + picked.scope, columns: ["Date", "Merchant", "Category", "Amount"], rows: tableRows))
    }

    public func recurringCharges() -> AssistantReply {
        var lines = ["Recurring charges Stashed found (\(currency), rounded)"]
        if recurring.isEmpty { lines.append("None.") }
        var tableRows: [[AssistantTable.Cell]] = []
        for payment in recurring.sorted(by: { ($0.amount, $0.merchantKey) < ($1.amount, $1.merchantKey) }).prefix(20) {
            let account = accounts.firstIndex { $0.id == payment.accountID }.map { "A\($0 + 1)" } ?? "an account"
            let row = rows.first { MerchantName.key($0.merchant) == payment.merchantKey }
            lines.append("\(merchant(key: payment.merchantKey, display: payment.merchantName, row: row)) (\(categoryLabel(payment.category))): \(payment.frequency.rawValue), \(money(abs(payment.amount), label: "\(payment.merchantName), \(payment.frequency.rawValue)")) on \(account), next \(month(payment.nextDate))")
            tableRows.append([.text(payment.merchantName), .text(payment.category), .text(payment.frequency.rawValue.capitalized),
                              .money(abs(payment.amount)), .text(payment.nextDate.formatted(.dateTime.month(.abbreviated).day().year()))])
        }
        return reply("Recurring charges", lines.joined(separator: "\n"),
                     table: AssistantTable(title: "Recurring charges", columns: ["Merchant", "Category", "How often", "Amount", "Next"], rows: tableRows))
    }

    // MARK: Selecting rows

    private struct Picked {
        var rows: [LedgerTransaction]
        /// Said back to the model when it asked for something that doesn't exist.
        var notes: [String]
        /// Appended to local labels, such as " (Dining)".
        var scope: String
        /// The filter as the model reads it, such as "Only: Dining, M3", so it can see what it asked for.
        var sentScope: [String]
    }

    private func select(_ filter: AssistantFilter, in range: [Date]) -> Picked {
        guard let start = range.first, let last = range.last, let end = calendar.date(byAdding: .month, value: 1, to: last) else {
            return Picked(rows: [], notes: [], scope: "", sentScope: [])
        }
        var notes: [String] = []
        var scope: [String] = []
        var sentScope: [String] = []
        let categories = Set(filter.categories.compactMap { name -> String? in
            guard let key = resolveCategory(name) else { notes.append("There's no category \(Self.quoted(name)), so it was left out."); return nil }
            scope.append(categoryNames[key] ?? name)
            sentScope.append(categoryLabel(categoryNames[key] ?? name))
            return key
        })
        let merchants = Set(filter.merchants.compactMap { id -> String? in
            guard let index = Self.index(id, prefix: "M"), index <= slots.merchants.count,
                  let key = merchantIDs.first(where: { $0.value == index })?.key else {
                notes.append("\(Self.quoted(id)) isn't a merchant id from this conversation, so it was left out.")
                return nil
            }
            scope.append(slots.merchants[index - 1])
            sentScope.append("M\(index)")
            return key
        })
        let accountIDs = Set(filter.accounts.compactMap { id -> String? in
            guard let index = Self.index(id, prefix: "A"), index <= accounts.count else {
                notes.append("\(Self.quoted(id)) isn't an account id, so it was left out.")
                return nil
            }
            scope.append(accounts[index - 1].name)
            sentScope.append("A\(index)")
            return accounts[index - 1].id
        })
        let picked = rows.filter { row in
            row.date >= start && row.date < end &&
                (categories.isEmpty || categories.contains(SpendingCategory.key(CashTotals.expenseName(row)))) &&
                (merchants.isEmpty || merchants.contains(MerchantName.key(row.merchant))) &&
                (accountIDs.isEmpty || accountIDs.contains(row.accountID)) &&
                (CashTotals.isIncome(row) == (filter.measure == .income))
        }
        if !sentScope.isEmpty { notes.append("Only: \(sentScope.joined(separator: ", "))") }
        return Picked(rows: picked, notes: notes, scope: scope.isEmpty ? "" : " (\(scope.joined(separator: ", ")))", sentScope: sentScope)
    }

    /// Net spending, as Overview shows it (refunds offset purchases), or money in.
    private func value(of rows: [LedgerTransaction], _ measure: AssistantMeasure) -> Decimal {
        measure == .spending ? rows.reduce(0) { $0 - $1.amount } : rows.reduce(0) { $0 + $1.amount }
    }

    private struct Group {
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
            case .merchant: MerchantName.key(row.merchant)
            case .month: month(row.date)
            case .account: row.accountID
            case .none: ""
            }
            buckets[key, default: []].append(row)
        }
        if breakdown == .month {
            return range.map { start in
                let key = month(start), items = buckets[key] ?? []
                return Group(key: key, sent: key, label: start.formatted(.dateTime.month(.wide).year()), value: value(of: items, measure), count: items.count)
            }
        }
        var groups: [Group] = buckets.map { makeGroup(key: $0.key, items: $0.value, by: breakdown, measure: measure) }
        groups.sort { (lhs: Group, rhs: Group) -> Bool in lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value }
        if let limit, groups.count > limit {
            let rest = groups[limit...]
            groups = Array(groups.prefix(limit))
            groups.append(Group(key: "", sent: "Everything else (\(rest.count) more)", label: "Everything else",
                                value: rest.reduce(0) { $0 + $1.value }, count: rest.reduce(0) { $0 + $1.count }))
        }
        return groups
    }

    private func makeGroup(key: String, items: [LedgerTransaction], by breakdown: AssistantBreakdown, measure: AssistantMeasure) -> Group {
        let first = items[0]
        let total = value(of: items, measure)
        switch breakdown {
        case .category:
            let name = categoryNames[key] ?? CashTotals.expenseName(first)
            return Group(key: key, sent: categoryLabel(name), label: name, value: total, count: items.count)
        case .merchant:
            let category = categoryLabel(Self.mostCommon(items.map(CashTotals.expenseName)))
            let id = merchant(key: key, row: first)
            return Group(key: key, sent: "\(id) (\(category))", label: MerchantName.display(first.merchant), value: total, count: items.count)
        case .account:
            let index = accounts.firstIndex { $0.id == key } ?? 0
            return Group(key: key, sent: "A\(index + 1) (\(accounts[index].kind))", label: accounts[index].name, value: total, count: items.count)
        case .month, .none:
            return Group(key: key, sent: key, label: key, value: total, count: items.count)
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
        return categoryNames[key] ?? name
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
        "≈\(Self.approximate(amount)) \(fact(.money(amount), label: label))"
    }

    private func count(_ value: Int, label: String) -> String {
        "\(value) transaction\(value == 1 ? "" : "s") \(fact(.count(value), label: label))"
    }

    private func change(_ before: Decimal, _ after: Decimal, label: String, a: [Date], b: [Date]) -> String {
        let difference = after - before
        var text = "\(money(before, label: "\(label), \(rangeLabel(a))")) then \(money(after, label: "\(label), \(rangeLabel(b))"))"
        guard difference != 0 else { return text + ", no change" }
        text += ", \(difference > 0 ? "up" : "down") ≈\(Self.approximate(abs(difference))) \(fact(.money(abs(difference)), label: "Change in \(label)"))"
        if before > 0 {
            let percent = Self.whole(abs(difference) / before * 100)
            text += " (\(difference > 0 ? "+" : "-")\(percent)% \(fact(.percent(percent), label: "Change in \(label)")))"
        }
        return text
    }

    /// Rounded to two significant figures at most, so an exact amount never leaves the Mac.
    static func approximate(_ amount: Decimal) -> String {
        let value = NSDecimalNumber(decimal: amount).doubleValue
        let size = abs(value)
        let step: Double = size < 100 ? 1 : size < 1_000 ? 10 : size < 10_000 ? 100 : pow(10, floor(log10(size)) - 1)
        let rounded = (value / step).rounded() * step
        return Int(rounded).formatted(.number.grouping(.never))
    }

    static func whole(_ value: Decimal) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, 0, .plain)
        return result
    }

    // MARK: Months

    /// The months in a range, first to last, or why it can't be used.
    private func months(_ from: String, _ to: String) -> ([Date]?, String?) {
        let current = calendar.dateInterval(of: .month, for: today)!.start
        let first = from.isEmpty ? (to.isEmpty ? current : parseMonth(to)) : parseMonth(from)
        let last = to.isEmpty ? first : parseMonth(to)
        guard var first, var last else { return (nil, "Months must be written as yyyy-MM.") }
        if first > last { swap(&first, &last) }
        if last > current { last = current }
        guard first <= last else { return (nil, "Those months haven't happened yet.") }
        var range: [Date] = []
        var cursor = first
        while cursor <= last, range.count < Self.maximumMonths {
            range.append(cursor)
            cursor = calendar.date(byAdding: .month, value: 1, to: cursor)!
        }
        return (range, nil)
    }

    private func parseMonth(_ text: String) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "-")
        guard parts.count >= 2, let year = Int(parts[0]), let month = Int(parts[1]), (1900...2200).contains(year), (1...12).contains(month) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: 1))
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
        if range.count == 1 { return first.formatted(.dateTime.month(.wide).year()) }
        let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
        return "\(first.formatted(sameYear ? .dateTime.month(.wide) : .dateTime.month(.wide).year())) to \(last.formatted(.dateTime.month(.wide).year()))"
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

    static func shortMonth(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).year()) }

    // MARK: Helpers

    static func index(_ id: String, prefix: Character) -> Int? {
        var text = id.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        guard text.first?.uppercased() == String(prefix) else { return nil }
        text.removeFirst()
        guard let value = Int(text), value > 0 else { return nil }
        return value
    }

    /// Text the model wrote, quoted back without anything that could carry instructions far.
    static func quoted(_ text: String) -> String {
        "“" + String(text.filter { $0.isLetter || $0.isNumber || $0 == " " }.prefix(24)) + "”"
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
