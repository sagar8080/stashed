import Foundation

/// One way a card earns more than its base rate.
public struct EarningRule: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    /// Categories or groups the rate covers. Empty with no included merchants means every purchase.
    public var categories: [String]
    /// The rate in the unit of whoever holds the rule: percent on a saved card, a fraction inside the engine.
    public var rate: Decimal
    public var from: Date?
    public var through: Date?
    /// Rotating categories earn nothing extra until the person turns them on with the issuer.
    public var needsActivation: Bool
    public var isActivated: Bool
    /// Merchants that earn the rate whatever their category.
    public var included: [String]
    /// Merchants that never earn it, such as superstores left out of a grocery bonus.
    public var excluded: [String]
    /// The spending limit this rule draws from. Rules with the same limit share it.
    public var capID: UUID?

    public init(id: UUID = UUID(), categories: [String], rate: Decimal, from: Date? = nil, through: Date? = nil,
                needsActivation: Bool = false, isActivated: Bool = false, included: [String] = [], excluded: [String] = [], capID: UUID? = nil) {
        self.id = id
        self.categories = categories
        self.rate = rate
        self.from = from
        self.through = through
        self.needsActivation = needsActivation
        self.isActivated = isActivated
        self.included = included
        self.excluded = excluded
        self.capID = capID
    }

    public func isInEffect(on date: Date, calendar: Calendar) -> Bool {
        if needsActivation, !isActivated { return false }
        return isDated(on: date, calendar: calendar)
    }

    public func isDated(on date: Date, calendar: Calendar) -> Bool {
        let day = calendar.startOfDay(for: date)
        if let from, day < calendar.startOfDay(for: from) { return false }
        if let through, day > calendar.startOfDay(for: through) { return false }
        return true
    }
}

/// How much spending earns bonus rates before a card falls back to its base rate.
public struct EarningCap: Identifiable, Codable, Equatable, Sendable {
    public enum Period: String, Codable, CaseIterable, Sendable {
        case month, quarter, year

        /// The first moment of the calendar month, quarter or year holding this date.
        public func start(containing date: Date, calendar: Calendar) -> Date {
            guard let month = calendar.dateInterval(of: .month, for: date)?.start else { return date }
            switch self {
            case .month: return month
            case .quarter:
                let number = calendar.component(.month, from: month)
                return calendar.date(byAdding: .month, value: -((number - 1) % 3), to: month) ?? month
            case .year: return calendar.dateInterval(of: .year, for: date)?.start ?? month
            }
        }

        /// The first moment after the period holding this date.
        public func end(containing date: Date, calendar: Calendar) -> Date {
            let start = start(containing: date, calendar: calendar)
            let months = switch self { case .month: 1; case .quarter: 3; case .year: 12 }
            return calendar.date(byAdding: .month, value: months, to: start) ?? start
        }
    }

    public var id: UUID
    public var amount: Decimal
    public var period: Period

    public init(id: UUID = UUID(), amount: Decimal, period: Period) {
        self.id = id
        self.amount = amount
        self.period = period
    }
}

/// Everything a card earns beyond its base rate, with where the terms came from.
public struct CardProgram: Codable, Equatable, Sendable {
    public var rules: [EarningRule]
    public var caps: [EarningCap]
    /// The built-in terms this card started from, if any.
    public var catalogID: String?
    /// When the person or the catalog last checked these terms with the issuer.
    public var checkedOn: Date?
    /// When the annual fee is next due, if the person entered it.
    public var feeDue: Date?
    /// Cents one point is worth to the person. Nil on a cashback card, whose rates are already percent.
    /// On a points card the rates are points per currency unit, so 3 points at 0.6¢ return 1.8%.
    public var pointValue: Decimal?
    /// What the card's yearly credits are worth to the person, set against the fee.
    public var creditsUsed: Decimal?

    public init(rules: [EarningRule] = [], caps: [EarningCap] = [], catalogID: String? = nil, checkedOn: Date? = nil, feeDue: Date? = nil,
                pointValue: Decimal? = nil, creditsUsed: Decimal? = nil) {
        self.rules = rules
        self.caps = caps
        self.catalogID = catalogID
        self.checkedOn = checkedOn
        self.feeDue = feeDue
        self.pointValue = pointValue
        self.creditsUsed = creditsUsed
    }

    public func cap(of rule: EarningRule) -> EarningCap? { rule.capID.flatMap { id in caps.first { $0.id == id } } }

    /// Follows a renamed category.
    public mutating func rename(_ old: String, to new: String) {
        for index in rules.indices {
            rules[index].categories = rules[index].categories.map { SpendingCategory.key($0) == SpendingCategory.key(old) ? new : $0 }
        }
    }
}

extension CardPreference {
    /// The card's terms. One saved before cards could hold several rules reads as a single rule with
    /// the same category, dates and monthly limit, so its results don't change.
    public var earning: CardProgram {
        if let program { return program }
        let cap = terms?.monthlySpendCap.map { EarningCap(id: id, amount: $0, period: .month) }
        return CardProgram(rules: [EarningRule(id: id, categories: [category], rate: bonusRate, from: terms?.from, through: terms?.through, capID: cap?.id)],
                           caps: cap.map { [$0] } ?? [])
    }

    /// Saves terms and keeps the older single-category fields in step with the first rule.
    public mutating func setProgram(_ value: CardProgram) {
        program = value
        category = value.rules.first?.categories.first ?? "Other"
        bonusRate = value.rules.first?.rate ?? baseRate
        terms = nil
    }
}
