import FinanceCore
import Foundation

extension CardPDF {
    /// Statement dates must be printed on the document or supplied in review. A print date,
    /// payment due date, filename or file creation time does not identify a statement period.
    enum Format {
        private static let namedDay = "(?:" + CardValues.namedDay + "|" + CardValues.reversedNamedDay + ")"
        private static let year = #"(?:,?\s+(?:de\s+)?\d{4}|[/.-]\d{4}|[/-]\d{2})"#
        static let dated = #"(?:\d{4}-\d{2}-\d{2}|\d{1,2}[/-]\d{1,2}(?:[/-](?:\d{4}|\d{2}))?|\d{1,2}\.\d{1,2}\.(?:\d{4}|\d{2})?|"# + namedDay + year + "?)"
        private static let fullDate = #"(?:\d{4}-\d{2}-\d{2}|\d{1,2}[/-]\d{1,2}[/-](?:\d{4}|\d{2})|\d{1,2}\.\d{1,2}\.(?:\d{4}|\d{2})|"# + namedDay + year + ")"
        private static let periodLabel = #"(?:(?:statement|billing)\s+(?:period|cycle|dates?)|opening\s*/\s*closing\s+dates?|for the (?:statement )?period(?: of)?|period\s+covered|(?:abrechnungs|auszugs)?zeitraum(?:\s+vom)?|kontoauszug\s+vom|p[ée]riode(?:\s+(?:du|van))?|per[ií]odo(?:\s+(?:del|dal|de))?|vom|du|del|dal|van|de)"#
        private static let between = #"\s*(?:to|through|thru|until|bis|au|al|a|t/m|tot(?: en met)?|at[ée]|[-–—])\s*"#
        private static let period = regex("^(?:" + periodLabel + #"\s*[:]?\s*)?("# + dated + ")" + between + "(" + fullDate + ")$")
        private static let singleMonthPeriod = regex("^(?:" + periodLabel + #"\s*[:]?\s*)?("# + CardValues.monthName + #")\s+(\d{1,2})"# + between + #"(\d{1,2}),?\s+(\d{4})$"#)
        private static let end = regex(#"^(?:statement (?:closing|end|ending) date|closing date|statement date|billing cycle end(?:ing)?|statement ending|(?:statement )?period ending|as of statement date|auszugsdatum|abschlussdatum|kontoauszug vom|date d['’]arr[êe]t[ée]|fecha de (?:cierre|corte)|data (?:di )?chiusura|afsluitdatum|data de (?:fecho|fechamento))\s*[:.-]?\s*("# + fullDate + ")$")
        private static let openingLabel = #"(?:previous (?:statement )?balance|opening balance|beginning balance|starting balance|balance (?:brought|carried) forward|alter (?:kontostand|saldo)|saldo alt|anfangssaldo|ancien solde|solde (?:pr[ée]c[ée]dent|initial|d['’]ouverture)|saldo (?:inicial|anterior|iniziale|precedente|di apertura)|beginsaldo|vorig saldo|oud saldo)"#
        private static let closingLabel = #"(?:new balance(?: total)?|(?:statement|closing|ending|final) balance|neuer (?:kontostand|saldo)|saldo neu|endsaldo|schlusssaldo|nouveau solde|solde (?:final|de cl[ôo]ture)|saldo (?:final|actual|finale|di chiusura|atual)|eindsaldo|nieuw saldo)"#
        private static let balanceDate = #"(?:\s+(?:(?:as of|on|at|vom|am|per|au|du|al|del|op|em)\s+)?("# + fullDate + "))?"
        private static let closing = regex("^" + closingLabel + balanceDate + #"\s*:?\s*("# + CardPDF.moneyToken + ")$")
        private static let opening = regex("^" + openingLabel + balanceDate + #"\s*:?\s*("# + CardPDF.moneyToken + ")$")
        private static let closingRow = regex("^(" + dated + #")\s+"# + closingLabel + #"\s*:?\s*("# + CardPDF.moneyToken + ")$")
        private static let openingRow = regex("^(" + dated + #")\s+"# + openingLabel + #"\s*:?\s*("# + CardPDF.moneyToken + ")$")
        private static let suffix = regex(#"^(?:account|card)(?:\s+(?:number|no\.?|#))?\s*[:#]?\s*(?:(?:ending\s+(?:in|with)|last\s+(?:four|4)(?:\s+digits)?)\s*[:.]?\s*|(?:[Xx*•●·.\-]\s*){3,})([0-9]{4})$"#)

        static func accountSuffix(_ text: String) -> String? { CardPDF.groups(suffix, in: text)?[1] }

        static func closingFields(_ text: String) -> [String]? { CardPDF.groups(closing, in: text) ?? CardPDF.groups(closingRow, in: text) }
        static func openingFields(_ text: String) -> [String]? { CardPDF.groups(opening, in: text) ?? CardPDF.groups(openingRow, in: text) }

        /// A printed statement period, before either date is read in the document's day/month order.
        static func periodText(_ text: String) -> (start: String?, end: String)? {
            if let f = CardPDF.groups(period, in: text) { return (f[1], f[2]) }
            if let f = CardPDF.groups(singleMonthPeriod, in: text) { return (f[1] + " " + f[2] + " " + f[4], f[1] + " " + f[3] + " " + f[4]) }
            if let f = CardPDF.groups(end, in: text) { return (nil, f[1]) }
            return nil
        }

        static func periodDays(_ text: String, anchor: Date, order: DateOrder = .monthFirst) -> (start: Date?, end: Date)? {
            guard let printed = periodText(text), let last = CardValues.date(printed.end, end: anchor, order: order) else { return nil }
            return (printed.start.flatMap { CardValues.date($0, end: last, order: order) }, last)
        }

        static func accountKind(_ key: String) -> AccountKind? {
            // Short headings describe the statement, while disclosures and line items may name other accounts.
            guard key.utf8.count <= 85, key.first?.isNumber != true else { return nil }
            if key.contains("credit card statement") || key == "credit card account" || key.hasPrefix("credit limit ") { return .credit }
            if key.contains("checking statement") || key.contains("checking account statement") || key.hasSuffix(" checking") || key.hasSuffix(" checking account") || key == "checking" { return .checking }
            if key.contains("savings statement") || key.contains("savings account statement") || key.hasSuffix(" savings") || key.hasSuffix(" savings account") || key == "savings" { return .savings }
            return nil
        }

        static func noActivity(_ key: String) -> Bool {
            ["no transactions", "no activity", "no transactions this period", "no transactions during this period",
             "no activity this statement period", "no transactions this statement period", "no transaction activity this period",
             "there were no transactions during this statement period", "there were no transactions for this statement period",
             "there was no activity on your account this statement period"].contains(key)
        }

        static func section(_ key: String) -> String? {
            switch key {
            case "purchases", "purchase activity", "purchases and adjustments", "fees charged", "interest charged", "withdrawals", "withdrawals and other debits", "withdrawals and debits", "debits", "checks paid", "checks", "electronic withdrawals", "atm withdrawals", "debit card purchases", "other withdrawals", "electronic debits", "debit card and atm transactions": "charge"
            case "deposits", "deposits and other credits", "deposits and credits", "deposits and additions", "deposits and other additions", "electronic deposits", "other deposits", "additions": "deposit"
            case "payments", "payment activity": "payment"
            case "credits", "credits and refunds", "payments and other credits", "payments and credits", "payments and adjustments": "credit"
            default: nil
            }
        }
        private static func regex(_ pattern: String) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }
    }
}
