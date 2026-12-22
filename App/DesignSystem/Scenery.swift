import SwiftUI

/// The places Stashed draws. Each belongs to one part of the app and is used only there.
enum Scenery: CaseIterable, Sendable {
    /// Goals: a balloon over a lake at dusk.
    case lake
    /// Budgets: terraced fields in the morning.
    case terraces
    /// Accounts and the locked workspace: a harbour at night.
    case harbour
    /// Cards: a coast road at sunset.
    case road
    /// Investments: a ridge above the clouds.
    case summit
}

/// An original landscape drawn in layers, so it stays sharp at any size. The nearer a layer is, the further it
/// moves with the pointer. It holds still otherwise: nothing loops, and Reduce Motion stops the pointer effect.
struct SceneryView: View {
    let scene: Scenery
    /// How high the balloon has climbed, from 0 to 1. Only the lake has one.
    var progress: Double = 0.62
    /// A small picture leaves out stars, birds and other marks too fine to read.
    var compact = false
    @State private var pointer = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    /// How far a layer reaches past the frame, so its edge never shows as it moves.
    private static let bleed: CGFloat = 14

    var body: some View {
        let layers = scene.layers(progress: min(1, max(0, progress)), compact: compact)
        ZStack {
            ForEach(layers.indices, id: \.self) { index in
                let layer = layers[index]
                Canvas(rendersAsynchronously: false) { context, size in
                    context.translateBy(x: Self.bleed, y: Self.bleed)
                    var stage = SceneryStage(context: context, size: CGSize(width: size.width - 2 * Self.bleed, height: size.height - 2 * Self.bleed),
                                             bleed: Self.bleed)
                    layer.draw(&stage)
                }
                .padding(-Self.bleed)
                .offset(x: -pointer.width * layer.depth * Self.bleed, y: -pointer.height * layer.depth * Self.bleed * 0.5)
            }
            // The same place, a little later in the day.
            if scheme == .dark { Color(scenery: 0x0B1030).opacity(0.16) }
        }
        .clipped()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onContinuousHover { phase in
            guard !reduceMotion, !compact, size.width > 0, size.height > 0 else { return }
            withAnimation(.smooth(duration: 0.5)) {
                switch phase {
                case .active(let point): pointer = CGSize(width: point.x / size.width * 2 - 1, height: point.y / size.height * 2 - 1)
                case .ended: pointer = .zero
                }
            }
        }
        .accessibilityHidden(true)
    }
    @State private var size = CGSize.zero
}

struct SceneryLayer {
    /// 0 stays with the sky; 1 is closest.
    let depth: CGFloat
    let draw: (inout SceneryStage) -> Void
}

extension Color {
    /// Paint for the scenes only. Interface colours come from `Palette`.
    fileprivate init(scenery rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}
private func ink(_ rgb: Int, _ opacity: Double = 1) -> Color { Color(scenery: rgb).opacity(opacity) }

/// Repeatable scatter: the same scene has the same stars every time it is drawn.
private struct Scatter {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> CGFloat {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return CGFloat(state >> 11) / CGFloat(UInt64(1) << 53)
    }
    mutating func next(_ low: CGFloat, _ high: CGFloat) -> CGFloat { low + next() * (high - low) }
}

/// The drawing surface. Places are fractions of the frame; `unit` sizes objects so they keep their
/// proportions in a wide banner and in a thumbnail.
struct SceneryStage {
    var context: GraphicsContext
    let size: CGSize
    let bleed: CGFloat
    var unit: CGFloat { min(size.height, size.width * 0.75) / 300 }
    func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * size.width, y: y * size.height) }
    private var full: CGRect { CGRect(origin: .zero, size: size).insetBy(dx: -bleed, dy: -bleed) }

    // MARK: Sky and light

    func sky(_ stops: [(Int, CGFloat)]) {
        context.fill(Path(full), with: .linearGradient(Gradient(stops: stops.map { .init(color: ink($0.0), location: $0.1) }),
                                                       startPoint: .zero, endPoint: at(0, 1)))
    }

    func glow(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, _ color: Int, _ opacity: Double) {
        let centre = at(x, y), r = radius * unit
        context.fill(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r)),
                     with: .radialGradient(Gradient(stops: [(1, 0), (0.62, 0.18), (0.30, 0.40), (0.10, 0.66), (0.025, 0.85), (0, 1)].map { (share: Double, place: CGFloat) in
                         Gradient.Stop(color: ink(color, opacity * share), location: place) }), center: centre, startRadius: 0, endRadius: r))
    }

    func disc(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, _ top: Int, _ bottom: Int) {
        let centre = at(x, y), r = radius * unit
        context.fill(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: 2 * r, height: 2 * r)),
                     with: .linearGradient(Gradient(colors: [ink(top), ink(bottom)]), startPoint: CGPoint(x: centre.x, y: centre.y - r),
                                           endPoint: CGPoint(x: centre.x, y: centre.y + r)))
    }

    func stars(_ count: Int, below limit: CGFloat, seed: UInt64) {
        var dice = Scatter(seed)
        for _ in 0..<Int(CGFloat(count) * max(1, size.width / max(1, size.height) / 1.4)) {
            let y = dice.next() * dice.next(0.4, 1) * limit
            let r = dice.next(0.35, 1.05) * max(0.8, unit)
            let p = at(dice.next(), y)
            context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)),
                         with: .color(ink(0xFFFFFF, Double(dice.next(0.25, 0.85) * (1 - y / limit * 0.7)))))
        }
    }

    func sparkle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        let c = at(x, y), r = radius * unit, w = r * 0.14
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        for (corner, end) in [((w, -w), (r * 0.72, 0)), ((w, w), (0, r)), ((-w, w), (-r * 0.72, 0)), ((-w, -w), (0, -r))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            path.addQuadCurve(to: CGPoint(x: c.x + end.0, y: c.y + end.1), control: CGPoint(x: c.x + corner.0, y: c.y + corner.1))
        }
        context.fill(path, with: .color(ink(0xFFF3D6)))
    }

    /// Long, thin cloud streaks near the horizon.
    func streaks(_ items: [(x: CGFloat, y: CGFloat, w: CGFloat)], _ color: Int, _ opacity: Double) {
        for item in items {
            let p = at(item.x, item.y), w = item.w * size.width, h = 2.6 * unit
            var path = Path()
            path.move(to: CGPoint(x: p.x - w / 2, y: p.y))
            path.addQuadCurve(to: CGPoint(x: p.x + w / 2, y: p.y), control: CGPoint(x: p.x - w * 0.1, y: p.y - h * 2))
            path.addQuadCurve(to: CGPoint(x: p.x - w / 2, y: p.y), control: CGPoint(x: p.x + w * 0.1, y: p.y + h * 0.6))
            context.fill(path, with: .color(ink(color, opacity)))
        }
    }

    /// A flat-bottomed cloud built from circles.
    func cloud(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ top: Int, _ bottom: Int, _ opacity: Double = 1) {
        let p = at(x, y), w = width * unit
        var path = Path(roundedRect: CGRect(x: p.x - w / 2, y: p.y - w * 0.13, width: w, height: w * 0.13), cornerRadius: w * 0.065)
        for (dx, r) in [(-0.24, 0.12), (-0.05, 0.19), (0.17, 0.14)] as [(CGFloat, CGFloat)] {
            path = path.union(Path(ellipseIn: CGRect(x: p.x + dx * w - r * w, y: p.y - w * 0.09 - r * w, width: 2 * r * w, height: 2 * r * w)
                .intersection(CGRect(x: p.x - w, y: p.y - w, width: 2 * w, height: w))))
        }
        context.fill(path, with: .linearGradient(Gradient(colors: [ink(top, opacity), ink(bottom, opacity)]),
                                                 startPoint: CGPoint(x: p.x, y: p.y - w * 0.28), endPoint: p))
    }

    // MARK: Land

    /// The skyline through a few points, eased between them, with an optional rough edge for distant trees and rock.
    func skyline(_ points: [(CGFloat, CGFloat)], rough: CGFloat = 0, seed: UInt64 = 1) -> [CGPoint] {
        var dice = Scatter(seed)
        let p = points.map { at($0.0, $0.1) }
        guard p.count > 1 else { return p }
        var out: [CGPoint] = []
        for i in 0..<(p.count - 1) {
            let a = p[max(0, i - 1)], b = p[i], c = p[i + 1], d = p[min(p.count - 1, i + 2)]
            let steps = max(6, Int(abs(c.x - b.x) / max(2.2, 3.2 * unit)))
            for s in 0..<steps {
                let t = CGFloat(s) / CGFloat(steps), t2 = t * t, t3 = t2 * t
                func ease(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
                }
                out.append(CGPoint(x: b.x + (c.x - b.x) * t, y: ease(a.y, b.y, c.y, d.y) + (rough > 0 ? dice.next(-1, 1) * rough * unit : 0)))
            }
        }
        out.append(p[p.count - 1])
        return out
    }

    /// Land from a skyline down to the bottom of the frame, or to `floor`.
    func land(_ line: [CGPoint], _ top: Int, _ bottom: Int, floor: CGFloat = 1, rim: (Int, Double)? = nil) {
        guard let first = line.first, let last = line.last else { return }
        let base = floor >= 1 ? size.height + bleed : floor * size.height
        var path = Path()
        // Runs past both sides so a moving layer never shows its edge.
        let left = first.x <= 1 ? -bleed : first.x, right = last.x >= size.width - 1 ? size.width + bleed : last.x
        path.move(to: CGPoint(x: left, y: base)); path.addLine(to: CGPoint(x: left, y: first.y))
        path.addLines(line, continuing: true)
        path.addLine(to: CGPoint(x: right, y: last.y)); path.addLine(to: CGPoint(x: right, y: base)); path.closeSubpath()
        let peak = line.map(\.y).min() ?? 0
        context.fill(path, with: .linearGradient(Gradient(colors: [ink(top), ink(bottom)]), startPoint: CGPoint(x: 0, y: peak), endPoint: CGPoint(x: 0, y: base)))
        if let rim {
            var edge = Path(); edge.addLines(line)
            context.stroke(edge, with: .color(ink(rim.0, rim.1)), style: StrokeStyle(lineWidth: 1.1 * unit, lineJoin: .round))
        }
    }

    /// Mist that gathers at the foot of a range.
    func haze(_ from: CGFloat, _ to: CGFloat, _ color: Int, _ opacity: Double) {
        context.fill(Path(CGRect(x: -bleed, y: from * size.height, width: size.width + 2 * bleed, height: (to - from) * size.height)),
                     with: .linearGradient(Gradient(colors: [ink(color, 0), ink(color, opacity)]), startPoint: at(0, from), endPoint: at(0, to)))
    }

    func pine(_ foot: CGPoint, _ height: CGFloat, _ color: Color, seed: UInt64) {
        var dice = Scatter(seed)
        let tiers = 6
        var left: [CGPoint] = [], right: [CGPoint] = []
        for tier in 1...tiers {
            let t = CGFloat(tier) / CGFloat(tiers), y = foot.y - height * (1 - t * 0.93), reach = height * 0.21 * t
            left.append(CGPoint(x: foot.x - reach * dice.next(0.85, 1.12), y: y)); left.append(CGPoint(x: foot.x - reach * 0.52, y: y - height * 0.028))
            right.append(CGPoint(x: foot.x + reach * dice.next(0.85, 1.12), y: y)); right.append(CGPoint(x: foot.x + reach * 0.52, y: y - height * 0.028))
        }
        var path = Path()
        path.move(to: CGPoint(x: foot.x, y: foot.y - height))
        path.addLines(right.dropLast(), continuing: true)
        path.addLine(to: CGPoint(x: foot.x + height * 0.02, y: foot.y - height * 0.07)); path.addLine(to: CGPoint(x: foot.x + height * 0.02, y: foot.y + height * 0.05))
        path.addLine(to: CGPoint(x: foot.x - height * 0.02, y: foot.y + height * 0.05)); path.addLine(to: CGPoint(x: foot.x - height * 0.02, y: foot.y - height * 0.07))
        path.addLines(left.dropLast().reversed(), continuing: true)
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    /// Pines standing along a skyline between two places.
    func pines(on line: [CGPoint], from: CGFloat, to: CGFloat, count: Int, height: ClosedRange<CGFloat>, _ color: Int, seed: UInt64) {
        var dice = Scatter(seed)
        for i in 0..<count {
            let x = (from + (to - from) * (CGFloat(i) + dice.next(0.1, 0.9)) / CGFloat(count)) * size.width
            guard let foot = line.min(by: { abs($0.x - x) < abs($1.x - x) }) else { continue }
            pine(CGPoint(x: x, y: foot.y + 3 * unit), dice.next(height.lowerBound, height.upperBound) * unit, ink(color), seed: seed &+ UInt64(i) &* 7919)
        }
    }

    // MARK: Water

    func water(_ horizon: CGFloat, _ stops: [(Int, CGFloat)]) {
        context.fill(Path(CGRect(x: -bleed, y: horizon * size.height, width: size.width + 2 * bleed, height: (1 - horizon) * size.height + bleed)),
                     with: .linearGradient(Gradient(stops: stops.map { .init(color: ink($0.0), location: $0.1) }), startPoint: at(0, horizon), endPoint: at(0, 1)))
    }

    /// Short strokes of light on water, longer and further apart towards the viewer.
    func glints(_ horizon: CGFloat, count: Int, around x: CGFloat? = nil, _ colors: [Int], _ opacity: Double, seed: UInt64) {
        var dice = Scatter(seed)
        for _ in 0..<count {
            let t = dice.next(), y = horizon + 0.02 + t * (1 - horizon)
            let spread = 0.03 + t * 0.09
            let place = x.map { $0 + dice.next(-spread, spread) } ?? dice.next()
            let w = (5 + 20 * t) * dice.next(0.5, 1.2) * unit, h = (1 + 1.5 * t) * unit, p = at(place, y)
            context.fill(Path(roundedRect: CGRect(x: p.x - w / 2, y: p.y, width: w, height: h), cornerRadius: h / 2),
                         with: .color(ink(colors[Int(dice.next() * CGFloat(colors.count)) % colors.count], opacity * Double(dice.next(0.5, 1)))))
        }
    }

    // MARK: Things

    func balloon(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ stripes: (Int, Int), shade: Int) {
        let c = at(x, y), r = radius * unit
        // Half the envelope's width, from the crown (0) to the mouth (1).
        func half(_ t: CGFloat) -> CGFloat {
            t < 0.46 ? r * sqrt(max(0, 1 - pow((0.46 - t) / 0.46, 2))) : r * (1 - 0.80 * pow((t - 0.46) / 0.54, 1.75))
        }
        let height = 2.3 * r, top = c.y - r
        func edge(_ k: CGFloat, _ t: CGFloat) -> CGPoint { CGPoint(x: c.x + half(t) * k, y: top + height * t + (1 - k * k) * r * 0.07 * t) }
        let steps = stride(from: CGFloat(0), through: 1, by: 0.04)
        let seams: [CGFloat] = [-1, -0.80, -0.48, -0.16, 0.16, 0.48, 0.80, 1]
        for i in 0..<(seams.count - 1) {
            var gore = Path()
            gore.addLines(steps.map { edge(seams[i], $0) } + steps.reversed().map { edge(seams[i + 1], $0) })
            gore.closeSubpath()
            context.fill(gore, with: .color(ink(i % 2 == 0 ? stripes.0 : stripes.1)))
        }
        var envelope = Path()
        envelope.addLines(steps.map { edge(-1, $0) } + steps.reversed().map { edge(1, $0) })
        envelope.closeSubpath()
        // Light from the upper left, shade on the far side.
        context.fill(envelope, with: .linearGradient(Gradient(stops: [.init(color: ink(0xFFFFFF, 0.20), location: 0), .init(color: ink(0xFFFFFF, 0), location: 0.4),
                                                                      .init(color: ink(shade, 0.42), location: 1)]),
                                                     startPoint: CGPoint(x: c.x - r, y: top), endPoint: CGPoint(x: c.x + r, y: top + height * 0.8)))
        let mouth = top + height, w = half(1)
        context.fill(Path(roundedRect: CGRect(x: c.x - w, y: mouth - r * 0.05, width: 2 * w, height: r * 0.15), cornerRadius: r * 0.04), with: .color(ink(shade)))
        var ropes = Path()
        for k in [-1, 1] as [CGFloat] { ropes.move(to: CGPoint(x: c.x + k * w * 0.85, y: mouth + r * 0.1)); ropes.addLine(to: CGPoint(x: c.x + k * r * 0.13, y: mouth + r * 0.42)) }
        context.stroke(ropes, with: .color(ink(0x3A2438)), lineWidth: max(0.5, r * 0.026))
        context.fill(Path(roundedRect: CGRect(x: c.x - r * 0.15, y: mouth + r * 0.40, width: r * 0.30, height: r * 0.23), cornerRadius: r * 0.05), with: .color(ink(0x3A2438)))
        context.fill(Path(CGRect(x: c.x - r * 0.15, y: mouth + r * 0.44, width: r * 0.30, height: r * 0.045)), with: .color(ink(0xE8A860)))
    }

    func sailboat(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, sail: (Int, Int), hull: Int) {
        let p = at(x, y), h = height * unit
        func shape(_ points: [(CGFloat, CGFloat)], _ color: Color) {
            var path = Path(); path.addLines(points.map { CGPoint(x: p.x + $0.0 * h, y: p.y + $0.1 * h) }); path.closeSubpath()
            context.fill(path, with: .color(color))
        }
        shape([(-0.05, -1), (-0.05, -0.17), (-0.40, -0.17)], ink(sail.0))
        shape([(0.0, -0.84), (0.34, -0.17), (0.0, -0.17)], ink(sail.1))
        shape([(-0.50, -0.11), (0.50, -0.11), (0.34, 0.05), (-0.34, 0.05)], ink(hull))
        context.fill(Path(roundedRect: CGRect(x: p.x - 0.42 * h, y: p.y + 0.10 * h, width: 0.84 * h, height: 0.045 * h), cornerRadius: 0.02 * h), with: .color(ink(hull, 0.35)))
    }

    func birds(_ places: [(CGFloat, CGFloat, CGFloat)], _ color: Int) {
        for (x, y, s) in places {
            let p = at(x, y), w = s * unit
            var path = Path()
            path.move(to: CGPoint(x: p.x - w, y: p.y - w * 0.30))
            path.addQuadCurve(to: p, control: CGPoint(x: p.x - w * 0.35, y: p.y - w * 0.45))
            path.addQuadCurve(to: CGPoint(x: p.x + w, y: p.y - w * 0.38), control: CGPoint(x: p.x + w * 0.35, y: p.y - w * 0.55))
            context.stroke(path, with: .color(ink(color, 0.85)), style: StrokeStyle(lineWidth: max(0.7, 1.5 * unit), lineCap: .round))
        }
    }

    func house(_ foot: CGPoint, _ width: CGFloat, _ height: CGFloat, wall: Int, side: Int, roof: Int, light: Int, lit: Int = 2) {
        let w = width * unit, h = height * unit
        context.fill(Path(CGRect(x: foot.x, y: foot.y - h, width: w, height: h + 6 * unit)),
                     with: .linearGradient(Gradient(colors: [ink(wall), ink(side)]), startPoint: CGPoint(x: foot.x, y: 0), endPoint: CGPoint(x: foot.x + w, y: 0)))
        var top = Path()
        top.addLines([CGPoint(x: foot.x - w * 0.09, y: foot.y - h), CGPoint(x: foot.x + w * 0.5, y: foot.y - h - w * 0.52), CGPoint(x: foot.x + w * 1.09, y: foot.y - h)])
        top.closeSubpath()
        context.fill(top, with: .color(ink(roof)))
        for row in 0..<max(1, Int(h / (w * 0.62))) {
            for column in 0..<2 {
                let on = (row * 2 + column) % 3 < lit
                context.fill(Path(roundedRect: CGRect(x: foot.x + w * (column == 0 ? 0.18 : 0.58), y: foot.y - h + w * (0.18 + CGFloat(row) * 0.58), width: w * 0.24, height: w * 0.30),
                                  cornerRadius: w * 0.03), with: .color(on ? ink(light) : ink(roof, 0.6)))
            }
        }
    }

    func fillPath(_ points: [CGPoint], _ color: Color) {
        var path = Path(); path.addLines(points); path.closeSubpath()
        context.fill(path, with: .color(color))
    }
}

private extension Path {
    /// Adds the points to the current line instead of starting a new one.
    mutating func addLines(_ points: some Sequence<CGPoint>, continuing: Bool) { for point in points { addLine(to: point) } }
}

// MARK: - The scenes

extension Scenery {
    fileprivate func layers(progress: Double, compact: Bool) -> [SceneryLayer] {
        switch self {
        case .lake: Self.lake(progress, compact)
        case .terraces: Self.terraces(compact)
        case .harbour: Self.harbour(compact)
        case .road: Self.road(compact)
        case .summit: Self.summit(compact)
        }
    }

    private static func lake(_ progress: Double, _ compact: Bool) -> [SceneryLayer] {
        [
            SceneryLayer(depth: 0) { s in
                s.sky([(0x17183F, 0), (0x2C2C66, 0.28), (0x5A4590, 0.50), (0xB56A96, 0.64), (0xF7A987, 0.76), (0xF7A987, 1)])
                if !compact { s.stars(90, below: 0.52, seed: 11); s.sparkle(0.57, 0.15, 8); s.sparkle(0.93, 0.26, 9) }
                s.glow(0.62, 0.70, radius: 190, 0xFFD79A, 0.75)
                s.disc(0.62, 0.665, radius: 34, 0xFFF4C9, 0xFFD98F)
                s.streaks([(0.46, 0.55, 0.13), (0.80, 0.585, 0.18), (0.25, 0.60, 0.16), (0.70, 0.52, 0.07)], 0xFFC9A8, 0.5)
            },
            SceneryLayer(depth: 0.12) { s in
                s.land(s.skyline([(0.24, 0.755), (0.34, 0.68), (0.42, 0.655), (0.50, 0.595), (0.57, 0.62), (0.64, 0.70), (0.72, 0.755)], rough: 1.3, seed: 3), 0xC77F98, 0xD98E92, floor: 0.77)
                s.land(s.skyline([(0.62, 0.765), (0.72, 0.68), (0.80, 0.645), (0.88, 0.67), (1, 0.63)], rough: 1.2, seed: 8), 0x8E639F, 0xA9739F, floor: 0.77)
                s.land(s.skyline([(0, 0.62), (0.10, 0.655), (0.22, 0.66), (0.32, 0.70), (0.42, 0.765)], rough: 1.2, seed: 5), 0x7E5C9E, 0xA26C9D, floor: 0.77)
                s.haze(0.62, 0.77, 0xFFBE96, 0.28)
            },
            SceneryLayer(depth: 0.22) { s in
                s.water(0.765, [(0xFFC697, 0), (0xF39C8D, 0.35), (0xA66A98, 0.78), (0x5E4A8A, 1)])
                s.glints(0.765, count: compact ? 10 : 46, [0xB36F9C, 0x8A66A8, 0xFFE3B8], 0.6, seed: 21)
                s.glints(0.765, count: compact ? 8 : 30, around: 0.62, [0xFFF3CB, 0xFFE0A6], 0.95, seed: 22)
            },
            SceneryLayer(depth: 0.36) { s in
                s.land(s.skyline([(0, 0.545), (0.08, 0.575), (0.17, 0.655), (0.27, 0.735), (0.40, 0.80)]), 0x55509A, 0x403E7E, floor: 0.80, rim: (0xE9A5B4, 0.25))
                s.land(s.skyline([(0.66, 0.80), (0.78, 0.735), (0.88, 0.625), (0.95, 0.585), (1, 0.575)]), 0x574F98, 0x423D7C, floor: 0.80, rim: (0xFFC2A6, 0.35))
                if !compact { s.birds([(0.30, 0.585, 8), (0.335, 0.555, 7), (0.36, 0.60, 6)], 0x33285A) }
            },
            SceneryLayer(depth: 0.45) { s in
                s.sailboat(0.525, 0.865, compact ? 34 : 27, sail: (0xFFF0D4, 0x9A5C85), hull: 0x2A2450)
            },
            SceneryLayer(depth: 0.60) { s in
                // It climbs from the treeline to the open sky.
                let y = 0.60 - 0.34 * CGFloat(progress)
                if !compact { s.balloon(0.70, 0.50, 11, (0xF0735F, 0xFFE9C6), shade: 0x8E3355) }
                s.balloon(0.835, y, compact ? 48 : 33, (0xEE6A5B, 0xFFEBCB), shade: 0x8C2F52)
            },
            SceneryLayer(depth: 0.72) { s in
                let left = s.skyline([(0, 0.72), (0.08, 0.755), (0.18, 0.82), (0.30, 0.885), (0.44, 0.925)])
                s.land(left, 0x36346E, 0x2B2A5E, floor: 0.93)
                let right = s.skyline([(0.62, 0.925), (0.74, 0.875), (0.86, 0.785), (1, 0.70)])
                s.land(right, 0x37336F, 0x2B295D, floor: 0.93)
                s.pines(on: right, from: 0.86, to: 1.0, count: compact ? 3 : 8, height: 24...44, 0x2A2860, seed: 31)
            },
            SceneryLayer(depth: 1) { s in
                let left = s.skyline([(0, 0.84), (0.10, 0.875), (0.22, 0.925), (0.36, 0.985), (0.46, 1.04)])
                s.pines(on: left, from: 0, to: 0.24, count: compact ? 4 : 15, height: 26...58, 0x1C1B46, seed: 41)
                s.land(left, 0x201F4C, 0x18173D)
                let right = s.skyline([(0.56, 1.04), (0.68, 0.98), (0.82, 0.905), (0.92, 0.85), (1, 0.80)])
                s.pines(on: right, from: 0.74, to: 1.01, count: compact ? 5 : 18, height: 30...72, 0x1A1942, seed: 43)
                s.land(right, 0x1E1D49, 0x16153A)
            },
        ]
    }

    private static func terraces(_ compact: Bool) -> [SceneryLayer] {
        [
            SceneryLayer(depth: 0) { s in
                s.sky([(0x0E3A52, 0), (0x1D6076, 0.30), (0x5F9C97, 0.52), (0xF3CE8E, 0.70), (0xFBE0A8, 1)])
                s.glow(0.72, 0.60, radius: 210, 0xFFE9AE, 0.85)
                s.disc(0.72, 0.56, radius: 30, 0xFFFBE3, 0xFFE59B)
                if !compact { s.streaks([(0.50, 0.44, 0.15), (0.90, 0.47, 0.16), (0.62, 0.385, 0.08)], 0xFFF0CB, 0.55) }
            },
            SceneryLayer(depth: 0.10) { s in
                s.cloud(0.90, 0.31, 78, 0xFFF6E0, 0xF6DDB4, 0.80)
                if !compact { s.cloud(0.60, 0.235, 46, 0xF4F0DC, 0xCFE0CF, 0.42) }
                s.land(s.skyline([(0, 0.60), (0.14, 0.545), (0.27, 0.60), (0.40, 0.555), (0.54, 0.61), (0.68, 0.585), (0.82, 0.62), (1, 0.55)], rough: 0.9, seed: 4), 0x6FA39A, 0xB9C99B)
                s.haze(0.56, 0.72, 0xFFE7AE, 0.55)
            },
            SceneryLayer(depth: 0.28) { s in
                s.land(s.skyline([(0, 0.655), (0.18, 0.62), (0.36, 0.665), (0.55, 0.70), (0.76, 0.655), (1, 0.62)]), 0x4F9277, 0x5C9C72, rim: (0xFFF1BC, 0.55))
            },
            SceneryLayer(depth: 0.42) { s in
                // A farm on the shoulder of the hill.
                let foot = s.at(0.80, 0.675), u = s.unit
                s.house(CGPoint(x: foot.x, y: foot.y), 25, 17, wall: 0xFFF3DC, side: 0xE9C79B, roof: 0xC4573F, light: 0x3E6E73, lit: 3)
                s.house(CGPoint(x: foot.x + 27 * u, y: foot.y + 2 * u), 15, 25, wall: 0xF6E2C0, side: 0xDDB487, roof: 0xA9452F, light: 0x3E6E73, lit: 3)
                for (dx, r) in [(-14, 10), (-26, 7.5), (52, 9)] as [(CGFloat, CGFloat)] {
                    s.context.fill(Path(ellipseIn: CGRect(x: foot.x + (dx - r) * u, y: foot.y - r * 1.9 * u, width: 2 * r * u, height: 2.3 * r * u)), with: .color(ink(0x2C6B58)))
                }
            },
            SceneryLayer(depth: 0.62) { s in
                // Each terrace is one band: a lit lip, the crop, and the wall that holds it.
                let bands: [(CGFloat, Int, Int)] = [(0.700, 0x8DBB5C, 0x5E9A56), (0.752, 0xE3BE55, 0xC49A3F), (0.808, 0x6EAA58, 0x418352), (0.868, 0xF0CE68, 0xCB9C40), (0.935, 0x3F8757, 0x25634A)]
                for (index, band) in bands.enumerated() {
                    let sway: CGFloat = index % 2 == 0 ? 0.018 : -0.012, y = band.0
                    let line = s.skyline([(0, y + 0.045), (0.20, y + 0.030 + sway), (0.42, y + 0.012), (0.62, y - sway * 0.6), (0.82, y - 0.020), (1, y - 0.045 + sway)])
                    s.land(line.map { CGPoint(x: $0.x, y: $0.y + 4 * s.unit) }, 0x2F5F4A, 0x2F5F4A)
                    s.land(line, band.1, band.2, rim: (0xFFF6C8, 0.55))
                    guard !compact else { continue }
                    var rows = Path()
                    for offset in [0.013, 0.026] as [CGFloat] { rows.addLines(line.map { CGPoint(x: $0.x, y: $0.y + offset * s.size.height) }) }
                    s.context.stroke(rows, with: .color(ink(0x1D5240, 0.22)), style: StrokeStyle(lineWidth: 1.3 * s.unit, lineCap: .round, dash: [5 * s.unit, 4 * s.unit]))
                }
            },
            SceneryLayer(depth: 1) { s in
                let line = s.skyline([(0, 0.93), (0.14, 0.955), (0.30, 1.0), (0.42, 1.05)])
                s.land(line, 0x174C42, 0x103A35)
                s.pines(on: line, from: 0, to: 0.20, count: compact ? 3 : 7, height: 30...56, 0x123F39, seed: 71)
                let right = s.skyline([(0.78, 1.05), (0.88, 0.985), (1, 0.93)])
                s.land(right, 0x174C42, 0x103A35)
                s.pines(on: right, from: 0.90, to: 1.0, count: compact ? 2 : 4, height: 36...62, 0x123F39, seed: 73)
            },
        ]
    }

    private static func harbour(_ compact: Bool) -> [SceneryLayer] {
        [
            SceneryLayer(depth: 0) { s in
                s.sky([(0x07162E, 0), (0x0D2B49, 0.34), (0x1D5470, 0.58), (0x5C98A0, 0.72), (0x5C98A0, 1)])
                if !compact { s.stars(120, below: 0.62, seed: 51); s.sparkle(0.42, 0.12, 8); s.sparkle(0.70, 0.13, 6) }
                s.glow(0.53, 0.20, radius: 120, 0xDDF1F2, 0.40)
                s.disc(0.53, 0.20, radius: 20, 0xFBFAE8, 0xE2E8D4)
                s.streaks([(0.36, 0.60, 0.16), (0.68, 0.56, 0.14), (0.52, 0.64, 0.10)], 0xA9D2CF, 0.35)
            },
            SceneryLayer(depth: 0.12) { s in
                s.land(s.skyline([(0, 0.66), (0.12, 0.615), (0.26, 0.655), (0.40, 0.70), (0.52, 0.735)], rough: 1.0, seed: 6), 0x27607A, 0x3D7F8E, floor: 0.745)
            },
            SceneryLayer(depth: 0.22) { s in
                s.water(0.74, [(0x4F929C, 0), (0x24637B, 0.32), (0x0F3553, 1)])
                s.glints(0.74, count: compact ? 10 : 50, [0x9FD0CE, 0x2F7288, 0x6FB0B4], 0.55, seed: 61)
                s.glints(0.74, count: compact ? 8 : 28, around: 0.53, [0xF6F6E0, 0xD6ECE4], 0.85, seed: 62)
            },
            SceneryLayer(depth: 0.40) { s in
                s.sailboat(0.46, 0.83, compact ? 36 : 25, sail: (0xF4F1DF, 0x8FB9BE), hull: 0x0A2038)
            },
            SceneryLayer(depth: 0.58) { s in
                // The light on its headland, with the village below it.
                let u = s.unit, line = s.skyline([(0.57, 0.96), (0.64, 0.86), (0.71, 0.79), (0.80, 0.737), (0.90, 0.70), (1, 0.69)])
                let base = CGPoint(x: 0.86 * s.size.width, y: 0.725 * s.size.height), lamp = CGPoint(x: base.x, y: base.y - 88 * u)
                for (reach, rise) in [(-300, -46), (-300, 26)] as [(CGFloat, CGFloat)] {
                    var beam = Path()
                    beam.addLines([lamp, CGPoint(x: lamp.x + reach * u, y: lamp.y + rise * u - 15 * u), CGPoint(x: lamp.x + reach * u, y: lamp.y + rise * u + 15 * u)])
                    beam.closeSubpath()
                    if rise < 0 { s.context.fill(beam, with: .linearGradient(Gradient(colors: [ink(0xFFE9A8, 0.55), ink(0xFFE9A8, 0)]), startPoint: lamp, endPoint: CGPoint(x: lamp.x + reach * u, y: lamp.y))) }
                }
                let tower = [(-10.5, 0), (-7, -76), (7, -76), (10.5, 0)].map { CGPoint(x: base.x + $0.0 * u, y: base.y + $0.1 * u) }
                s.fillPath(tower, ink(0xF7F1E2))
                for band in 0..<3 {
                    let a = CGFloat(band) * 26 + 6, b = a + 13
                    func w(_ y: CGFloat) -> CGFloat { 10.5 - 3.5 * y / 76 }
                    s.fillPath([CGPoint(x: base.x - w(a) * u, y: base.y - a * u), CGPoint(x: base.x - w(b) * u, y: base.y - b * u),
                                CGPoint(x: base.x + w(b) * u, y: base.y - b * u), CGPoint(x: base.x + w(a) * u, y: base.y - a * u)], ink(0xD9584A))
                }
                s.fillPath([tower[2], tower[3], CGPoint(x: base.x + 2 * u, y: base.y), CGPoint(x: base.x + 2 * u, y: base.y - 76 * u)], ink(0x0D2B49, 0.22))
                s.context.fill(Path(CGRect(x: base.x - 10 * u, y: base.y - 80 * u, width: 20 * u, height: 4 * u)), with: .color(ink(0x12283F)))
                s.context.fill(Path(CGRect(x: base.x - 5.5 * u, y: base.y - 94 * u, width: 11 * u, height: 14 * u)), with: .color(ink(0xFFE28A)))
                s.fillPath([CGPoint(x: base.x - 8 * u, y: base.y - 94 * u), CGPoint(x: base.x, y: base.y - 105 * u), CGPoint(x: base.x + 8 * u, y: base.y - 94 * u)], ink(0xB8443A))
                s.context.fill(Path(ellipseIn: CGRect(x: lamp.x - 34 * u, y: lamp.y - 34 * u, width: 68 * u, height: 68 * u)),
                               with: .radialGradient(Gradient(colors: [ink(0xFFEFB4, 0.6), ink(0xFFEFB4, 0)]), center: lamp, startRadius: 0, endRadius: 34 * u))
                let row: [(CGFloat, CGFloat, CGFloat, Int)] = [(0.665, 17, 21, 0xE7C9A2), (0.712, 15, 30, 0xCFE0DA), (0.758, 19, 21, 0xE3A78E), (0.925, 17, 19, 0xD8D4BC)]
                for (index, item) in row.enumerated() {
                    let x = item.0 * s.size.width, right = x + item.1 * u
                    let ground = line.filter { $0.x >= x - 4 * u && $0.x <= right + 4 * u }.map(\.y).max() ?? s.size.height
                    s.house(CGPoint(x: x, y: ground), item.1, item.2, wall: item.3, side: 0x6E7F88, roof: index % 2 == 0 ? 0x8C3F3C : 0x23465C, light: 0xFFD977)
                }
                s.land(line, 0x1C4A5E, 0x0F2F47, rim: (0xA9D2CF, 0.35))
            },
            SceneryLayer(depth: 0.80) { s in
                s.land(s.skyline([(0.50, 1.02), (0.62, 0.935), (0.76, 0.885), (0.90, 0.855), (1, 0.85)]), 0x0F3049, 0x0A2238, rim: (0x5C98A0, 0.3))
                guard !compact else { return }
                // A jetty.
                let u = s.unit, start = s.at(0.60, 0.915)
                s.context.fill(Path(CGRect(x: start.x - 62 * u, y: start.y, width: 78 * u, height: 3.4 * u)), with: .color(ink(0x071A2C)))
                for post in stride(from: CGFloat(-58), through: 6, by: 16) { s.context.fill(Path(CGRect(x: start.x + post * u, y: start.y - 5 * u, width: 2.6 * u, height: 20 * u)), with: .color(ink(0x071A2C))) }
            },
            SceneryLayer(depth: 1) { s in
                let left = s.skyline([(0, 0.86), (0.10, 0.90), (0.22, 0.955), (0.34, 1.04)])
                s.pines(on: left, from: 0, to: 0.18, count: compact ? 3 : 9, height: 28...60, 0x06182A, seed: 81)
                s.land(left, 0x081D31, 0x051423)
                let right = s.skyline([(0.74, 1.05), (0.86, 0.975), (1, 0.93)])
                s.pines(on: right, from: 0.86, to: 1, count: compact ? 2 : 6, height: 26...50, 0x06182A, seed: 83)
                s.land(right, 0x081D31, 0x051423)
            },
        ]
    }

    private static func road(_ compact: Bool) -> [SceneryLayer] {
        [
            SceneryLayer(depth: 0) { s in
                s.sky([(0x2A1846, 0), (0x5B2659, 0.28), (0xB4475F, 0.50), (0xF38A5B, 0.67), (0xFFC879, 0.80), (0xFFC879, 1)])
                if !compact { s.stars(46, below: 0.34, seed: 91) }
                s.glow(0.56, 0.72, radius: 200, 0xFFE3A0, 0.8)
                s.disc(0.56, 0.655, radius: 42, 0xFFF3C0, 0xFFB765)
                s.streaks([(0.40, 0.50, 0.16), (0.72, 0.47, 0.20), (0.58, 0.56, 0.22), (0.88, 0.545, 0.12)], 0xFFB98A, 0.55)
            },
            SceneryLayer(depth: 0.12) { s in
                s.land(s.skyline([(0.62, 0.745), (0.70, 0.70), (0.79, 0.665), (0.90, 0.69), (1, 0.65)], rough: 1.0, seed: 2), 0xB55468, 0xE27E66, floor: 0.755)
                s.land(s.skyline([(0, 0.64), (0.10, 0.665), (0.22, 0.70), (0.34, 0.75)], rough: 1.0, seed: 9), 0x974A6B, 0xCB6A68, floor: 0.755)
            },
            SceneryLayer(depth: 0.20) { s in
                s.water(0.75, [(0xFFC27C, 0), (0xE77E62, 0.32), (0x8C3F66, 0.85), (0x6A3160, 1)])
                s.glints(0.75, count: compact ? 8 : 40, [0xB3506A, 0xFFDFA6, 0xD96F66], 0.6, seed: 95)
                s.glints(0.75, count: compact ? 8 : 30, around: 0.56, [0xFFF5CC, 0xFFE3A0], 0.95, seed: 96)
            },
            SceneryLayer(depth: 0.40) { s in
                s.land(s.skyline([(0.61, 0.90), (0.68, 0.80), (0.76, 0.70), (0.84, 0.625), (0.92, 0.58), (1, 0.55)], rough: 0.5, seed: 12), 0x7A3462, 0x5A2A58, floor: 0.90, rim: (0xFFC27C, 0.45))
            },
            SceneryLayer(depth: 0.66) { s in
                // The road comes round the headland and out toward the viewer.
                let hill = s.skyline([(0.46, 1.04), (0.56, 0.93), (0.67, 0.845), (0.79, 0.79), (0.90, 0.765), (1, 0.755)])
                s.land(hill, 0x4F2656, 0x371D48, rim: (0xFFB27A, 0.4))
                func edge(_ points: [(CGFloat, CGFloat)]) -> [CGPoint] { s.skyline(points) }
                let far = edge([(0.60, 1.05), (0.665, 0.945), (0.755, 0.872), (0.865, 0.828), (1.03, 0.808)])
                let near = edge([(0.79, 1.08), (0.808, 1.0), (0.845, 0.925), (0.912, 0.872), (1.03, 0.840)])
                s.fillPath(far + near.reversed(), ink(0x6B4668))
                var rail = Path(); rail.addLines(far)
                s.context.stroke(rail, with: .color(ink(0xFFD9A0, 0.9)), lineWidth: 1.5 * s.unit)
                var middle = Path()
                middle.addLines(edge([(0.70, 1.05), (0.735, 0.957), (0.797, 0.888), (0.885, 0.845), (1.03, 0.823)]))
                s.context.stroke(middle, with: .color(ink(0xFFE9C6, 0.9)), style: StrokeStyle(lineWidth: 1.8 * s.unit, dash: [8 * s.unit, 8 * s.unit]))
                // A small car, side on.
                let u = s.unit * (compact ? 1.5 : 1), p = s.at(0.80, 0.872)
                var body = Path(roundedRect: CGRect(x: p.x - 17 * u, y: p.y - 11 * u, width: 34 * u, height: 8.5 * u), cornerRadius: 3.4 * u)
                body.addPath(Path { path in
                    path.move(to: CGPoint(x: p.x - 10.5 * u, y: p.y - 10.5 * u))
                    path.addQuadCurve(to: CGPoint(x: p.x - 3 * u, y: p.y - 18 * u), control: CGPoint(x: p.x - 8 * u, y: p.y - 18 * u))
                    path.addLine(to: CGPoint(x: p.x + 4 * u, y: p.y - 18 * u))
                    path.addQuadCurve(to: CGPoint(x: p.x + 11 * u, y: p.y - 10.5 * u), control: CGPoint(x: p.x + 8.5 * u, y: p.y - 18 * u))
                    path.closeSubpath()
                })
                s.context.fill(body, with: .linearGradient(Gradient(colors: [ink(0xFFF1D2), ink(0x58C0BE)]), startPoint: CGPoint(x: 0, y: p.y - 19 * u), endPoint: CGPoint(x: 0, y: p.y - 8 * u)))
                s.fillPath([(-7.5, -11), (-3, -16.4), (0, -16.4), (0, -11)].map { CGPoint(x: p.x + $0.0 * u, y: p.y + $0.1 * u) }, ink(0x3B1E4A))
                s.fillPath([(1.6, -11), (1.6, -16.4), (4, -16.4), (8, -11)].map { CGPoint(x: p.x + $0.0 * u, y: p.y + $0.1 * u) }, ink(0x3B1E4A))
                for x in [-9.5, 9.5] as [CGFloat] {
                    s.context.fill(Path(ellipseIn: CGRect(x: p.x + (x - 4) * u, y: p.y - 6.5 * u, width: 8 * u, height: 8 * u)), with: .color(ink(0x241233)))
                    s.context.fill(Path(ellipseIn: CGRect(x: p.x + (x - 1.6) * u, y: p.y - 4.1 * u, width: 3.2 * u, height: 3.2 * u)), with: .color(ink(0xFFE9C6)))
                }
            },
            SceneryLayer(depth: 1) { s in
                let left = s.skyline([(0, 0.85), (0.12, 0.89), (0.26, 0.955), (0.40, 1.05)])
                s.pines(on: left, from: 0, to: 0.22, count: compact ? 3 : 10, height: 26...58, 0x26123A, seed: 101)
                s.land(left, 0x2A153F, 0x1F0F31)
                let right = s.skyline([(0.86, 1.05), (0.93, 0.985), (1, 0.945)])
                s.land(right, 0x2A153F, 0x1F0F31)
                s.pines(on: right, from: 0.94, to: 1.0, count: 2, height: 34...52, 0x26123A, seed: 103)
            },
        ]
    }

    private static func summit(_ compact: Bool) -> [SceneryLayer] {
        /// A peak with a lit face, a shaded face and a snow line.
        func peak(_ s: inout SceneryStage, _ x: CGFloat, _ top: CGFloat, _ base: CGFloat, _ half: CGFloat, lit: Int, shade: Int, snow: Bool, seed: UInt64) {
            var dice = Scatter(seed)
            let tip = s.at(x, top), foot = base * s.size.height, w = half * s.unit, h = foot - tip.y
            var left: [CGPoint] = [], right: [CGPoint] = [], spine: [CGPoint] = []
            for i in 0...9 {
                let t = CGFloat(i) / 9, y = tip.y + h * t, bump = i == 0 || i == 9 ? 0 : dice.next(-0.05, 0.05) * w
                left.append(CGPoint(x: tip.x - w * pow(t, 1.08) + bump, y: y)); right.append(CGPoint(x: tip.x + w * pow(t, 1.05) - bump, y: y))
                spine.append(CGPoint(x: tip.x + (i == 0 ? 0 : (i % 2 == 0 ? -0.05 : 0.09) * w * (0.4 + t)), y: y))
            }
            s.fillPath(left + spine.reversed(), ink(shade)); s.fillPath(right + spine.reversed(), ink(lit))
            guard snow else { return }
            let line = 3
            var cap: [CGPoint] = Array(left.prefix(line + 1))
            let from = left[line], to = right[line], mid = spine[line]
            for k in 1...7 {
                let t = CGFloat(k) / 8
                cap.append(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (k % 2 == 1 ? 0.085 : -0.03) * h))
            }
            cap += right.prefix(line + 1).reversed()
            s.fillPath(cap, ink(0xFFF4E6))
            s.fillPath(Array(left.prefix(line + 1)) + [CGPoint(x: from.x + (mid.x - from.x) * 0.5, y: from.y + 0.07 * h), mid] + spine.prefix(line).reversed(), ink(0xA9B4DA, 0.75))
        }
        return [
            SceneryLayer(depth: 0) { s in
                s.sky([(0x101C4A, 0), (0x24407F, 0.32), (0x5C79B4, 0.55), (0xF0A99A, 0.76), (0xFFD2A6, 0.90), (0xFFD2A6, 1)])
                if !compact { s.stars(70, below: 0.46, seed: 111); s.sparkle(0.52, 0.16, 8) }
                s.glow(0.93, 0.70, radius: 210, 0xFFE2B0, 0.7)
                s.disc(0.93, 0.60, radius: 26, 0xFFF7DA, 0xFFDB9C)
            },
            SceneryLayer(depth: 0.12) { s in
                peak(&s, 0.50, 0.52, 1.08, 130, lit: 0x9AA0CC, shade: 0x7C86BC, snow: false, seed: 4)
                peak(&s, 0.97, 0.50, 1.08, 120, lit: 0xB9A3C4, shade: 0x8D8CC0, snow: false, seed: 7)
                s.haze(0.62, 1.06, 0xFFD2B4, 0.85)
            },
            SceneryLayer(depth: 0.24) { s in
                s.cloud(0.42, 0.80, 150, 0xFFE9D8, 0xF3BFB0, 0.85); s.cloud(0.98, 0.79, 130, 0xFFF0DD, 0xF6C6B0, 0.85)
            },
            SceneryLayer(depth: 0.42) { s in
                peak(&s, 0.655, 0.42, 1.06, 150, lit: 0x6F78B4, shade: 0x4A5597, snow: true, seed: 13)
                peak(&s, 0.80, 0.255, 1.06, 190, lit: 0x5D69AB, shade: 0x36428A, snow: true, seed: 17)
                // The flag on the highest point.
                let tip = s.at(0.80, 0.255), u = s.unit * (compact ? 1.8 : 1)
                s.context.fill(Path(CGRect(x: tip.x - 0.8 * u, y: tip.y - 22 * u, width: 1.6 * u, height: 25 * u)), with: .color(ink(0x232B5E)))
                var flag = Path()
                flag.move(to: CGPoint(x: tip.x + 0.8 * u, y: tip.y - 22 * u))
                flag.addQuadCurve(to: CGPoint(x: tip.x + 17 * u, y: tip.y - 18 * u), control: CGPoint(x: tip.x + 9 * u, y: tip.y - 25 * u))
                flag.addQuadCurve(to: CGPoint(x: tip.x + 0.8 * u, y: tip.y - 11 * u), control: CGPoint(x: tip.x + 9 * u, y: tip.y - 10 * u))
                flag.closeSubpath()
                s.context.fill(flag, with: .color(ink(0xEE6A5B)))
            },
            SceneryLayer(depth: 0.62) { s in
                s.cloud(0.70, 0.90, 170, 0xFFF4E8, 0xF6CDBB); s.cloud(0.95, 0.875, 150, 0xFFF7EC, 0xF8D3BE); s.cloud(0.38, 0.94, 140, 0xFBE6DC, 0xEDBDB4, 0.95)
                if !compact { s.birds([(0.60, 0.33, 8), (0.63, 0.30, 7), (0.575, 0.365, 6)], 0x232B5E) }
            },
            SceneryLayer(depth: 1) { s in
                let left = s.skyline([(0, 0.82), (0.10, 0.86), (0.22, 0.925), (0.36, 0.985), (0.50, 1.05)])
                s.pines(on: left, from: 0, to: 0.26, count: compact ? 4 : 13, height: 28...62, 0x172050, seed: 121)
                s.land(left, 0x1B255A, 0x131B45)
                let right = s.skyline([(0.62, 1.06), (0.76, 0.985), (0.88, 0.94), (1, 0.90)])
                s.pines(on: right, from: 0.80, to: 1, count: compact ? 3 : 10, height: 24...50, 0x172050, seed: 123)
                s.land(right, 0x1B255A, 0x131B45)
            },
        ]
    }
}

// MARK: - Panels that hold a scene

/// A card filled by a scene, with words on its quiet side. The sky there is dark enough for light text, and a
/// scrim keeps it so in every scene and width.
struct SceneryPanel<Content: View>: View {
    let scene: Scenery
    var progress: Double = 0.62
    /// The words stand at the foot of the panel, so the scrim stays as deep down there.
    var wordsLow = false
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PS.radius, style: .continuous)
        content()
            .padding(PS.inset).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                SceneryView(scene: scene, progress: progress).environment(\.colorScheme, scheme)
                    .overlay(alignment: .leading) {
                        // As wide as the words need, whatever the width of the panel.
                        LinearGradient(stops: [.init(color: ink(0x070B24, 0.70), location: 0), .init(color: ink(0x070B24, 0.70), location: 0.62),
                                               .init(color: ink(0x070B24, 0), location: 1)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 560)
                            .mask { LinearGradient(stops: [.init(color: ink(0), location: 0.60), .init(color: ink(0, wordsLow ? 1 : 0.25), location: 1)], startPoint: .top, endPoint: .bottom) }
                            .allowsHitTesting(false)
                    }
                    .id(scene).transition(.opacity)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(ink(0xFFFFFF, 0.10)).allowsHitTesting(false))
            .shadow(color: PS.lift.opacity(0.16), radius: 18, y: 8)
            .environment(\.colorScheme, .dark).environment(\.onLead, true)
    }
}

/// The one action on a scene: a light key with dark words, legible on any sky.
struct SceneryAction: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.role(.bodyStrong)).foregroundStyle(ink(0x10203A)).lineLimit(1)
            .padding(.horizontal, 16).frame(height: 34)
            .background(ink(0xFFFFFF, configuration.isPressed ? 0.82 : 0.96), in: Capsule()).contentShape(Capsule())
    }
}

/// Soft hills along the foot of a lead panel, the quiet version of the scenes.
struct Ridge: Shape {
    let points: [(CGFloat, CGFloat)]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        func at(_ i: Int) -> CGPoint { CGPoint(x: rect.minX + points[i].0 * rect.width, y: rect.minY + points[i].1 * rect.height) }
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY)); path.addLine(to: at(0))
        for i in 1..<points.count {
            let a = at(i - 1), b = at(i), reach = (b.x - a.x) * 0.45
            path.addCurve(to: b, control1: CGPoint(x: a.x + reach, y: a.y), control2: CGPoint(x: b.x - reach, y: b.y))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY)); path.closeSubpath()
        return path
    }
}
