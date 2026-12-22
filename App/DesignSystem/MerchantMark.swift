import FinanceCore
import SwiftUI

/// A merchant's initials in its category's colour, with the category's symbol at the corner, so a list of
/// charges can be scanned by who as well as by what. Drawn here from the name; nothing is looked up.
struct MerchantMark: View {
    let name: String
    let category: String
    var size: CGFloat = 34
    /// Off where the category has its own column, or the mark is too small to carry its symbol.
    var showsCategory = true

    var body: some View {
        let tint = Color.category(category)
        if name != LedgerOverlay.privateLabel, let initials = MerchantName.initials(name) {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).fill(tint.opacity(0.16))
                .overlay {
                    Text(initials).font(.system(size: size * (initials.count > 1 ? 0.36 : 0.44), weight: .semibold))
                        .foregroundStyle(Color.text).lineLimit(1)
                }
                .overlay(RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).strokeBorder(tint.opacity(0.35)))
                .overlay(alignment: .bottomTrailing) {
                    if showsCategory {
                        CategoryIcon(category: category, size: size * 0.47)
                            .overlay(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous).strokeBorder(PS.panel, lineWidth: 1.5).padding(-1.5))
                            .offset(x: size * 0.12, y: size * 0.12)
                    }
                }
                .frame(width: size, height: size).accessibilityHidden(true)
        } else {
            CategoryIcon(category: category, size: size)
        }
    }
}
