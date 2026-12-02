import SwiftUI

struct FinanceFigure: View {
    let label: String
    let amount: String
    var color = OverviewStyle.ink

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(OverviewStyle.muted)
            Text(amount).font(.system(size: 23, weight: .semibold)).tracking(-0.7).monospacedDigit()
                .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity, alignment: .leading)
         .accessibilityElement(children: .combine)
    }
}

struct FeatureRule: View {
    var body: some View { Rectangle().fill(OverviewStyle.rule).frame(height: 1).accessibilityHidden(true) }
}

struct LedgerLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(OverviewStyle.accent)
    }
}
