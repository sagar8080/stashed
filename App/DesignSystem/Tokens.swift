import AppKit
import SwiftUI

// The design tokens. Views name a role (`.textSecondary`, `.role(.caption)`, `Space.x4`),
// never a literal colour, font size or animation. DESIGN.md is the rulebook and
// docs/design/rationale.md says why each value is what it is.

// MARK: - Colour

extension Color {
    /// A colour that resolves per appearance, including Increase Contrast.
    init(role: ColorRole) {
        func ns(_ appearance: Appearance) -> NSColor {
            let (r, g, b) = Palette.value(role, appearance).sRGB
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
        self.init(nsColor: NSColor(name: NSColor.Name("stashed." + role.rawValue)) { appearance in
            ns(Appearance(appearance))
        })
    }
}

extension Appearance {
    init(_ appearance: NSAppearance) {
        switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
        case .darkAqua: self = .dark
        case .accessibilityHighContrastAqua: self = .lightHighContrast
        case .accessibilityHighContrastDarkAqua: self = .darkHighContrast
        default: self = .light
        }
    }
}

extension ShapeStyle where Self == Color {
    static var canvas: Color { Tokens.canvas }
    static var well: Color { Tokens.well }
    static var text: Color { Tokens.text }
    static var textSecondary: Color { Tokens.textSecondary }
    static var textTertiary: Color { Tokens.textTertiary }
    static var rule: Color { Tokens.rule }
    static var ruleStrong: Color { Tokens.ruleStrong }
    static var accent: Color { Tokens.accent }
    static var accentWash: Color { Tokens.accentWash }
    static var attention: Color { Tokens.attention }
    static var attentionWash: Color { Tokens.attentionWash }
    static var positive: Color { Tokens.positive }
    static var gain: Color { Tokens.gain }
    static var gainWash: Color { Tokens.gainWash }
    static var loss: Color { Tokens.loss }
    static var lossWash: Color { Tokens.lossWash }
    static var caution: Color { Tokens.caution }
    static var dataNeutral: Color { Tokens.dataNeutral }
    static var dataContext: Color { Tokens.dataContext }
    /// Text and symbols on a filled accent control.
    static var onAccent: Color { Tokens.onAccent }
}

extension Color {
    /// The colour for money that moved, by what the move means. `risingIsGood` is false for
    /// spending and debt, where an increase is the bad direction. Zero is neutral.
    static func change(_ value: Decimal, risingIsGood: Bool = true) -> Color {
        if value == 0 { return .textSecondary }
        return (value > 0) == risingIsGood ? .gain : .loss
    }

    /// The colour of a recorded amount: money in is `gain` and carries its "+", money out
    /// stays `text` with its "−", and a transfer between your own accounts is neither.
    static func amount(_ value: Decimal, category: String? = nil) -> Color {
        if let category, CategoryStyle.isTransfer(category) { return .textSecondary }
        return value > 0 ? .gain : .text
    }

    /// A category's own colour, the same in its icon, its chart marks and its bars.
    /// Income and refunds take `gain`: money in is the good direction wherever it shows.
    /// A colour for the nth of several series that are not categories, such as accounts. Repeats after ten.
    static func series(_ index: Int) -> Color { Tokens.categories[abs(index) % Tokens.categories.count] }

    static func category(_ name: String) -> Color {
        CategoryStyle.isInflow(name) ? Tokens.gain : Tokens.categories[CategoryStyle.hue(for: name).rawValue]
    }
}

/// Resolved once; each colour re-resolves itself when the appearance changes.
private enum Tokens {
    static let canvas = Color(role: .canvas)
    static let well = Color(role: .well)
    static let text = Color(role: .text)
    static let textSecondary = Color(role: .textSecondary)
    static let textTertiary = Color(role: .textTertiary)
    static let rule = Color(role: .rule)
    static let ruleStrong = Color(role: .ruleStrong)
    static let accent = Color(role: .accent)
    static let accentWash = Color(role: .accentWash)
    static let attention = Color(role: .attention)
    static let attentionWash = Color(role: .attentionWash)
    static let positive = Color(role: .positive)
    static let gain = Color(role: .gain)
    static let gainWash = Color(role: .gainWash)
    static let loss = Color(role: .loss)
    static let lossWash = Color(role: .lossWash)
    static let caution = Color(role: .caution)
    static let categories: [Color] = Palette.CategoryHue.allCases.map { hue in
        Color(nsColor: NSColor(name: NSColor.Name("stashed.category.\(hue)")) { appearance in
            let (r, g, b) = Palette.category(hue, Appearance(appearance)).sRGB
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        })
    }
    static let dataNeutral = Color(role: .dataNeutral)
    static let dataContext = Color(role: .dataContext)
    static let onAccent = Color(nsColor: NSColor(name: NSColor.Name("stashed.onAccent")) { appearance in
        let (r, g, b) = Palette.onAccent(Appearance(appearance)).sRGB
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    })
}

// MARK: - Type

/// Six sizes on a 1.2 ratio from the macOS body size of 13 pt (11, 13, 16, 19, 22, 32),
/// two weights, SF Pro throughout. Figures always use tabular digits so columns align.
enum TypeRole: CaseIterable {
    /// Labels, captions, column heads, axis text, metadata. Sentence case, never tracked.
    case caption
    /// Running text, table cells and controls.
    case body
    /// The name that identifies a row, or a word that must stand out in body text.
    case bodyStrong
    /// A money amount inside body text or a table.
    case amount
    /// An amount that totals or leads its row.
    case amountStrong
    /// A section inside a screen, a sheet's title.
    case heading
    /// The screen's name. Quieter than the lead figure: the title orients, the figure informs.
    case title
    /// A supporting figure: one of a row of related totals.
    case figure
    /// The one figure a screen is about. At most one per screen.
    case figureLead
    /// The figure on a lead panel. One per screen, never elsewhere.
    case display
    /// Text a person copies character by character, such as a recovery key. The only monospaced role.
    case code

    static let ratio = 1.2
    static let base = 13.0

    var size: CGFloat {
        switch self {
        case .caption: 12
        case .body, .bodyStrong, .amount, .amountStrong: 14
        case .heading, .code: 16
        case .figure: 19
        case .title: 22
        case .figureLead: 32
        case .display: 50
        }
    }

    var weight: Font.Weight {
        switch self {
        case .caption, .body, .amount, .code: .regular
        case .bodyStrong, .amountStrong, .heading, .title, .figure, .figureLead, .display: .semibold
        }
    }

    var isNumeric: Bool {
        switch self {
        case .amount, .amountStrong, .figure, .figureLead, .display: true
        default: false
        }
    }
}

extension Font {
    static func role(_ role: TypeRole) -> Font {
        let font = Font.system(size: role.size, weight: role.weight, design: role == .code ? .monospaced : .default)
        return role.isNumeric ? font.monospacedDigit() : font
    }
}

// MARK: - Space, radius, layout

/// A 4 pt grid. The step names count grid units: `x4` is 16 pt.
enum Space {
    /// Between a mark and its own label, and nowhere else.
    static let half: CGFloat = 2
    static let x1: CGFloat = 4
    static let x2: CGFloat = 8
    static let x3: CGFloat = 12
    static let x4: CGFloat = 16
    static let x5: CGFloat = 20
    static let x6: CGFloat = 24
    static let x8: CGFloat = 32
    static let x10: CGFloat = 40
    static let x12: CGFloat = 48
}

/// One radius per nesting level.
enum Radius {
    /// Marks inside content: a meter, a chip, a chart bar's end.
    static let inner: CGFloat = 4
    /// Wells, fields and controls.
    static let element: CGFloat = 8
    /// Sheets and popovers drawn by the app.
    static let container: CGFloat = 12
}

enum Metrics {
    /// The widest a screen's content grows. Wider windows add margin, not line length.
    static let contentWidth: CGFloat = 1340
    /// Horizontal margin of a screen's content.
    static let screenInset: CGFloat = Space.x8
    /// Vertical gap between a screen's sections.
    static let sectionGap: CGFloat = Space.x10
    /// A hairline.
    static let hairline: CGFloat = 1
    /// Smallest pointer target for an icon-only control (HIG, macOS).
    static let minimumTarget: CGFloat = 28
}

// MARK: - Motion

/// Motion only shows a change of state; nothing moves for decoration.
/// Under Reduce Motion every change lands at once.
enum MotionKind {
    /// Selection, hover and other state changes: 150 ms.
    case state
    /// Disclosure, expanding rows, a panel appearing: 250 ms.
    case disclosure
    /// A figure or a mark moving to a new value when the period or the data changes: 350 ms.
    case value
    /// A chart drawn in or a figure rolling up, once, when it is first seen: 800 ms.
    case arrive

    var animation: Animation {
        switch self {
        case .state: .easeOut(duration: 0.15)
        case .disclosure: .easeInOut(duration: 0.25)
        case .value: .snappy(duration: 0.35)
        case .arrive: .smooth(duration: 0.8)
        }
    }
}

/// How a chart or a bar arrives the first time it scrolls into view.
private enum Arrival {
    /// Scales up from its baseline.
    case grow
    /// Drawn in from one edge.
    case wipe
    /// Drawn up from the baseline a column at a time, left to right.
    case columns(Int)
    /// Drawn around from twelve o'clock.
    case sweep
}

private struct ArriveModifier: ViewModifier {
    let anchor: UnitPoint
    let arrival: Arrival
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let there = shown || reduceMotion, progress: CGFloat = there ? 1 : 0
        let vertical = anchor == .bottom || anchor == .top
        return Group {
            switch arrival {
            case .grow:
                content.scaleEffect(x: vertical ? 1 : progress, y: vertical ? progress : 1, anchor: anchor)
                    .animation(reduceMotion ? nil : MotionKind.arrive.animation, value: shown)
            case .wipe:
                // Labels may sit a little outside the plot, so the mask does too.
                content.mask {
                    Rectangle().scaleEffect(x: vertical ? 1 : progress, y: vertical ? progress : 1, anchor: anchor).padding(-Space.x6)
                        .animation(reduceMotion ? nil : MotionKind.arrive.animation, value: shown)
                }
            case .columns(let count):
                content.mask {
                    HStack(spacing: 0) {
                        ForEach(0..<max(1, count), id: \.self) { index in
                            // A point of overlap, so no seam shows between columns. The outer two reach past the plot.
                            Rectangle().padding(.leading, index == 0 ? -Space.x6 : -1).padding(.trailing, index == count - 1 ? -Space.x6 : -1)
                                .scaleEffect(y: progress, anchor: .bottom)
                                .animation(reduceMotion ? nil : MotionKind.arrive.animation.delay(0.5 * Double(index) / Double(max(1, count))), value: shown)
                        }
                    }.padding(.vertical, -Space.x6)
                }
            case .sweep:
                content.mask {
                    GeometryReader { box in
                        let side = max(box.size.width, box.size.height)
                        Circle().inset(by: side / 4).trim(from: 0, to: progress).stroke(style: StrokeStyle(lineWidth: side / 2 + 2))
                            .rotationEffect(.degrees(-90))
                            .animation(reduceMotion ? nil : MotionKind.arrive.animation, value: shown)
                    }
                }
            }
        }
        .onScrollVisibilityChange(threshold: 0.15) { if $0 { shown = true } }
    }
}

/// Digits roll up from zero the first time a figure is seen, then roll to each new value.
/// VoiceOver and tests always read the real one.
struct RollingFigure<Content: View>: View {
    let text: String
    @ViewBuilder let content: (String) -> Content
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ text: String, @ViewBuilder content: @escaping (String) -> Content) { self.text = text; self.content = content }

    var body: some View {
        content(arrived || reduceMotion ? text : String(text.map { $0.isNumber ? "0" : $0 }))
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : MotionKind.arrive.animation, value: arrived)
            .motion(.value, value: text)
            .accessibilityLabel(text)
            .onScrollVisibilityChange(threshold: 0.1) { if $0 { arrived = true } }
    }
}

private struct HoverModifier: ViewModifier {
    let radius: CGFloat
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .overlay { RoundedRectangle(cornerRadius: radius).fill(Color.text.opacity(hovering ? 0.05 : 0)).allowsHitTesting(false) }
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : MotionKind.state.animation, value: hovering)
    }
}

/// A link or an icon that acts: it lightens under the pointer and dims while pressed.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pressable(configuration: configuration, wash: nil) }
}

/// A row or a card that acts: a faint wash under the pointer, deeper while pressed.
struct RowStyle: ButtonStyle {
    var radius: CGFloat = Radius.element
    func makeBody(configuration: Configuration) -> some View { Pressable(configuration: configuration, wash: radius) }
}

private struct Pressable: View {
    let configuration: ButtonStyleConfiguration
    /// The wash's corner radius, or `nil` for a link, which changes its own strength instead.
    let wash: CGFloat?
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pressed = configuration.isPressed, over = hovering && enabled
        configuration.label
            .opacity(wash == nil ? (pressed ? 0.55 : over ? 0.78 : 1) : 1)
            .contentShape(Rectangle())
            .background {
                if let wash {
                    RoundedRectangle(cornerRadius: wash).fill(Color.text.opacity(pressed ? 0.09 : over ? 0.05 : 0))
                }
            }
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : MotionKind.state.animation, value: over)
            .animation(reduceMotion ? nil : MotionKind.state.animation, value: pressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    /// For text links and icon buttons.
    static var pressable: PressableStyle { PressableStyle() }
}

extension ButtonStyle where Self == RowStyle {
    /// For rows and cards that act as buttons.
    static var row: RowStyle { RowStyle() }
    static func row(radius: CGFloat) -> RowStyle { RowStyle(radius: radius) }
}

extension View {
    /// A bar growing from its baseline the first time it is seen. `anchor` is the baseline's edge.
    func growsIn(from anchor: UnitPoint = .leading) -> some View { modifier(ArriveModifier(anchor: anchor, arrival: .grow)) }
    /// A line or a run of marks drawn in from one edge the first time it is seen.
    func wipesIn(from anchor: UnitPoint = .leading) -> some View { modifier(ArriveModifier(anchor: anchor, arrival: .wipe)) }
    /// Bars rising one after another. `columns` is how many there are.
    func risesIn(columns: Int) -> some View { modifier(ArriveModifier(anchor: .bottom, arrival: .columns(columns))) }
    /// A ring drawn around from the top.
    func sweepsIn() -> some View { modifier(ArriveModifier(anchor: .center, arrival: .sweep)) }
    /// A faint wash under the pointer, for a card or row that can be clicked.
    func hoverWash(radius: CGFloat = Radius.element) -> some View { modifier(HoverModifier(radius: radius)) }
}

extension View {
    /// Animates changes of `value` with `kind`, or not at all under Reduce Motion.
    func motion<V: Equatable>(_ kind: MotionKind, value: V) -> some View {
        modifier(MotionModifier(kind: kind, value: value))
    }
}

private struct MotionModifier<V: Equatable>: ViewModifier {
    let kind: MotionKind
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : kind.animation, value: value)
    }
}

/// `withAnimation` that respects Reduce Motion. Read the flag from the view's environment.
@MainActor
func withMotion<Result>(_ kind: MotionKind, reduceMotion: Bool, _ body: () throws -> Result) rethrows -> Result {
    if reduceMotion { return try body() }
    return try withAnimation(kind.animation, body)
}
