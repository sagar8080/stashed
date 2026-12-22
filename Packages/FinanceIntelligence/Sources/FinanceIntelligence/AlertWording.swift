import Foundation
import FinanceCore

/// What a notification says. Anyone near the Mac can read one, so the everyday wording names no merchant,
/// account or amount. The person can choose to show them.
public enum AlertWording {
    /// More than this many at once become one notification.
    public static let most = 3

    public struct Line: Equatable, Sendable {
        public let title: String
        public let body: String
        /// The alert it is about. Nil when it covers several.
        public let alert: LedgerAlert?
    }

    public static func lines(for alerts: [LedgerAlert], details: Bool) -> [Line] {
        guard alerts.count > most else { return alerts.map { line($0, details: details) } }
        return [Line(title: "\(alerts.count) new alerts", body: "Open Stashed to see them.", alert: nil)]
    }

    static func line(_ alert: LedgerAlert, details: Bool) -> Line {
        Line(title: title(alert.kind), body: details ? detail(alert) : "Open Stashed to see it.", alert: alert)
    }

    public static func title(_ kind: LedgerAlertKind) -> String {
        switch kind {
        case .largeCharge: "Large charge"
        case .lowBalance: "Low balance"
        case .budget: "Budget nearly used"
        case .newRecurring: "New recurring charge"
        case .priceRise: "Price rise"
        }
    }

    private static func detail(_ alert: LedgerAlert) -> String {
        func money(_ amount: Decimal) -> String { amount.formatted(.currency(code: alert.currency)) }
        switch alert.kind {
        case .largeCharge: return "\(money(alert.amount)) at \(alert.subject)."
        case .lowBalance: return "\(alert.subject) is at \(money(alert.amount))."
        case .budget:
            guard let room = alert.reference, room > 0 else { return "\(alert.subject): \(money(alert.amount)) spent with nothing left from earlier months." }
            return "\(alert.subject): \(money(alert.amount)) of \(money(room)) spent."
        case .newRecurring: return "\(alert.subject), \(money(alert.amount))."
        case .priceRise: return "\(alert.subject) went from \(money(alert.reference ?? 0)) to \(money(alert.amount))."
        }
    }
}
