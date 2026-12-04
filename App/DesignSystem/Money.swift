import Foundation

// How Stashed writes money. The rules, and why, are in DESIGN.md § Money.
//
// - Records (a transaction, a balance, a statement) show exact amounts with cents.
//   Summaries (a month's spending, a budget, a chart label) show whole units.
// - A negative amount uses the true minus sign (U+2212), the width of a digit and of
//   the plus sign, so signed columns stay aligned and VoiceOver says "minus".
// - A change is always signed, "+$2,650" or "−$750"; an amount that is not a
//   change has no plus sign.
// - Colour adds to the sign, never replaces it: money in and gains in `gain`, losses in
//   `loss`, expenses neutral (DESIGN.md § Colour).

let minusSign = "\u{2212}"

func currencyDigits(_ code: String) -> Int {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = code
    return formatter.maximumFractionDigits
}

/// An amount. `cents: true` for records, `false` (the default) for summaries.
func money(_ value: Decimal, _ currency: String = "USD", cents: Bool = false) -> String {
    let digits = cents ? currencyDigits(currency) : 0
    let text = value.formatted(.currency(code: currency).precision(.fractionLength(digits)))
    return value < 0 ? text.replacingOccurrences(of: "-", with: minusSign) : text
}

/// A change: always signed, zero unsigned.
func signedMoney(_ value: Decimal, _ currency: String = "USD", cents: Bool = false) -> String {
    (value > 0 ? "+" : value < 0 ? minusSign : "") + money(abs(value), currency, cents: cents)
}

/// A relative change, such as "+5.8%". `fraction` is 0.058 for 5.8%.
func signedPercent(_ fraction: Decimal, digits: Int = 1) -> String {
    let text = abs(fraction).formatted(.percent.precision(.fractionLength(digits)))
    return (fraction > 0 ? "+" : fraction < 0 ? minusSign : "") + text
}

func amountValue(_ amount: Decimal) -> Double { NSDecimalNumber(decimal: amount).doubleValue }
