import Foundation
import FinanceCore

// How Stashed writes money. The rules, and why, are in DESIGN.md § Money.
//
// - Every amount is exact. Cents are written whenever there are any, and always on records (a
//   transaction, a balance, a statement). A summary that is a whole number drops the ".00". Nothing
//   is rounded to whole units, so parts shown beside a total always add up to it. Only a chart's
//   axis ticks are rounded (`axisMoney`).
// - A negative amount uses the true minus sign (U+2212), the width of a digit and of
//   the plus sign, so signed columns stay aligned and VoiceOver says "minus".
// - A change is always signed, "+$2,650" or "−$750"; an amount that is not a
//   change has no plus sign.
// - Colour adds to the sign, never replaces it: money in and gains in `gain`, losses in
//   `loss`, expenses neutral (DESIGN.md § Colour).

let minusSign = "\u{2212}"

func currencyDigits(_ code: String) -> Int {
    CurrencyPrecision.digits(code)
}

func parsedMoney(_ text: String, currency: String) -> Decimal? {
    guard let value = parsedDecimal(text), CurrencyPrecision.isExact(value, currency: currency) else { return nil }
    return value
}

/// An amount, exact. `cents: true` always writes the cents, as records do; left out, a whole amount drops
/// them; `false` rounds to whole units and is for axis ticks only.
func money(_ value: Decimal, _ currency: String = "USD", cents: Bool? = nil) -> String {
    var copy = value, whole = Decimal()
    NSDecimalRound(&whole, &copy, 0, .plain)
    let digits = cents ?? (whole != value) ? currencyDigits(currency) : 0
    let text = value.formatted(.currency(code: currency).precision(.fractionLength(digits)))
    return value < 0 ? text.replacingOccurrences(of: "-", with: minusSign) : text
}

/// Never hide a sub-unit or malformed value in a draft or reconciliation.
func evidenceMoney(_ value: Decimal, _ currency: String, signed: Bool = false) -> String {
    guard value.isFinite else { return "Invalid amount" }
    guard CurrencyPrecision.isExact(value, currency: currency) else {
        let raw = NSDecimalNumber(decimal: value).stringValue.replacingOccurrences(of: "-", with: minusSign)
        return (signed && value > 0 ? "+" : "") + raw + " " + currency
    }
    return signed ? signedMoney(value, currency, cents: true) : money(value, currency, cents: true)
}

/// A change: always signed, zero unsigned.
func signedMoney(_ value: Decimal, _ currency: String = "USD", cents: Bool? = nil) -> String {
    (value > 0 ? "+" : value < 0 ? minusSign : "") + money(abs(value), currency, cents: cents)
}

/// A relative change, such as "+5.8%". `fraction` is 0.058 for 5.8%.
func signedPercent(_ fraction: Decimal, digits: Int = 1) -> String {
    let text = abs(fraction).formatted(.percent.precision(.fractionLength(digits)))
    return (fraction > 0 ? "+" : fraction < 0 ? minusSign : "") + text
}

func amountValue(_ amount: Decimal) -> Double { NSDecimalNumber(decimal: amount).doubleValue }

extension SimulatedOdds {
    /// The share as it reads at the start of a line: "~83%", "More than 99%".
    var sentenceText: String { text.prefix(1).uppercased() + text.dropFirst() }
}
