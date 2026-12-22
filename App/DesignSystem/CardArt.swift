import SwiftUI

/// A small drawn payment card, one colour for each issuer. It carries no logo and copies no real card.
struct CardArt: View {
    let issuer: String
    var width: CGFloat = 56

    private var tint: Color {
        // Adding up the letters keeps an issuer's colour the same on every launch, which `hashValue` doesn't.
        Color.series(issuer.unicodeScalars.reduce(0) { $0 + Int($1.value) })
    }

    var body: some View {
        let height = width * 0.63
        RoundedRectangle(cornerRadius: width * 0.1, style: .continuous).fill(tint)
            .overlay {
                Ridge(points: [(0, 0.80), (0.35, 0.48), (0.65, 0.70), (1, 0.30)]).fill(.white.opacity(0.14))
            }
            .overlay {
                Ridge(points: [(0, 0.95), (0.40, 0.74), (0.72, 0.92), (1, 0.62)]).fill(.black.opacity(0.14))
            }
            .overlay(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: width * 0.03, style: .continuous).fill(.white.opacity(0.72))
                    .frame(width: width * 0.17, height: width * 0.13).padding(.leading, width * 0.11).padding(.top, width * 0.15)
            }
            .clipShape(RoundedRectangle(cornerRadius: width * 0.1, style: .continuous))
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}
