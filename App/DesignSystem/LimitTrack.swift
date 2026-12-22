import SwiftUI

/// A slider laid over the person's own figures. Each bar is how many of them fall at that point, and the
/// ones the limit catches are in the accent, so moving it shows what it would do.
struct LimitTrack: View {
    let label: String
    /// The limits offered, smallest first. The slider moves between them in equal steps.
    let steps: [Decimal]
    let marks: [Decimal]
    /// True when the limit catches what is under it.
    var below = false
    let identifier: String
    /// The limit in words, for VoiceOver.
    let spoken: String
    @Binding var value: Decimal

    private var position: Int { steps.lastIndex { $0 <= value } ?? 0 }

    /// The marks between each limit and the next. The first and last take what is beyond them.
    private var counts: [Int] {
        var counts = Array(repeating: 0, count: max(1, steps.count - 1))
        for mark in marks { counts[min(counts.count - 1, max(0, (steps.lastIndex { $0 <= mark } ?? 0)))] += 1 }
        return counts
    }

    var body: some View {
        VStack(spacing: Space.half) {
            Canvas { context, size in
                let counts = counts, most = counts.max() ?? 0, width = size.width / CGFloat(counts.count)
                for (index, count) in counts.enumerated() {
                    let caught = below ? index < position : index >= position
                    // A square root keeps one large charge visible beside forty small ones.
                    let height = count == 0 ? 1 : max(3, size.height * (Double(count) / Double(max(most, 1))).squareRoot())
                    let bar = CGRect(x: CGFloat(index) * width + 1, y: size.height - height, width: max(1, width - 2), height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: min(2, height / 2)),
                                 with: .color(count == 0 ? Color.rule : caught ? Color.accent : Color.dataContext))
                }
            }
            .frame(height: marks.isEmpty ? 1 : 30).padding(.horizontal, 9).accessibilityHidden(true)
            Slider(value: Binding(get: { Double(position) }, set: { value = steps[min(steps.count - 1, max(0, Int($0.rounded())))] }),
                   in: 0...Double(max(1, steps.count - 1)))
                .labelsHidden().controlSize(.small)
                .accessibilityLabel(label).accessibilityValue(spoken).accessibilityIdentifier(identifier)
        }
    }
}
