import Foundation
import FinanceCore

/// One change a person asked for in words. It holds names and amounts code has already checked,
/// and it changes nothing by itself: the app shows it on a card and applies it on Approve.
public enum ProposalChange: Codable, Equatable, Sendable {
    /// Once edits the transactions already recorded. `always` saves a rule, which also covers later ones
    /// and leaves alone what the person set by hand.
    case category(merchantKey: String, merchant: String, category: String, always: Bool)
    /// A monthly limit.
    case budget(category: String, limit: Decimal)
    /// `month` is the month the last contribution lands in, as yyyy-MM.
    case goal(name: String, target: Decimal, month: String)
}

/// One way to settle a request that could mean several things. Picking it opens its card.
public struct ProposalChoice: Codable, Equatable, Sendable {
    public let title: String
    public let change: ProposalChange

    public init(title: String, change: ProposalChange) {
        self.title = title
        self.change = change
    }
}

/// What a line of text asked for.
public enum ProposalReading: Equatable, Sendable {
    /// Not a change. The line is a question for the assistant.
    case none
    /// A change with one thing missing or unclear.
    case ask(String, [ProposalChoice])
    case change(ProposalChange)
}

/// What a change may name: the person's own categories, merchants, limits and goals. A merchant
/// the person made private is left out, so no reading can confirm or reveal it.
public struct ProposalBook: Sendable {
    public struct Merchant: Equatable, Sendable {
        /// `MerchantName.key`.
        public let key: String
        public let name: String
        public let count: Int
        /// False for a payer, whose rows are all money in.
        public let spends: Bool

        public init(key: String, name: String, count: Int, spends: Bool) {
            self.key = key
            self.name = name
            self.count = count
            self.spends = spends
        }
    }

    public struct Goal: Equatable, Sendable {
        public let name: String
        public let saved: Decimal

        public init(name: String, saved: Decimal) {
            self.name = name
            self.saved = saved
        }
    }

    public let categories: [String]
    /// Categories and their groups: a limit can cover a whole group, such as Food.
    public let limitNames: [String]
    public let merchants: [Merchant]
    /// Current monthly limits by `SpendingCategory.key`.
    public let limits: [String: Decimal]
    public let goals: [Goal]
    public let currency: String
    public let today: Date
    public let calendar: Calendar

    public init(categories: [String], groups: [String] = [], merchants: [Merchant] = [], limits: [String: Decimal] = [:],
                goals: [Goal] = [], currency: String, today: Date, calendar: Calendar = .current) {
        self.categories = categories.filter { !SpendingCategory.isTransfer($0) }
        var seen = Set<String>()
        limitNames = (self.categories + groups).filter { !SpendingCategory.isReserved($0) && seen.insert(SpendingCategory.key($0)).inserted }
        self.merchants = merchants
        self.limits = limits
        self.goals = goals
        self.currency = currency
        self.today = today
        self.calendar = calendar
    }
}

/// The parts of a request as a model on this Mac picked them out. Code checks every part against
/// the person's line and lists before anything is shown.
public struct ProposalWording: Equatable, Sendable {
    public enum Kind: String, Sendable { case category, budget, goal, none }

    public var kind: Kind
    public var merchant = ""
    public var category = ""
    public var amount = ""
    public var name = ""
    public var by = ""

    public init(kind: Kind, merchant: String = "", category: String = "", amount: String = "", name: String = "", by: String = "") {
        self.kind = kind
        self.merchant = merchant
        self.category = category
        self.amount = amount
        self.name = name
        self.by = by
    }
}

/// Reads wording the grammar can't. It sees the person's line and the category names, never the ledger.
public protocol ProposalWordingReader: Sendable {
    func read(_ text: String, categories: [String]) async throws -> ProposalWording
}

/// Reads a change out of one line the person typed. A strict grammar comes first: anything it can't
/// account for is asked about, never dropped. Text from the ledger is only ever compared with, so
/// nothing written in a merchant's name can start or alter a change.
public struct ProposalReader: Sendable {
    let book: ProposalBook

    public init(_ book: ProposalBook) { self.book = book }

    // MARK: Entry points

    public func read(_ line: String) -> ProposalReading {
        guard let text = Self.prepared(line) else { return .none }
        for path in [category(text), budget(text), goal(text)] where path != .none { return path }
        return .none
    }

    /// The grammar first, then the model for wording it can't place.
    public func read(_ line: String, with model: (any ProposalWordingReader)?) async throws -> ProposalReading {
        let reading = read(line)
        guard reading == .none, let model, Self.mayAskForChange(line) else { return reading }
        let wording: ProposalWording
        do { wording = try await model.read(line, categories: book.limitNames) }
        catch is CancellationError { throw CancellationError() }
        // Without the model the line is still a question the assistant can try.
        catch { return .none }
        try Task.checkCancellation()
        return read(wording, in: line)
    }

    /// Checks a model's reading by writing it as a plain request and reading that with the grammar.
    /// Every name, amount and date must be in the person's own line. Only a category may be a
    /// paraphrase, because it can only be one from the list and the card shows it.
    public func read(_ wording: ProposalWording, in line: String) -> ProposalReading {
        guard let text = Self.prepared(line), Self.mayAskForChange(line) else { return .none }
        let source = " " + Self.fold(text) + " "
        for part in [wording.merchant, wording.amount, wording.name, wording.by] where !part.isEmpty {
            guard !Self.fold(part).isEmpty, source.contains(" " + Self.fold(part) + " ") else { return .none }
        }
        // A condition the model left out must not turn into an unconditional change.
        var rest = source
        for part in [wording.merchant, wording.category, wording.name, wording.by] where !Self.fold(part).isEmpty {
            rest = rest.replacingOccurrences(of: " " + Self.fold(part) + " ", with: " ")
        }
        if let word = Self.condition(in: rest) { return Self.conditional(word) }
        if let question = Self.wrongPeriod(in: text, isGoal: wording.kind == .goal) { return question }
        let sentence: String
        switch wording.kind {
        case .category:
            guard !wording.merchant.isEmpty, !wording.category.isEmpty else { return .none }
            sentence = (Self.saysAlways(text) ? "always " : "") + "put \(wording.merchant) in \(wording.category)"
        case .budget:
            guard !wording.category.isEmpty else { return .none }
            sentence = "set \(wording.category) budget to \(wording.amount)"
        case .goal:
            guard !wording.name.isEmpty || !wording.amount.isEmpty else { return .none }
            sentence = "save \(wording.amount)" + (wording.name.isEmpty ? "" : " for \(wording.name)") + (wording.by.isEmpty ? "" : " by \(wording.by)")
        case .none: return .none
        }
        return read(sentence)
    }

    /// Goals with the same name, whatever the case and punctuation.
    public static func isSameName(_ a: String, _ b: String) -> Bool { fold(a) == fold(b) }

    /// Whether a line could be asking for a change at all. A cloud assistant can't propose one
    /// unless the person's own question passes this.
    public static func mayAskForChange(_ line: String) -> Bool {
        guard let text = prepared(line)?.lowercased(),
              text.range(of: #"^(?:what|why|how|when|which|who|where|is|are|was|were|did|do|does|show|compare|list|tell|has|have|am|if)\b"#,
                         options: .regularExpression) == nil else { return false }
        return text.range(of: #"\b(?:budget|limit|cap|goal|save|saving|categori\w+|category|file|always|rule|belongs?|should be|put|move|treat|count|spend)\b"#,
                          options: .regularExpression) != nil
    }

    /// Checks a change an assistant asked for. Its merchant and category were resolved from ids it was given. The
    /// amount is one the person typed or the exact figure behind a fact id, a goal's name is in the person's
    /// words, and its month and whether it lasts are read from those words by code.
    func propose(merchant: String?, category: String?, amount: Decimal?, name: String, question: String) -> ProposalReading {
        guard let text = Self.prepared(question), Self.mayAskForChange(question) else { return .none }
        if let word = Self.groups(#"\b(except|excluding|unless|only|but|not|don't|never|without)\b"#, in: text)?[1].lowercased() { return Self.conditional(word) }
        if let merchant {
            guard let category else { return .none }
            return check(.category(merchantKey: merchant, merchant: "", category: category, always: Self.saysAlways(text)))
        }
        guard let amount else { return .none }
        if let question = Self.wrongPeriod(in: text, isGoal: category == nil) { return question }
        if let category { return check(.budget(category: category, limit: amount)) }
        let wanted = Self.fold(name)
        guard !wanted.isEmpty, name.count <= 40, (" " + Self.fold(text) + " ").contains(" " + wanted + " ") else { return .none }
        let known = book.goals.first { Self.fold($0.name) == wanted }
        let title = known?.name ?? name.prefix(1).uppercased() + name.dropFirst()
        guard amount > (known?.saved ?? 0), CurrencyPrecision.isExact(amount, currency: book.currency) else { return .none }
        guard let month = Self.month(in: text, today: book.today, calendar: book.calendar).month else {
            return deadline(for: title, target: amount, saved: known?.saved ?? 0, from: book.calendar.dateInterval(of: .month, for: book.today)?.start ?? book.today)
        }
        return check(.goal(name: title, target: amount, month: month))
    }

    /// Whether a change still fits the person's merchants, categories and goals. Every path ends here,
    /// and so does a card that was made some time ago.
    public func check(_ change: ProposalChange) -> ProposalReading {
        switch change {
        case .category(let key, _, let name, let always):
            guard let merchant = book.merchants.first(where: { $0.key == key }), let category = category(named: name),
                  !(SpendingCategory.isDeclaredIncome(category) && merchant.spends) else { return .none }
            return .change(.category(merchantKey: key, merchant: merchant.name, category: category, always: always))
        case .budget(let name, let limit):
            guard let category = category(named: name, in: book.limitNames), limit > 0, CurrencyPrecision.isExact(limit, currency: book.currency) else { return .none }
            return .change(.budget(category: category, limit: limit))
        case .goal(let name, let target, let month):
            let saved = book.goals.first { Self.fold($0.name) == Self.fold(name) }?.saved ?? 0
            guard !Self.fold(name).isEmpty, target > saved, CurrencyPrecision.isExact(target, currency: book.currency),
                  Self.contributions(until: month, today: book.today, calendar: book.calendar) != nil else { return .none }
            return .change(change)
        }
    }

    // MARK: A merchant's category

    private static let always = #"(?:from now on|going forward|always|every time|in (?:the )?future|automatically)"#

    static func saysAlways(_ text: String) -> Bool {
        text.range(of: #"\b"# + always + #"\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func category(_ text: String) -> ProposalReading {
        var text = text, lasting = false
        if let match = Self.groups(#"^"# + Self.always + #",? (.+)$"#, in: text) { text = match[1]; lasting = true }
        if let match = Self.groups(#"^(.+?),? "# + Self.always + #"$"#, in: text) { text = match[1]; lasting = true }
        guard let command = Self.groups(#"^(put|move|file|categori[sz]e|recategori[sz]e|classify|treat|count|set|change|switch|assign) (.+)$"#, in: text) else { return .none }
        // These verbs also open ordinary questions ("change in dining"), so they never prompt about a merchant.
        let certain = !["count", "set", "change", "switch", "treat"].contains(command[1].lowercased())
        let body = command[2]
        var missing: (merchant: String, category: String)?
        // Read from the right, so "put Trip to Rome in Travel" splits at the last word that fits.
        for split in Self.splits(body).reversed() {
            let left = Self.merchantPhrase(split.left)
            guard !left.isEmpty else { continue }
            guard let category = category(named: split.right) else {
                if missing == nil, case .one(let merchant) = merchant(left) { missing = (merchant.name, split.right) }
                continue
            }
            func change(_ merchant: ProposalBook.Merchant) -> ProposalChange {
                .category(merchantKey: merchant.key, merchant: merchant.name, category: category, always: lasting)
            }
            func choices(_ merchants: [ProposalBook.Merchant]) -> [ProposalChoice] {
                merchants.prefix(4).map { .init(title: "\($0.name), \($0.count.formatted())", change: change($0)) }
            }
            if ["it", "this", "that", "them", "these", "those", "everything", "anything", "all"].contains(left.lowercased()) {
                return .ask("Which merchant should go in \(category)?", [])
            }
            switch merchant(left) {
            case .one(let found):
                if SpendingCategory.isDeclaredIncome(category), found.spends {
                    return .ask("\(category) holds money in. Which spending category fits \(found.name)?", [])
                }
                return .change(change(found))
            case .several(let found):
                return .ask("Which “\(left)” do you mean?", choices(found))
            case .nothing(let near):
                // "Blue Bottle from Dining": the person named only part of the merchant's transactions.
                if let part = Self.groups(#"^(.+) from (.+)$"#, in: left), self.category(named: part[2]) != nil,
                   case .one(let found) = merchant(Self.merchantPhrase(part[1])) {
                    return .ask("Move every \(found.name) transaction, not just those in \(part[2])?", choices([found]))
                }
                let several = left.replacingOccurrences(of: " and ", with: ",").split(separator: ",").compactMap { part -> ProposalBook.Merchant? in
                    if case .one(let found) = merchant(Self.merchantPhrase(String(part))) { return found }
                    return nil
                }
                if several.count > 1 { return .ask("One merchant at a time. Which first?", choices(several)) }
                if let word = Self.condition(in: left) { return Self.conditional(word) }
                guard certain || !near.isEmpty else { return .none }
                return .ask("No merchant here matches “\(left)”." + (near.isEmpty ? "" : " Did you mean one of these?"), choices(near))
            }
        }
        guard certain, let missing else { return .none }
        if let word = Self.condition(in: missing.category) { return Self.conditional(word) }
        let near = Self.near(missing.category, in: book.categories) { $0 }
        guard case .one(let merchant) = merchant(missing.merchant) else { return .none }
        return .ask("There’s no “\(missing.category)” category." + (near.isEmpty ? " Name another one." : " Did you mean one of these?"), near.prefix(4).map {
            .init(title: $0, change: .category(merchantKey: merchant.key, merchant: merchant.name, category: $0, always: lasting))
        })
    }

    private static func splits(_ body: String) -> [(left: String, right: String)] {
        guard let expression = try? NSRegularExpression(pattern: #" (?:in|into|to|under|as) "#, options: .caseInsensitive) else { return [] }
        var result: [(String, String)] = [], start = body.startIndex
        // Matches may share a space, so step one character at a time past each.
        while start < body.endIndex, let match = expression.firstMatch(in: body, range: NSRange(start..., in: body)),
              let range = Range(match.range, in: body) {
            result.append((String(body[..<range.lowerBound]), String(body[range.upperBound...])))
            start = body.index(after: range.lowerBound)
        }
        return result
    }

    private static func merchantPhrase(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespaces)
        for pattern in [#"^(?:the )?category (?:of|for) "#, #"^(?:(?:all|every|any|my|the|of) )+"#,
                        #"^(?:everything|anything|transactions?|purchases?|charges?|payments?) (?:from|at|by) "#,
                        #"(?:['’]s)? (?:category|transactions?|purchases?|charges?|payments?|expenses?|visits?)$"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private enum Match { case one(ProposalBook.Merchant), several([ProposalBook.Merchant]), nothing(near: [ProposalBook.Merchant]) }

    private func merchant(_ phrase: String) -> Match {
        let wanted = Self.fold(phrase)
        guard wanted.count >= 2 else { return .nothing(near: []) }
        let ranked = book.merchants.sorted { ($0.count, $1.name) > ($1.count, $0.name) }
        let exact = ranked.filter { Self.fold($0.name) == wanted || $0.key == wanted }
        if exact.count == 1 { return .one(exact[0]) }
        if exact.count > 1 { return .several(exact) }
        let partial = ranked.filter { (" " + Self.fold($0.name) + " ").contains(" " + wanted + " ") }
        if partial.count == 1 { return .one(partial[0]) }
        guard partial.isEmpty else { return .several(partial) }
        // "Blue Bottle Store" for a merchant shown as "Blue Bottle": worth asking, not assuming.
        let shorter = ranked.filter { Self.fold($0.name).count >= 4 && (wanted + " ").hasPrefix(Self.fold($0.name) + " ") }
        return .nothing(near: shorter.isEmpty ? Self.near(phrase, in: ranked) { $0.name } : shorter)
    }

    // MARK: Categories

    /// The person's category with this name, whatever its case, punctuation or plural.
    func category(named phrase: String, in names: [String]? = nil) -> String? {
        let text = phrase.replacingOccurrences(of: #"^(?:(?:my|the|a|an) )+|(?: category)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let wanted = Self.fold(text)
        guard !wanted.isEmpty else { return nil }
        let names = names ?? book.categories
        if let exact = names.first(where: { Self.fold($0) == wanted }) { return exact }
        func single(_ text: String) -> String { text.hasSuffix("s") ? String(text.dropLast()) : text }
        let loose = names.filter { single(Self.fold($0)) == single(wanted) }
        return loose.count == 1 ? loose[0] : nil
    }

    /// The names a line mentions, longest first, so "Gas & Electricity" isn't also read as "Gas".
    private func mentions(in text: String) -> (names: [String], rest: String) {
        var rest = " " + Self.fold(text) + " ", found: [String] = []
        for name in book.limitNames.sorted(by: { ($0.count, $1) > ($1.count, $0) }) {
            let words = " " + Self.fold(name) + " "
            guard words.count > 2, rest.contains(words) else { continue }
            rest = rest.replacingOccurrences(of: words, with: " ")
            found.append(name)
        }
        return (found, rest)
    }

    // MARK: A monthly limit

    private static let limitWords: Set<String> = [
        "set", "make", "change", "raise", "increase", "bump", "lower", "cut", "reduce", "decrease", "drop", "put", "create", "add", "start",
        "give", "new", "a", "an", "my", "the", "our", "for", "on", "of", "to", "at", "as", "by", "in", "from", "up", "down", "is", "be", "budget",
        "budgets", "limit", "limits", "cap", "spending", "spend", "category", "max", "maximum", "keep", "hold", "under", "below", "no",
        "more", "than", "allow", "me", "myself", "with", "most", "within", "and",
    ]

    private func budget(_ text: String) -> ProposalReading {
        guard let verb = Self.groups(#"^(set|make|change|raise|increase|bump|lower|cut|reduce|decrease|drop|put|create|add|start|give|budget|limit|cap|keep|hold|spend|allow)\b"#, in: text)?[1].lowercased() else { return .none }
        let hasNoun = text.range(of: #"\b(?:budget|limit|cap)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        let holds = ["keep", "hold", "spend"].contains(verb) &&
            text.range(of: #"\b(?:under|below|within|no more than|at most)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard hasNoun || holds else { return .none }
        let (amounts, wrongCurrency, bare) = amounts(in: text)
        let monthly = bare.replacingOccurrences(of: #"\b(?:(?:a|per|each|every) month|monthly)\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
        let (names, rest) = mentions(in: monthly)
        guard !names.isEmpty || !amounts.isEmpty else { return .none }
        func change(_ name: String, _ limit: Decimal) -> ProposalChange { .budget(category: name, limit: limit) }
        func a(_ limit: Decimal) -> String { Self.money(limit, book.currency) + " a month" }
        if let question = Self.wrongPeriod(in: text, isGoal: false) { return question }
        // "What I spent last month" and "my average" need a lookup, which the assistant has.
        if amounts.isEmpty, rest.range(of: #"\b(?:what|average|usual|same|typical|spent|last|half|double|twice)\b"#, options: .regularExpression) != nil { return .none }
        if let word = Self.condition(in: rest.replacingOccurrences(of: " no more than ", with: " ")) { return Self.conditional(word) }
        if wrongCurrency { return .ask("These limits are in \(book.currency). What should it be?", []) }
        // "from $300 to $400" names the old limit and the new one.
        var value = amounts.count == 1 ? amounts.first : nil
        if amounts.count == 2, text.range(of: #"\bfrom\b.*\bto\b"#, options: [.regularExpression, .caseInsensitive]) != nil { value = amounts[1] }
        guard names.count == 1, let name = names.first else {
            if names.isEmpty {
                return .ask("Which category is the limit for?", value.map { limit in
                    book.limitNames.filter { book.limits[SpendingCategory.key($0)] != nil }.prefix(4).map { .init(title: $0, change: change($0, limit)) }
                } ?? [])
            }
            return .ask("One category at a time. Which first?", value.map { limit in names.prefix(4).map { .init(title: $0, change: change($0, limit)) } } ?? [])
        }
        guard let value, !text.contains("%") else { return .ask("What should the monthly limit for \(name) be?", []) }
        guard Set(rest.split(separator: " ").map(String.init)).isSubset(of: Self.limitWords) else {
            return .ask("Say it as “Set my \(name) budget to \(Self.money(value, book.currency)).”", [.init(title: a(value), change: change(name, value))])
        }
        let up = ["raise", "increase", "bump"].contains(verb), down = ["lower", "cut", "reduce", "decrease", "drop"].contains(verb)
        let to = text.range(of: #"\b(?:to|at)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        if up || down, !to {
            guard let current = book.limits[SpendingCategory.key(name)] else { return .ask("\(name) has no limit yet. What should it be?", []) }
            let moved = up ? current + value : current - value
            guard moved > 0 else { return .ask("That would leave nothing for \(name). What should the limit be?", []) }
            if text.range(of: #"\bby\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return .change(change(name, moved)) }
            return .ask("What should the new limit for \(name) be?", [.init(title: a(moved), change: change(name, moved)), .init(title: a(value), change: change(name, value))])
        }
        return .change(change(name, value))
    }

    // MARK: A savings goal

    private func goal(_ text: String) -> ProposalReading {
        guard let verb = Self.groups(#"^(save|set aside|put aside|put away|start saving|begin saving|set|create|add|make|start|begin)\b"#, in: text)?[1].lowercased() else { return .none }
        let saves = verb.hasPrefix("save") || verb.hasSuffix("aside") || verb.hasSuffix("away") || verb.hasSuffix("saving")
        guard saves || text.range(of: #"\bgoal\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return .none }
        let (month, undated) = Self.month(in: text, today: book.today, calendar: book.calendar)
        let (amounts, wrongCurrency, bare) = amounts(in: undated)
        guard !amounts.isEmpty || wrongCurrency || bare.range(of: #"\b(?:for|towards?)\b|\bgoal\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return .none }
        let regular = bare.range(of: #"\b(?:a|per|each|every) (?:day|week|month|year)\b|\b(?:monthly|weekly|daily)\b"#, options: [.regularExpression, .caseInsensitive])
        var words = bare
        if let regular { words.removeSubrange(regular) }
        // Whatever date is left is one the grammar couldn't read, so it is asked about below.
        words = words.replacingOccurrences(of: #"\b(?:by|before|until|till|within)\b.*$"#, with: " ", options: [.regularExpression, .caseInsensitive])
        words = words.split(separator: " ").joined(separator: " ")
        var name = Self.groups(#"\b(?:for|towards?|called|named) (.+)$"#, in: words)?[1] ??
            Self.groups(#"\b(?:a|an|my|the|new) (.+?) goal\b"#, in: words)?[1] ?? ""
        for _ in 0..<2 {
            name = name.replacingOccurrences(of: #"^(?:(?:a|an|my|the|our|new|some) )+|^(?:savings?|new)$|(?: (?:savings )?goal)$|(?: (?:of|to|at|with|and))$"#,
                                             with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: .whitespaces)
        }
        guard name.count <= 40 else { return .ask("What should the goal be called?", []) }
        guard !name.isEmpty else { return amounts.isEmpty ? .none : .ask("What is the goal for?", []) }
        if let word = Self.condition(in: name) { return Self.conditional(word) }
        let known = book.goals.first { Self.fold($0.name) == Self.fold(name) }
        name = known?.name ?? name.prefix(1).uppercased() + name.dropFirst()
        if wrongCurrency { return .ask("Goals here are in \(book.currency). How much is \(name)?", []) }
        guard amounts.count == 1, let target = amounts.first, regular == nil else { return .ask("How much in total for \(name)?", []) }
        let saved = known?.saved ?? 0
        guard target > saved else { return .ask("You’ve already saved that for \(name). What’s the new total?", []) }
        guard let month else {
            let start = book.calendar.dateInterval(of: .month, for: book.today)?.start ?? book.today
            return deadline(for: name, target: target, saved: saved, from: start)
        }
        return .change(.goal(name: name, target: target, month: month))
    }

    private func deadline(for name: String, target: Decimal, saved: Decimal, from start: Date) -> ProposalReading {
        .ask("By when?", [6, 12, 24].compactMap { count in
            guard let date = book.calendar.date(byAdding: .month, value: count, to: start),
                  let monthly = SavingsGoal(name: name, target: target, saved: saved, monthlyContribution: 0)
                    .contribution(finishingIn: count, digits: CurrencyPrecision.digits(book.currency)) else { return nil }
            return .init(title: Self.title(date, book.calendar) + ", " + Self.money(monthly, book.currency) + " a month",
                         change: .goal(name: name, target: target, month: Self.code(date, book.calendar)))
        })
    }

    /// Months from now until a goal's month. Nil when it has passed.
    public static func contributions(until month: String, today: Date, calendar: Calendar) -> Int? {
        guard month.wholeMatch(of: /[0-9]{4}-[0-9]{2}/) != nil, let year = Int(month.prefix(4)), let number = Int(month.suffix(2)), (1...12).contains(number) else { return nil }
        let now = calendar.dateComponents([.year, .month], from: today)
        let count = (year - now.year!) * 12 + number - now.month!
        return (1...600).contains(count) ? count : nil
    }

    private static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// The month a line gives as its deadline, and the line without it. "By June" is the next June.
    static func month(in text: String, today: Date, calendar: Calendar) -> (month: String?, rest: String) {
        let names = monthNames.map { $0 == "may" || $0 == "june" || $0 == "july" ? $0 : $0 + "|" + $0.prefix($0 == "september" ? 4 : 3) + "|" + $0.prefix(3) }.joined(separator: "|")
        let start = calendar.dateInterval(of: .month, for: today)?.start ?? today
        func result(_ count: Int, _ range: Range<String.Index>) -> (String?, String) {
            guard (1...600).contains(count), let date = calendar.date(byAdding: .month, value: count, to: start) else { return (nil, text) }
            return (code(date, calendar), text.replacingCharacters(in: range, with: " "))
        }
        if let (match, range) = located(#"\b(by|before|until|till|in) (?:the )?(?:(?:end|start|beginning) of )?("# + names + #")\b(?:,? ([0-9]{4})\b)?(?! [0-9])"#, in: text),
           let index = monthNames.firstIndex(where: { $0.hasPrefix(match[2].lowercased().prefix(3)) }) {
            let now = calendar.dateComponents([.year, .month], from: today)
            var count = index + 1 - now.month!
            if let year = Int(match[3]) { count += (year - now.year!) * 12 } else if count <= 0 { count += 12 }
            if match[1].lowercased() == "before" { count -= 1 }
            return result(count, range)
        }
        let numbers = ["a", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
        if let (match, range) = located(#"\b(?:in|within|over) (?:the next )?([0-9]{1,3}|"# + numbers.joined(separator: "|") + #") (month|year)s?\b"#, in: text) {
            let count = Int(match[1]) ?? max(1, numbers.firstIndex(of: match[1].lowercased()) ?? 0)
            return result(match[2].lowercased() == "year" ? count * 12 : count, range)
        }
        return (nil, text)
    }

    // MARK: Amounts

    /// Every amount a line names, in order, and the line without them. A percentage, a malformed
    /// number or more precision than the currency has is left in the line, so it is asked about.
    func amounts(in text: String) -> (values: [Decimal], wrongCurrency: Bool, rest: String) {
        Self.amounts(in: text, currency: book.currency)
    }

    static func amounts(in text: String, currency: String) -> (values: [Decimal], wrongCurrency: Bool, rest: String) {
        let pattern = #"(?<![\p{L}\p{N}.,])([$€£¥₹])? ?([0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,12})(\.[0-9]{1,3})?( ?k)?( ?(?:dollars?|bucks|euros?|pounds?|yen|rupees?|[a-z]{3}(?= |$)))?(?![\p{L}\p{N}%]|[.,][0-9])"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return ([], false, text) }
        var values: [Decimal] = [], wrong = false, rest = text
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            func part(_ index: Int) -> String { Range(match.range(at: index), in: text).map { String(text[$0]) } ?? "" }
            let sign = part(1), unit = part(5).trimmingCharacters(in: .whitespaces).lowercased()
            // Three letters after a number are a currency only when they are one ("400 USD", not "400 for").
            let isCode = unit.count == 3 && unit != "yen" && CurrencyPrecision.isValid(unit.uppercased())
            guard let number = Decimal(string: part(2).replacingOccurrences(of: ",", with: "") + part(3), locale: Locale(identifier: "en_US_POSIX")) else { continue }
            let value = part(4).isEmpty ? number : number * 1000
            guard value > 0, value <= 1_000_000_000_000, CurrencyPrecision.isExact(value, currency: currency) else { continue }
            if !isMoney(sign: sign, unit: isCode || unit.count != 3 || unit == "yen" ? unit : "", in: currency) { wrong = true }
            var full = match.range
            if unit.count == 3, !isCode, unit != "yen" { full.length -= match.range(at: 5).length }
            guard let range = Range(full, in: rest) else { continue }
            rest.replaceSubrange(range, with: " ")
            values.insert(value, at: 0)
        }
        return (values, wrong, rest.split(separator: " ").joined(separator: " "))
    }

    private static func isMoney(sign: String, unit: String, in currency: String) -> Bool {
        let code = currency.uppercased()
        let signs: [String: Set<String>] = ["€": ["EUR"], "£": ["GBP"], "¥": ["JPY", "CNY"], "₹": ["INR"]]
        if let allowed = signs[sign], !allowed.contains(code) { return false }
        if sign == "$", ["EUR", "GBP", "JPY", "CNY", "INR", "CHF"].contains(code) { return false }
        switch unit {
        case "": return true
        case "dollar", "dollars", "bucks": return !["EUR", "GBP", "JPY", "CNY", "INR", "CHF"].contains(code)
        case "euro", "euros": return code == "EUR"
        case "pound", "pounds": return code == "GBP"
        case "yen": return code == "JPY"
        case "rupee", "rupees": return code == "INR"
        default: return unit.uppercased() == code
        }
    }

    /// An amount for another stretch of time than the card would save it for.
    private static func wrongPeriod(in text: String, isGoal: Bool) -> ProposalReading? {
        let units = isGoal ? "day|week|fortnight|month|quarter|year" : "day|week|fortnight|quarter|year"
        let words = #"daily|weekly|quarterly|yearly|annually|annual"# + (isGoal ? "|monthly" : "")
        guard text.range(of: #"\b(?:a|per|each|every) (?:"# + units + #")\b|\b(?:"# + words + #")\b|/ ?(?:day|week|wk|year|yr)\b"#,
                         options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return .ask(isGoal ? "How much in total?" : "Limits here run by the month. What should the monthly limit be?", [])
    }

    // MARK: Text

    /// One line without the courtesies around it. Nil when it can't be a request.
    static func prepared(_ line: String) -> String? {
        guard line.count <= 240, !line.contains(where: \.isNewline) else { return nil }
        var text = line.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: #"[“”"]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let lead = #"^(?:hey|hi|ok|okay|please|stashed|can you|could you|would you|will you|i want you to|i want to|i'd like to|i would like to|let's|help me|go ahead and|just)\b[ ,]*"#
        while let range = text.range(of: lead, options: [.regularExpression, .caseInsensitive]), !range.isEmpty { text.removeSubrange(range) }
        text = text.replacingOccurrences(of: #"(?:[ ,.!?]|\b(?:please|thanks|thank you|for me)\b)+$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return text.isEmpty ? nil : text
    }

    /// A word that limits a request in a way a card can't show.
    static func condition(in text: String) -> String? {
        groups(#"\b(except|excluding|unless|only|if|but|not|don't|don t|never|without|over|above|more than|less than|when|where|since|after|last|first)\b"#, in: text)?[1].lowercased()
    }

    static func conditional(_ word: String) -> ProposalReading {
        .ask("Changes here cover everything they name. Say it without “\(word)”.", [])
    }

    static func fold(_ text: String) -> String {
        AssistantBook.fold(text.replacingOccurrences(of: #"['’]"#, with: "", options: .regularExpression))
            .split(separator: " ").filter { $0 != "and" }.joined(separator: " ")
    }

    /// Names within a slip or two of what was typed, closest first.
    private static func near<Item>(_ phrase: String, in items: [Item], name: (Item) -> String) -> [Item] {
        let wanted = Array(fold(phrase))
        guard (4...40).contains(wanted.count) else { return [] }
        let limit = max(1, wanted.count / 5)
        return items.compactMap { item -> (Item, Int)? in
            let whole = Array(fold(name(item)))
            // Compare with as many leading words as were typed: "blue botle" is close to "blue bottle coffee".
            let words = String(wanted).split(separator: " ").count
            let start = Array(String(whole).split(separator: " ").prefix(words).joined(separator: " "))
            let distance = min(edits(wanted, whole), edits(wanted, start))
            return distance <= limit ? (item, distance) : nil
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private static func edits(_ a: [Character], _ b: [Character]) -> Int {
        guard abs(a.count - b.count) < 9 else { return 99 }
        var row = Array(0...b.count)
        for (i, left) in a.enumerated() {
            var previous = row[0]
            row[0] = i + 1
            for (j, right) in b.enumerated() {
                let next = min(row[j + 1] + 1, row[j] + 1, previous + (left == right ? 0 : 1))
                previous = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }

    static func groups(_ pattern: String, in text: String) -> [String]? { located(pattern, in: text)?.groups }

    private static func located(_ pattern: String, in text: String) -> (groups: [String], range: Range<String.Index>)? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) else { return nil }
        return ((0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }, range)
    }

    static func code(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year!, parts.month!)
    }

    static func title(_ date: Date, _ calendar: Calendar) -> String {
        var style = Date.FormatStyle.dateTime.month(.wide).year()
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    static func money(_ value: Decimal, _ currency: String) -> String {
        let whole = AssistantBook.whole(value) == value
        return value.formatted(.currency(code: currency).precision(.fractionLength(whole ? 0 : CurrencyPrecision.digits(currency))))
    }
}
