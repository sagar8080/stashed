import FinanceCore
import Foundation

/// A credit a card gives back each month, quarter or year, such as $10 a month at restaurants.
public struct CardCredit: Identifiable, Codable, Equatable, Sendable {
    public enum Reset: String, Codable, CaseIterable, Sendable {
        case month, quarter, half, year
        /// From one card anniversary to the next.
        case cardYear
        /// Once a year, and the issuer's page doesn't say when it starts again.
        case yearly
    }

    /// Fixed for a credit from the catalog, so what was used survives an update to its terms.
    public var id: String
    public var name: String
    /// What it pays for, in a few words.
    public var covers: String
    /// What it gives in one period.
    public var amount: Decimal
    /// Added to the amount in December.
    public var december: Decimal
    public var resets: Reset
    /// The last day the issuer offers it, where it says.
    public var through: Date?
    /// Names a statement credit for it could carry.
    public var names: [String]

    public init(id: String = UUID().uuidString, name: String, covers: String = "", amount: Decimal, december: Decimal = 0, resets: Reset,
                through: Date? = nil, names: [String] = []) {
        self.id = id
        self.name = name
        self.covers = covers
        self.amount = amount
        self.december = december
        self.resets = resets
        self.through = through
        self.names = names
    }

    struct Period: Equatable {
        let start: Date
        /// The first moment after it. Nil when nothing says when the credit starts again.
        let end: Date?
        let amount: Decimal
    }

    /// The stretch of time a date falls in. Without a card anniversary, a card year is the 12 months up to `today`.
    func period(containing date: Date, today: Date, anniversary: Date?, calendar: Calendar) -> Period {
        func between(_ unit: EarningCap.Period) -> Period {
            Period(start: unit.start(containing: date, calendar: calendar), end: unit.end(containing: date, calendar: calendar), amount: amount)
        }
        switch resets {
        case .month:
            let month = between(.month)
            return Period(start: month.start, end: month.end, amount: amount + (calendar.component(.month, from: date) == 12 ? december : 0))
        case .quarter: return between(.quarter)
        case .half:
            let year = EarningCap.Period.year.start(containing: date, calendar: calendar)
            let middle = calendar.date(byAdding: .month, value: 6, to: year) ?? year
            return date < middle ? Period(start: year, end: middle, amount: amount)
                : Period(start: middle, end: EarningCap.Period.year.end(containing: date, calendar: calendar), amount: amount)
        case .year: return between(.year)
        case .cardYear:
            guard let anniversary else { return rolling(today, calendar) }
            let first = calendar.startOfDay(for: anniversary), day = calendar.startOfDay(for: date)
            func turn(_ years: Int) -> Date { calendar.date(byAdding: .year, value: years, to: first) ?? first }
            var years = calendar.component(.year, from: day) - calendar.component(.year, from: first)
            if turn(years) > day { years -= 1 }
            return Period(start: turn(years), end: turn(years + 1), amount: amount)
        case .yearly: return rolling(today, calendar)
        }
    }

    private func rolling(_ today: Date, _ calendar: Calendar) -> Period {
        Period(start: CardCredits.yearStart(through: today, calendar: calendar), end: nil, amount: amount)
    }
}

/// What a new card pays for spending enough by a date.
public struct WelcomeBonus: Codable, Equatable, Sendable {
    public var spend: Decimal
    /// What the person says it is worth.
    public var worth: Decimal
    /// Purchases count from this day.
    public var opened: Date
    /// The last day that counts.
    public var ends: Date

    public init(spend: Decimal, worth: Decimal, opened: Date, ends: Date) {
        self.spend = spend
        self.worth = worth
        self.opened = opened
        self.ends = ends
    }
}

/// What the person changed or confirmed about one card's credits. The catalog's own terms aren't saved here.
public struct CardCreditRecord: Codable, Equatable, Sendable {
    /// All that was used in the period holding `on`, not an addition to it.
    public struct Mark: Codable, Equatable, Sendable {
        public var credit: String
        public var amount: Decimal
        public var on: Date
        public init(credit: String, amount: Decimal, on: Date) { self.credit = credit; self.amount = amount; self.on = on }
    }

    /// Catalog credits the person took off the list.
    public var removed: Set<String> = []
    /// Credits the person added.
    public var own: [CardCredit] = []
    public var marks: [Mark] = []
    /// Statement credits the person placed, by row key. An empty string means it isn't one of these.
    public var placed: [String: String] = [:]
    public var bonus: WelcomeBonus?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        removed = try values.decodeIfPresent(Set<String>.self, forKey: .removed) ?? []
        own = try values.decodeIfPresent([CardCredit].self, forKey: .own) ?? []
        marks = try values.decodeIfPresent([Mark].self, forKey: .marks) ?? []
        placed = try values.decodeIfPresent([String: String].self, forKey: .placed) ?? [:]
        bonus = try values.decodeIfPresent(WelcomeBonus.self, forKey: .bonus)
    }

    public func credits(catalog: [CardCredit]) -> [CardCredit] { catalog.filter { !removed.contains($0.id) } + own }

    /// Sets what was used in the period holding `today`. Zero clears it.
    public mutating func mark(_ credit: CardCredit, used: Decimal, today: Date, anniversary: Date?, calendar: Calendar = .current) {
        let now = credit.period(containing: today, today: today, anniversary: anniversary, calendar: calendar)
        let end = now.end ?? .distantFuture
        marks.removeAll { $0.credit == credit.id && $0.on >= now.start && $0.on < end }
        if used > 0 { marks.append(Mark(credit: credit.id, amount: min(used, now.amount), on: today)) }
    }

    /// Takes a credit off the list, with what was marked for it.
    public mutating func remove(_ credit: CardCredit) {
        if own.contains(where: { $0.id == credit.id }) { own.removeAll { $0.id == credit.id } } else { removed.insert(credit.id) }
        marks.removeAll { $0.credit == credit.id }
        placed = placed.filter { $0.value != credit.id }
    }
}

/// One card's credits and welcome bonus on a day: what is left, until when, and what was used in the last 12 months.
public struct CardCredits: Sendable, Equatable {
    public struct Status: Sendable, Equatable, Identifiable {
        public var id: String { credit.id }
        public let credit: CardCredit
        /// What this period gives.
        public let amount: Decimal
        /// What the person marked or the statement shows, whichever is more. They are the same money, so they never add up.
        public let used: Decimal
        /// Statement credits counted in this period.
        public let rows: [LedgerTransaction]
        /// The last day of the period. Nil when nothing says when it ends.
        public let lastDay: Date?
        public var left: Decimal { max(0, amount - used) }
        /// A card year ends around the anniversary, not always on it.
        public var isRough: Bool { credit.resets == .cardYear }
    }

    /// A statement credit that could be one of these, for the person to decide.
    public struct Offer: Sendable, Equatable, Identifiable {
        public var id: String { row.ledgerKey.rowKey }
        public let row: LedgerTransaction
        public let candidates: [CardCredit]
    }

    /// The credits set against the annual fee.
    public struct Use: Sendable, Equatable {
        public enum Basis: Sendable, Equatable {
            /// The amount the person typed for a year.
            case typed
            /// What was marked or posted in the last 12 months.
            case recorded
        }
        public let amount: Decimal
        public let basis: Basis
    }

    public struct Bonus: Sendable, Equatable {
        public enum State: Sendable, Equatable { case open, reached, missed }
        public let terms: WelcomeBonus
        /// Purchases less refunds from the opening day.
        public let spent: Decimal
        public let rows: [LedgerTransaction]
        /// Counting today. Zero once it has ended.
        public let daysLeft: Int
        /// What has to go on the card each day left, rounded up.
        public let perDay: Decimal
        public let state: State
        /// Spending so far is too slow to get there.
        public let isAtRisk: Bool
        public var left: Decimal { max(0, terms.spend - spent) }
    }

    public let card: String
    /// Every credit still offered, soonest to expire first.
    public let statuses: [Status]
    public let offers: [Offer]
    public let use: Use
    public let bonus: Bonus?

    static func yearStart(through end: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: end)
        return calendar.date(byAdding: .day, value: 1, to: calendar.date(byAdding: .year, value: -1, to: today) ?? today) ?? today
    }

    /// - Parameters:
    ///   - typed: what the person said they use in a year.
    ///   - account: the linked account, whose rows show statement credits and purchases.
    ///   - anniversary: any date the annual fee was or will be charged.
    public init(card: String, credits: [CardCredit], record: CardCreditRecord, typed: Decimal, account: String?, anniversary: Date?,
                rows: [LedgerTransaction], through end: Date, digits: Int, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: end), start = Self.yearStart(through: end, calendar: calendar)
        let posted = rows.filter { $0.accountID == account && !$0.isPending && $0.date <= end }
        func period(_ credit: CardCredit, _ date: Date) -> CardCredit.Period {
            credit.period(containing: date, today: today, anniversary: anniversary, calendar: calendar)
        }

        let (found, offers) = Self.match(posted, credits: credits, placed: record.placed, today: today, period: period, calendar: calendar)
        self.card = card
        self.offers = offers

        /// Marks and statement credits in one stretch of time, whichever is more, up to what the credit gives.
        func used(_ credit: CardCredit, _ span: CardCredit.Period, from first: Date = .distantPast) -> (Decimal, [LedgerTransaction]) {
            func holds(_ date: Date) -> Bool { date >= max(span.start, first) && date <= end && (span.end.map { date < $0 } ?? true) }
            let marked = record.marks.filter { $0.credit == credit.id && holds($0.on) }.map(\.amount).max() ?? 0
            let matched = (found[credit.id] ?? []).filter { holds($0.date) }.map(\.row)
            return (min(span.amount, max(marked, matched.reduce(0) { $0 + $1.amount })), matched)
        }

        statuses = credits.filter { credit in credit.through.map { calendar.startOfDay(for: $0) >= today } ?? true }.map { credit in
            let now = period(credit, end), (spent, rows) = used(credit, now)
            let last = now.end.flatMap { calendar.date(byAdding: .day, value: -1, to: $0) }
            return Status(credit: credit, amount: now.amount, used: spent, rows: rows,
                          lastDay: [last, credit.through.map(calendar.startOfDay(for:))].compactMap { $0 }.min())
        }.sorted {
            let first = $0.lastDay ?? .distantFuture, second = $1.lastDay ?? .distantFuture
            return first == second ? ($1.left, $0.id) < ($0.left, $1.id) : first < second
        }

        // A year of what happened: each period once, even when a mark and a statement credit both speak for it.
        var recorded = Decimal.zero, since: Date?
        for credit in credits {
            let dates = record.marks.filter { $0.credit == credit.id }.map(\.on) + (found[credit.id] ?? []).map(\.date)
            for date in dates where date <= end { since = min(since ?? date, date) }
            var seen = Set<Date>()
            for date in dates where date >= start && date <= end {
                let span = period(credit, date)
                if seen.insert(span.start).inserted { recorded += used(credit, span, from: start).0 }
            }
        }
        // Until there is a year of records they can only show part of a year, so the person's own figure stands while it is higher.
        let isWholeYear = since.map { $0 <= start } ?? false
        use = isWholeYear || recorded > typed ? Use(amount: recorded, basis: .recorded) : Use(amount: typed, basis: .typed)

        let credited = Set(found.values.joined().map(\.row.ledgerKey))
        // Without a linked account there is nothing to measure it by.
        bonus = (account == nil ? nil : record.bonus).map { terms in
            let opened = calendar.startOfDay(for: terms.opened), ends = calendar.startOfDay(for: terms.ends)
            let close = calendar.date(byAdding: .day, value: 1, to: ends) ?? ends
            let rows = posted.filter { $0.date >= opened && $0.date < close && RewardCard.earns($0) && !credited.contains($0.ledgerKey) }
            let spent = rows.reduce(Decimal.zero) { $0 - $1.amount }, left = terms.spend - spent
            let days = max(0, (calendar.dateComponents([.day], from: today, to: ends).day ?? -1) + 1)
            var daily = days > 0 ? max(0, left) / Decimal(days) : 0, rounded = Decimal.zero
            NSDecimalRound(&rounded, &daily, digits, .up)
            // Two weeks in, or two weeks from the end, the pace so far says something.
            let gone = (calendar.dateComponents([.day], from: opened, to: today).day ?? 0) + 1
            let isBehind = gone >= 14 && left / Decimal(max(1, days)) > max(0, spent) / Decimal(gone)
            return Bonus(terms: terms, spent: spent, rows: rows.sorted { ($0.date, $0.id) > ($1.date, $1.id) }, daysLeft: days, perDay: rounded,
                         state: left <= 0 ? .reached : days > 0 ? .open : .missed, isAtRisk: left > 0 && days > 0 && (days <= 14 || isBehind))
        }
    }

    // MARK: Statement credits

    private struct Match { let row: LedgerTransaction; let date: Date }

    private static let wording = #"\b(credit|reimbursement|reimb)\b"#
    /// Words that make a credit something else: a payment, a return or rewards.
    private static let otherwise = #"\b(refund|return|returned|payment|pymt|autopay|thank you|cash ?back|rewards?|points|balance|dispute|adjustment|bonus|welcome|referral|offer)\b"#

    /// Counts a statement credit only when it names exactly one of the card's credits, reads as a credit and fits its amount.
    /// Anything less is offered.
    private static func match(_ rows: [LedgerTransaction], credits: [CardCredit], placed: [String: String], today: Date,
                              period: (CardCredit, Date) -> CardCredit.Period, calendar: Calendar) -> ([String: [Match]], [Offer]) {
        guard !credits.isEmpty else { return ([:], []) }
        let purchases = rows.filter { $0.amount < 0 }
        let merchants = Set(purchases.map(\.merchantMatchKey))
        let recent = calendar.date(byAdding: .day, value: -90, to: today) ?? today
        var found: [String: [Match]] = [:], offers: [Offer] = []

        for row in rows where row.amount > 0 && row.splitParentID == nil && !row.isMovement && row.merchant != LedgerOverlay.privateLabel {
            let text = words(row.merchant)
            /// The day of the purchase it pays back, where the ledger shows one: a credit can post after its period ends.
            func earned(_ credit: CardCredit) -> Date? {
                let first = calendar.date(byAdding: .day, value: -45, to: row.date) ?? row.date
                return purchases.filter { $0.date <= row.date && $0.date >= first && names(credit, in: words($0.merchant)) }.map(\.date).max()
            }
            if let choice = placed[row.ledgerKey.rowKey] {
                if let credit = credits.first(where: { $0.id == choice }) { found[credit.id, default: []].append(Match(row: row, date: earned(credit) ?? row.date)) }
                continue
            }
            let plain = row.merchant.range(of: otherwise, options: [.regularExpression, .caseInsensitive]) == nil && !CashbackDeposits.isDeposit(row)
            guard plain else { continue }
            let reads = row.merchant.range(of: wording, options: [.regularExpression, .caseInsensitive]) != nil
            let fits = credits.filter { credit in
                period(credit, row.date).amount >= row.amount && (credit.through.map { row.date < (calendar.date(byAdding: .day, value: 45, to: $0) ?? $0) } ?? true)
            }
            let named = credits.filter { names($0, in: text) }
            if named.count == 1, let credit = named.first, reads, fits.contains(where: { $0.id == credit.id }), !merchants.contains(row.merchantMatchKey) {
                let bought = earned(credit), span = period(credit, row.date)
                let settled = calendar.date(byAdding: .day, value: 14, to: span.start) ?? span.start
                // Early in a period with no purchase to go by, it could belong to the one before.
                if bought != nil || row.date >= settled || span.end == nil {
                    found[credit.id, default: []].append(Match(row: row, date: bought ?? row.date))
                    continue
                }
            }
            // A plain "statement credit" could be any of them. One naming a merchant could also be a return.
            let candidates = named.isEmpty ? (reads ? fits : []) : named.filter { credit in fits.contains { $0.id == credit.id } }
            if !candidates.isEmpty, row.date >= recent { offers.append(Offer(row: row, candidates: candidates)) }
        }
        return (found, offers.sorted { ($0.row.date, $0.id) > ($1.row.date, $1.id) })
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "+", with: " plus ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func names(_ credit: CardCredit, in text: [String]) -> Bool {
        credit.names.contains { name in
            let wanted = words(name)
            guard !wanted.isEmpty, text.count >= wanted.count else { return false }
            return (0...(text.count - wanted.count)).contains { Array(text[$0..<($0 + wanted.count)]) == wanted }
        }
    }
}

extension CardCredits.Status {
    /// How close to its end a credit with something left is worth a reminder.
    func isExpiring(on today: Date, calendar: Calendar) -> Bool {
        guard left > 0, let lastDay, let days = calendar.dateComponents([.day], from: today, to: lastDay).day, days >= 0 else { return false }
        return days <= (credit.resets == .month ? 7 : credit.resets == .quarter ? 14 : 30)
    }
}

extension RewardCard {
    /// The same card with what its credits came to.
    public func crediting(_ amount: Decimal) -> RewardCard {
        RewardCard(id: id, name: name, baseRate: baseRate, rules: rules, caps: caps, annualFee: annualFee, placements: placements,
                   pointValue: pointValue, creditsUsed: amount)
    }
}
