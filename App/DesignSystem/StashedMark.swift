import SwiftUI

/// Three offset entries form the Stashed ledger mark. The cutouts stay legible at toolbar sizes.
struct StashedMark: View {
    var body: some View {
        GeometryReader { bounds in
            Canvas { context, size in
                let step = size.width / 28
                for (x, y) in [(9, 7), (7, 12), (5, 17)] {
                    var band = Path()
                    band.move(to: CGPoint(x: CGFloat(x + 2) * step, y: CGFloat(y) * step))
                    band.addLine(to: CGPoint(x: CGFloat(x + 14) * step, y: CGFloat(y) * step))
                    band.addLine(to: CGPoint(x: CGFloat(x + 12) * step, y: CGFloat(y + 3) * step))
                    band.addLine(to: CGPoint(x: CGFloat(x) * step, y: CGFloat(y + 3) * step))
                    band.closeSubpath()
                    context.fill(band, with: .color(.white))
                }
            }.background(OverviewStyle.ink, in: RoundedRectangle(cornerRadius: bounds.size.width * 0.23, style: .continuous))
        }
        .accessibilityHidden(true)
    }
}
