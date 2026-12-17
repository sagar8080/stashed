import Foundation
import FinanceCore

/// Plans read-only lookups. A device model may interpret a question, but never sees
/// the ledger, tool results or conversation history. Only code writes the answer.
public struct LocalLedgerAssistant: AssistantEngine {
    private let reader: (any QuestionReader)?
    public var engine: Engine { reader?.engine ?? .local(name: "Stashed") }

    public init(reader: (any QuestionReader)? = nil) {
        self.reader = reader?.engine.isCloud == false ? reader : nil
    }

    public func conversation(instructions: String, toolbox: AssistantToolbox) -> any AssistantConversation {
        LocalConversation(reader: reader, toolbox: toolbox)
    }
}

private actor LocalConversation: AssistantConversation {
    private enum Lookup { case total, comparison, largest }
    private struct Plan {
        var filter: AssistantFilter
        var lookup: Lookup = .total
        var breakdown: AssistantBreakdown = .none
        var previous: (from: String, to: String)?
    }

    private let reader: (any QuestionReader)?
    private let toolbox: AssistantToolbox
    private var last: Plan?
    private var busy = false
    private let unclear = "I couldn’t verify that request. Try a spending or income question with a category and calendar month."
    private let unavailable = "There isn’t enough recorded activity for that answer."

    init(reader: (any QuestionReader)?, toolbox: AssistantToolbox) {
        self.reader = reader
        self.toolbox = toolbox
    }

    nonisolated func send(_ prompt: String) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { stream in
            let task = Task {
                do {
                    let answer = try await self.answer(prompt)
                    try Task.checkCancellation()
                    stream.yield(answer)
                    stream.finish()
                } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    private func answer(_ prompt: String) async throws -> String {
        guard !busy else { throw CancellationError() }
        busy = true
        defer { busy = false }
        try Task.checkCancellation()
        let question: String
        if let marker = prompt.range(of: "Question: \""), prompt.hasSuffix("\"") {
            question = String(prompt[marker.upperBound...].dropLast())
        } else { question = prompt }
        guard !question.isEmpty, question.count <= 2_000 else { return unclear }
        let book = toolbox.book
        await book.setQuestion(question)
        let text = Self.words(question)
        if text.wholeMatch(of: /(?:what is |what s |show |show me )?(?:my |our )?(?:current |latest )?(?:net worth|account balances|reported balances)/) != nil {
            last = nil
            return try await toolbox.localBalances() ? "Each account uses its latest reported balance." :
                "I need a balance report for each account in this currency."
        }
        guard !text.isEmpty, !PrivacyGate.readsLikeInstructions(question),
              !question.contains(where: { "$€£¥%".contains($0) }),
              !text.contains(/\b(?:advice|should|forecast|predict|budget|balance|transfer|transfers|save|saved|net worth|tomorrow|next|afford|cash flow|median|average|daily|weekly|week|weeks|today|yesterday|days?)\b/) else { return unclear }

        if text.contains(/\b(?:recurring|repeat|repeating|subscriptions|bills)\b/),
           text.wholeMatch(of: /(?:(?:what|show|me|my|our|all|list|the|are|which|charges?|bills?|payments?|repeat|repeating|recurring|each|every|month|monthly|subscriptions?)\s?)+/) != nil {
            let start = await book.factCount()
            let sent = try await toolbox.recurringCharges()
            last = nil
            guard await book.factCount() > start,
                  let merchant = sent.firstMatch(of: /(?:^|\n)(M\d+) \(/)?.output.1 else {
                return "I couldn’t find recurring charges in the recorded activity."
            }
            let answer = "I found a recurring charge of [F\(start + 1)] at [\(merchant)]. The table lists the amounts and schedules."
            return await book.validates(answer, since: start) ? answer : unavailable
        }

        let calendar = book.calendar, today = book.today
        let excluding = text.contains(/\b(?:except|exclude|excluding|without|remove|leave out)\b/)
        let comparing = text.contains(/\b(?:why|more|less|change|changed|compare|compared|versus|vs|increase|decrease|higher|lower|difference)\b/)
        let breakdown: AssistantBreakdown? = text.contains(/\b(?:monthly|each month|per month|by month|every month|month by month)\b/) ? .month :
            text.contains(/\b(?:by merchant|merchants|by store)\b/) ? .merchant :
            text.contains(/\b(?:by account|accounts)\b/) ? .account :
            text.contains(/\b(?:category|categories|breakdown|break down)\b/) ? .category : nil
        let largest = text.contains(/\b(?:largest|biggest|highest|top)\b/) && breakdown == nil
        let income = text.contains(/\b(?:income|earn|earned|receive|received|money in|money came in|came in|paid me|made|make)\b/)
        let spending = text.contains(/\b(?:spend|spent|spending|purchases?|expenses?|cost|paid|money out|went out)\b/)
        guard !income || !spending else { return unclear }
        let follow = (excluding && !spending && !income) || text.contains(/^(?:what about|how about|and |now |same |that |just |only |by |break |show (?:that|it)|compare (?:that|it))/) ||
            (!spending && !income && last != nil)
        let prior = follow ? last : nil
        if excluding && prior == nil && !spending && !income { return unclear }

        let slots = await book.currentSlots()
        let named = book.categoryNames.values.filter { SpendingCategory.key($0) != "income" }
        var scope = " " + text + " "
        let merchant = scope.firstMatch(of: /\bat (.+?)(?= (?:in|for|during|last|this|from|since|by|each|every|per) | $)/).map { String($0.output.1) }
        if let merchant { scope = scope.replacingOccurrences(of: " at " + merchant + " ", with: " ") }
        scope = scope.replacingOccurrences(of: " grocery ", with: " groceries ")
        var categories = [String](), excluded = [String]()
        let exclusion = scope.firstMatch(of: /\b(?:except|exclude|excluding|without|remove|leave out)\b/).map { String(scope[$0.range.upperBound...]) } ?? ""
        for name in named.sorted(by: { $0.count > $1.count }) {
            let key = Self.words(name)
            guard !key.isEmpty, scope.contains(" \(key) ") else { continue }
            scope = scope.replacingOccurrences(of: " \(key) ", with: " ")
            let label = slots.categories.firstIndex(of: name).map { "C\($0 + 1)" } ?? name
            guard !label.contains(where: { "[]\n".contains($0) }) else { return unclear }
            if exclusion.contains(" \(key) ") { excluded.append(label) }
            else { categories.append(label) }
        }
        if excluding && excluded.isEmpty { return "Which recorded category should I exclude?" }
        let accounts = book.accounts
        var accountIDs: [String] = []
        for (index, account) in accounts.enumerated() {
            let name = Self.words(account.name)
            if !name.isEmpty && scope.contains(" \(name) ") {
                guard accounts.filter({ Self.words($0.name) == name }).count == 1 else { return unclear }
                accountIDs.append("A\(index + 1)")
                scope = scope.replacingOccurrences(of: " \(name) ", with: " ")
            }
        }

        // Resolve every remaining qualifier. An unknown category must never turn
        // into an answer about the entire ledger.
        let remainder = Self.qualifiers(scope)
        var merchantWords = merchant
        var measure: AssistantMeasure? = income ? .income : spending ? .spending : prior?.filter.measure
        if !remainder.isEmpty || (measure == nil && !largest && !comparing && categories.isEmpty) {
            guard let reader, !reader.engine.isCloud, merchant == nil, !excluding else { return unclear }
            let request = QuestionRequest(question: question, today: Self.day(today, calendar), categories: [], accounts: [])
            let reading: QuestionReading
            do { reading = try await reader.read(request) }
            catch is CancellationError { throw CancellationError() }
            catch { return unclear }
            try Task.checkCancellation()
            guard reading.categories.isEmpty, reading.accounts.isEmpty, reading.minimum.isEmpty, reading.maximum.isEmpty,
                  let interpreted = AssistantMeasure(rawValue: reading.intent),
                  measure == nil || interpreted == measure else { return unclear }
            measure = interpreted
            if !remainder.isEmpty {
                let phrase = Self.words(reading.merchantWords.joined(separator: " "))
                guard phrase == remainder, text.contains(phrase) else { return unclear }
                merchantWords = phrase
            }
        }
        guard let dates = Self.period(text, today: today, calendar: calendar, comparing: comparing) else {
            return "I can compare calendar months. Please name the month or year you want to use."
        }
        let current = Self.month(today, calendar)
        let start = dates.start ?? prior?.filter.from ?? current
        let end = dates.end ?? prior?.filter.to ?? current
        var plan = prior ?? Plan(filter: AssistantFilter())
        plan.filter.measure = measure ?? .spending
        plan.filter.from = start
        plan.filter.to = end
        if !accountIDs.isEmpty { plan.filter.accounts = accountIDs }
        if !categories.isEmpty {
            plan.filter.categories = categories
            plan.filter.excludedCategories = []
        }
        for category in excluded where !plan.filter.excludedCategories.contains(category) {
            plan.filter.excludedCategories.append(category)
        }
        if let merchantWords {
            let found = try await toolbox.findMerchants([merchantWords])
            let ids = found.matches(of: /(?:^|\n)(M\d+) \(/).map { String($0.output.1) }
            guard ids.count == 1 else { return "I couldn’t identify a single merchant. Please use its full name." }
            plan.filter.merchants = ids
        }
        if comparing { plan.lookup = .comparison }
        if largest { plan.lookup = .largest }
        if let breakdown { plan.breakdown = breakdown }
        if plan.lookup == .comparison {
            guard plan.breakdown != .month, !largest else { return unclear }
            if plan.breakdown == .none { plan.breakdown = .category }
            if let first = dates.first { plan.previous = (first, first) }
            else if dates.start != nil || plan.previous == nil {
                guard start == end, let date = LedgerQuestion.day(start + "-01", calendar: calendar),
                      let previous = calendar.date(byAdding: .month, value: -1, to: date) else { return unclear }
                let month = Self.month(previous, calendar)
                plan.previous = (month, month)
            }
        }
        guard await book.accepts(plan.filter) else { return unclear }
        let before = await book.factCount()
        let response: String
        switch plan.lookup {
        case .total:
            response = try await toolbox.totals(plan.filter, by: plan.breakdown)
        case .comparison:
            guard let first = plan.previous else { return unclear }
            response = try await toolbox.compare(plan.filter, first: first, second: (start, end), by: plan.breakdown)
        case .largest:
            response = try await toolbox.largest(plan.filter, limit: 10)
        }
        try Task.checkCancellation()
        if plan.lookup == .comparison, await book.factCount() == before {
            last = nil
            return "A comparison needs activity or verified coverage in both periods. I left the difference out."
        }
        let currentSlots = await book.currentSlots()
        let facts = currentSlots.facts
        guard facts.count > before, case .money(let value) = facts[before].value else { return unavailable }
        let answer = Self.render(plan, response: response, facts: facts, index: before, amount: value,
                                 calendar: calendar, current: current)
        guard currentSlots.validates(answer, since: before) else { return unavailable }
        last = plan
        return answer + (response.contains("Coverage is incomplete.") ? " Coverage is incomplete, so these figures reflect recorded activity only." : "")
    }

    private static func words(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private static let calendarWords: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec"
    ]
    private static let vocabulary = Set("""
        i we my our me us the a an did do have had was were has are is to what if how why which where much money
        it that on from in for of and during over this last previous month year ytd date since so far through between
        spending spend spent purchases purchase expenses expense cost paid went out earn earned income came receive received
        made make in monthly each every per by category categories merchant merchants account accounts store breakdown break
        down largest biggest highest top more less change changed compare compared versus vs increase decrease difference
        higher lower than exclude excluding except remove without leave only just show please now same about
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func qualifiers(_ text: String) -> String {
        text.split(separator: " ").map(String.init).filter { word in
            !vocabulary.contains(word) && !calendarWords.contains(word) && !(Int(word).map { (1900...2200).contains($0) } ?? false)
        }.joined(separator: " ")
    }

    private static func month(_ date: Date, _ calendar: Calendar) -> String {
        String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
    }

    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        month(date, calendar) + String(format: "-%02d", calendar.component(.day, from: date))
    }

    /// Calendar-month tools cannot honor a rolling, daily or incomplete historical interval.
    private static func period(_ text: String, today: Date, calendar: Calendar, comparing: Bool)
        -> (start: String?, end: String?, first: String?)? {
        let tokens = text.split(separator: " ").map(String.init)
        let months = tokens.indices.filter { calendarWords.contains(tokens[$0]) }
        let years = tokens.filter { Int($0).map { (1900...2200).contains($0) } ?? false }
        guard months.count <= 2, years.count <= max(1, months.count) else { return nil }
        if comparing, text.contains(/\b(?:vs|versus|than|compared to) (?:last|previous) month\b/),
           months.isEmpty, years.isEmpty {
            let current = month(today, calendar)
            return (current, current, nil)
        }
        guard !text.contains("this month") || !text.contains("last month") else { return nil }
        if months.count > 0, text.contains(/\b(?:last|this|previous) (?:month|year)\b/) { return nil }
        func named(_ index: Int) -> String {
            let year = tokens.indices.contains(index + 1) && years.contains(tokens[index + 1]) ? " " + tokens[index + 1] : ""
            return tokens[index] + year
        }
        var request = text
        if months.count == 2 {
            request = "from \(named(months[0])) to \(named(months[1]))"
        } else if let index = months.first, !text.contains("since ") {
            request = "in " + named(index)
        } else if months.isEmpty, years.count == 1 { request = "in " + years[0] }
        guard let period = QuestionDates.resolve(request, today: today, calendar: calendar) else {
            return years.isEmpty && months.isEmpty ? (nil, nil, nil) : nil
        }
        guard period.start <= today, calendar.component(.day, from: period.start) == 1 else { return nil }
        let start = month(period.start, calendar)
        let limit = period.end.flatMap { calendar.date(byAdding: .day, value: -1, to: $0) } ?? today
        let end = month(limit, calendar)
        guard end <= month(today, calendar), end >= start else { return nil }
        if comparing && months.count == 2 { return (end, end, start) }
        return (start, end, nil)
    }

    private static func render(_ plan: Plan, response: String, facts: [AssistantFact], index: Int, amount: Decimal,
                               calendar: Calendar, current: String) -> String {
        func date(_ month: String) -> String {
            guard let start = LedgerQuestion.day(month + "-01", calendar: calendar) else { return "" }
            // A bare Gregorian calendar has no locale. Its month symbols may be
            // "M09", which would correctly fail the unchecked-figure guard.
            var english = calendar
            english.locale = Locale(identifier: "en_US_POSIX")
            let index = english.component(.month, from: start) - 1
            guard english.monthSymbols.indices.contains(index) else { return "" }
            return english.monthSymbols[index] + " " + String(month.prefix(4))
        }
        let filter = plan.filter
        func labels(_ values: [String]) -> String {
            values.map { $0.wholeMatch(of: /[CAM]\d+/) != nil ? "[\($0)]" : $0 }.joined(separator: ", ")
        }
        var scope = ""
        if !filter.categories.isEmpty { scope += " in " + labels(filter.categories) }
        if !filter.merchants.isEmpty { scope += " at " + labels(filter.merchants) }
        if !filter.accounts.isEmpty { scope += " on " + labels(filter.accounts) }
        if !filter.excludedCategories.isEmpty { scope += " excluding " + labels(filter.excludedCategories) }
        let range = (filter.from == filter.to ? "" : date(filter.from) + " through ") + date(filter.to)
            + (filter.to == current ? " so far" : "")
        let measure = filter.measure == .income ? "Income" : "Net spending"
        let first = "[F\(index + 1)]"
        switch plan.lookup {
        case .largest:
            let label = filter.measure == .income ? "payment received" : "purchase"
            let merchant = response.firstMatch(of: /\d{4}-\d{2}: (M\d+) \(/).map { " at [\($0.output.1)]" } ?? ""
            return "The largest \(label)\(scope) in \(range) was \(first)\(filter.merchants.isEmpty ? merchant : "")."
        case .total:
            guard index + 1 < facts.count, case .count(let count) = facts[index + 1].value else { return "" }
            let suffix = count == 1 ? "transaction" : "transactions"
            return "\(measure)\(scope) in \(range) was \(first) across [F\(index + 2)] recorded \(suffix)."
        case .comparison:
            guard let previous = plan.previous, index + 1 < facts.count,
                  case .money(let after) = facts[index + 1].value else { return "" }
            var answer = "\(measure)\(scope) was \(first) in \(date(previous.from)) and [F\(index + 2)] in \(range)."
            guard after != amount, index + 2 < facts.count, case .money(let delta) = facts[index + 2].value,
                  delta == abs(after - amount) else { return answer }
            answer += " That’s \(after > amount ? "an increase" : "a decrease") of [F\(index + 3)]."
            // The book sorts changes by absolute size. Reference its largest
            // component and its exact delta without attributing causality.
            let group = index + (amount > 0 ? 4 : 3)
            guard group + 2 < facts.count, case .money(let a) = facts[group].value,
                  case .money(let b) = facts[group + 1].value, case .money(let diff) = facts[group + 2].value,
                  a != b, diff == abs(b - a), plan.breakdown == .category,
                  let line = response.split(separator: "\n").first(where: { $0.contains("[F\(group + 1)]") }),
                  let label = line.split(separator: ":").first, !label.isEmpty,
                  !label.contains(where: { "[]".contains($0) }) else { return answer }
            return answer + " The biggest shift was in \(labels([String(label)])), \(b > a ? "up" : "down") [F\(group + 3)]."
        }
    }
}
