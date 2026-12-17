import Foundation
import FinanceCore

extension AssistantTable {
    /// Local-only metadata in the encrypted workbook. Tools send only AssistantStep.sent.
    public struct Context: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case total, comparison, composition, trend, largest, recurring, balance }
        public struct Posting: Codable, Equatable, Sendable {
            public let key: TransactionKey
            public let date: Date
            public let label: String
            public let value: Decimal
        }
        public struct Source: Codable, Equatable, Sendable {
            public let account: String
            public let missing: [String]
        }
        public let kind: Kind
        public let measure: AssistantMeasure
        public let group: AssistantBreakdown
        public let months: [String]
        public let prior: [String]
        public let filters: String
        public let complete: Bool
        public let covered: Set<String>
        public let sources: [Source]
        public let evidence: [[Posting]]
        public let previousEvidence: [[Posting]]
        public let lastDates: [Date]
        public let exclusions: [String]
        public let unrestricted: Bool
        public let missing: [String]
    }

    public struct Point: Identifiable, Sendable {
        public let id: Int
        public let label: String
        public let value: Decimal
        public let before: Decimal?
        public var delta: Decimal? { before.map { value - $0 } }
        public let detail: String
        public let month: String?
        public let average: Decimal?
    }

    public struct Presentation: Sendable {
        public let context: Context
        public let points: [Point]
        public let value: Decimal?
        public let before: Decimal?
        public var delta: Decimal? {
            guard let before, let value else { return nil }
            return value - before
        }
        public var allowsRing: Bool {
            context.kind == .composition && context.complete && (value ?? 0) > 0 &&
                (2...8).contains(points.count) && points.allSatisfy { $0.value >= 0 }
        }
    }

    /// Only an exact, internally consistent typed calculation can become a chart.
    /// Old workbooks and unfamiliar shapes remain readable as tables.
    public func presentation(currency: String) -> Presentation? {
        guard let c = context, rows.count <= 60 else { return nil }
        var points = [Point]()
        var amount: Decimal?, prior: Decimal?
        let comparison = c.kind == .comparison
        if let total {
            guard case .money(let value) = total.dropFirst().first else { return nil }
            if comparison {
                guard total.count == 4, case .money(let next) = total[2], case .change(let change) = total[3],
                      next - value == change else { return nil }
                prior = value
                amount = next
            } else { amount = value }
        }
        let observed = c.months.filter { !c.missing.contains($0) }
        if c.kind == .trend && observed.count != rows.count { return nil }
        for (i, row) in rows.enumerated() {
            guard case .text(let name) = row.first, row.count >= 2 else { return nil }
            var label = name, detail = "", previous: Decimal?, month: String?, average: Decimal?
            let value: Decimal
            switch c.kind {
            case .comparison:
                guard row.count == 4, case .money(let a) = row[1], case .money(let b) = row[2],
                      case .change(let change) = row[3], change == b - a else { return nil }
                previous = a
                value = b
            case .largest, .recurring:
                guard row.count >= 4, case .text(let second) = row[1], case .text(let third) = row[2],
                      case .money(let v) = row[3] else { return nil }
                value = v
                if c.kind == .largest {
                    label = second
                    detail = name + " · " + third
                } else {
                    guard row.count == 5, case .text(let next) = row[4] else { return nil }
                    detail = third + " · Expected " + next
                }
            case .trend, .composition, .total, .balance:
                guard case .money(let v) = row[1] else { return nil }
                value = v
                if row.count > 2, case .text(let date) = row[2] { detail = date }
                if c.kind == .total { amount = v }
                if c.kind == .trend {
                    month = observed[i]
                    if i >= 2, let end = c.months.firstIndex(of: observed[i]), end >= 2,
                       c.months[end - 2...end].allSatisfy(c.covered.contains) {
                        average = CurrencyPrecision.rounded((points[i-2].value + points[i-1].value + v) / 3, currency: currency)
                    }
                }
            }
            guard CurrencyPrecision.isExact(value, currency: currency) else { return nil }
            points.append(Point(id: i, label: label, value: value, before: previous, detail: detail, month: month, average: average))
        }
        if comparison {
            guard columns.count == 4, prior != nil, amount != nil else { return nil }
            if c.group != .none && points.reduce(Decimal.zero, { $0 + ($1.before ?? 0) }) != prior { return nil }
        }
        if (comparison && c.group != .none) || [.trend, .composition, .balance].contains(c.kind) {
            guard points.reduce(Decimal.zero, { $0 + $1.value }) == amount else { return nil }
        }
        return Presentation(context: c, points: points, value: amount, before: prior)
    }
}
