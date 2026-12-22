import Charts
import SwiftUI

/// What a chart says at one place along its horizontal axis.
struct ChartStop<X: Plottable> {
    struct Line {
        let name: String
        let value: String
        let color: Color
        /// Where to put a dot, when the mark is a line.
        var y: Double?
    }
    let x: X
    let title: String
    let lines: [Line]
}

/// The nearest stop's exact figures beside the pointer. Resting on a chart only reads it;
/// clicking and dragging stay with the chart.
private struct ReadoutModifier<X: Plottable>: ViewModifier {
    let stops: [ChartStop<X>]
    @State private var pointer: CGPoint?
    @Environment(\.readoutPreview) private var preview

    func body(content: Content) -> some View {
        content
            .chartOverlay { proxy in
                GeometryReader { box in
                    if let pointer = pointer ?? preview, let anchor = proxy.plotFrame {
                        let plot = box[anchor]
                        if plot.insetBy(dx: -Space.x1, dy: 0).contains(pointer), let hit = nearest(pointer.x - plot.minX, proxy) {
                            draw(hit.stop, at: hit.x, plot: plot, proxy: proxy)
                        }
                    }
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let point): pointer = point
                case .ended: pointer = nil
                }
            }
    }

    private func nearest(_ x: CGFloat, _ proxy: ChartProxy) -> (stop: ChartStop<X>, x: CGFloat)? {
        stops.compactMap { stop in proxy.position(forX: stop.x).map { (stop: stop, x: $0) } }
            .min { abs($0.x - x) < abs($1.x - x) }
    }

    private func draw(_ stop: ChartStop<X>, at x: CGFloat, plot: CGRect, proxy: ChartProxy) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(PS.ink.opacity(0.28)).frame(width: Metrics.hairline, height: plot.height)
                .offset(x: plot.minX + x, y: plot.minY)
            ForEach(stop.lines.indices, id: \.self) { index in
                if let value = stop.lines[index].y, let y = proxy.position(forY: value) {
                    Circle().fill(stop.lines[index].color).stroke(PS.panel, lineWidth: 2).frame(width: 10, height: 10)
                        .position(x: plot.minX + x, y: plot.minY + y)
                }
            }
            let right = x < plot.width / 2
            card(stop)
                .frame(width: right ? plot.width - x : max(0, x - Space.x3), alignment: right ? .leading : .trailing)
                .offset(x: plot.minX + (right ? x + Space.x3 : 0), y: plot.minY + Space.x1)
        }
    }

    private func card(_ stop: ChartStop<X>) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Text(stop.title).font(.role(.caption)).foregroundStyle(PS.secondary)
            Grid(alignment: .leading, horizontalSpacing: Space.x2, verticalSpacing: 2) {
                ForEach(stop.lines.indices, id: \.self) { index in
                    let line = stop.lines[index]
                    GridRow {
                        Circle().fill(line.color).frame(width: 7, height: 7)
                        Text(line.name).font(.role(.caption)).foregroundStyle(PS.secondary)
                        Text(line.value).font(.role(.amountStrong)).foregroundStyle(PS.ink).gridColumnAlignment(.trailing)
                    }
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, Space.x3).padding(.vertical, Space.x2)
        .background(PS.panel, in: RoundedRectangle(cornerRadius: Radius.element, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.element, style: .continuous).strokeBorder(PS.ink.opacity(0.14)))
        .shadow(color: PS.lift.opacity(0.18), radius: 10, y: 4)
    }
}

extension EnvironmentValues {
    /// Stands in for the pointer where there is none, as in a rendered preview.
    @Entry var readoutPreview: CGPoint?
}

extension View {
    /// Shows the exact figures under the pointer. Apply it to the `Chart` itself.
    func chartReadout<X: Plottable>(_ stops: [ChartStop<X>]) -> some View { modifier(ReadoutModifier(stops: stops)) }
}
