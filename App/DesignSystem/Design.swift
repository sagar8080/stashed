import AppKit
import SwiftUI
import FinanceCore

enum Ink {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                    green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let day = color(light), night = color(dark)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day
        })
    }
    static let background = adaptive(0xF7F8FA, 0x171B18)
    static let surface = adaptive(0xFFFFFF, 0x232923)
    static let text = adaptive(0x1E2128, 0xECF1EA)
    static let secondary = adaptive(0x585F6D, 0xBAC4B9)
    static let muted = adaptive(0x606673, 0xA5AFA6)
    static let line = adaptive(0xDDE0E5, 0x384138)
    static let forest = adaptive(0x276C55, 0xB2DAB8)
    static let selection = adaptive(0xE8EBF4, 0x304832)
    static let mint = adaptive(0xE9F1ED, 0x304634)
    static let rose = adaptive(0xF6EFED, 0x473427)
    static let rust = adaptive(0xA04E40, 0xE4B395)
    static let lilac = adaptive(0xEFF0F7, 0x3A3348)
    static let purple = adaptive(0x525E91, 0xD2BADF)

}

func currencyDigits(_ code: String) -> Int {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = code
    return formatter.maximumFractionDigits
}

func money(_ value: Decimal, _ currency: String = "USD", cents: Bool = false) -> String {
    let digits = cents ? currencyDigits(currency) : 0
    return value.formatted(.currency(code: currency).precision(.fractionLength(digits)))
}

func amountValue(_ amount: Decimal) -> Double { NSDecimalNumber(decimal: amount).doubleValue }

struct Panel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content().padding(21)
            .background(Ink.surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Ink.line, lineWidth: 1) }
    }
}

struct TileIcon: View {
    let symbol: String
    var tint = Ink.forest
    var fill = Ink.mint
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundStyle(tint).frame(width: size, height: size)
            .background(fill, in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

struct PanelHeading: View {
    var title: String
    var action: (() -> Void)? = nil
    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .semibold))
            Spacer()
            if let action {
                Button(action: action) { Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                    .frame(width: 23, height: 23).foregroundStyle(Ink.secondary)
                    .background(Ink.background, in: Circle()) }
                .buttonStyle(.plain).accessibilityLabel("Open \(title)")
            }
        }
    }
}

func categorySymbol(_ category: String) -> String {
    switch category.lowercased() {
    case "housing", "rent": "house"
    case "groceries": "basket"
    case "dining", "restaurants": "fork.knife"
    case "shopping": "bag"
    case "income", "salary": "banknote"
    case "transport", "transportation": "tram"
    case "entertainment", "subscriptions": "play.rectangle"
    case "utilities", "bills": "bolt"
    case "transfer", "credit card payment": "arrow.left.arrow.right"
    default: "square.grid.2x2"
    }
}

struct EmptyMessage: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Ink.forest)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 28).accessibilityElement(children: .combine)
    }
}
