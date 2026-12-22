import SwiftUI

enum PulseStyle {
    static func color(_ light: Int, _ dark: Int? = nil, contrast: ColorRole? = nil) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let mode = Appearance(appearance)
            if mode.isHighContrast, let contrast {
                let (r, g, b) = Palette.value(contrast, mode).sRGB
                return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            }
            let rgb = mode.isDark ? dark ?? light : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    static let canvas = color(0xf3f5f7, 0x0f1215, contrast: .canvas)
    static let sidebar = Color.canvas
    static let panel = color(0xffffff, 0x191d21, contrast: .canvas)
    static let ink = Color.text
    static let secondary = Color.textSecondary
    static let soft = color(0xf4f6f8, 0x242a2f, contrast: .well)
    static let tint = Color.accentWash
    static let rule = color(0xe3e7eb, 0x323a41, contrast: .ruleStrong)
    static let accent = Color.accent
    static let gain = Color.gain
    static let loss = Color.loss
    static let sea = Color.gain
    static let peach = color(0xc0602c, 0xf2a477, contrast: .loss)
    static let slate = Color.dataNeutral
    static let bright = Color.white
    /// A quiet group on the lead panel.
    static let glass = bright.opacity(0.08)
    /// Separators and gridlines on the lead panel, where a grey turns brown against the petrol.
    static let leadRule = bright.opacity(0.13)
    static let night = color(0x173538)
    static func fixed(_ value: OKLCH) -> Color { Color(.sRGB, red: value.sRGB.r, green: value.sRGB.g, blue: value.sRGB.b) }
    static let chart = [accent, sea, peach, color(0x566799, 0x98abda), color(0x954f65, 0xd697ac),
                        color(0x77793a, 0xbabd75), color(0xa07621, 0xe4bf73), slate]
    static func series(_ i: Int) -> Color { chart[i % chart.count] }
    static let gap: CGFloat = 20
    static let inset: CGFloat = 24
    static let lift = color(0x0b1a24, 0x000000)
    static let radius: CGFloat = 16
    static let large = Font.system(size: 43, weight: .semibold).monospacedDigit()
    static let title = Font.system(size: 32, weight: .semibold)
    static let heading = Font.system(size: 20, weight: .semibold)
    static let amount = Font.system(size: 24, weight: .semibold).monospacedDigit()
    static let text = Font.system(size: 15)
    static let strong = Font.system(size: 15, weight: .semibold)
    static let note = Font.system(size: 14)
    static let small = Font.system(size: 13)
}
typealias PS = PulseStyle

extension View {
    func pulseCard(_ fill: Color = PS.panel) -> some View {
        padding(PS.inset).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(CardUnlessInside(fill: fill))
    }
    /// A full-width surface for forms and reports. Preserve intrinsic height in scroll views.
    func reportSurface() -> some View {
        padding(PS.inset).frame(maxWidth: .infinity, alignment: .leading).cardSurface()
    }
    /// A white card: a hairline and a soft lift. Cards never hold cards; use `pulseTile` for one quiet group inside.
    func cardSurface(_ fill: Color = PS.panel) -> some View {
        background {
            RoundedRectangle(cornerRadius: PS.radius, style: .continuous).fill(fill)
                .shadow(color: PS.lift.opacity(0.05), radius: 1, y: 1).shadow(color: PS.lift.opacity(0.045), radius: 14, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: PS.radius, style: .continuous).strokeBorder(PS.ink.opacity(0.07)))
    }
    /// The one panel a screen is about. Its area's deep colour in both appearances, so its content always takes the dark roles.
    func leadSurface(inset: CGFloat = 28) -> some View { modifier(LeadSurface(inset: inset)) }
    func pulseTile(_ fill: Color = PS.soft) -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    func pulseMetric(_ font: Font = PS.title) -> some View {
        self.font(font).monospacedDigit().lineLimit(1).minimumScaleFactor(0.54)
    }
    func pulseSymbol(_ tone: Color = PS.accent) -> some View {
        font(.system(size: 15, weight: .medium)).foregroundStyle(Color.canvas)
            .frame(width: 32, height: 32).background(tone, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
struct PulseAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.role(.bodyStrong)).lineLimit(1).padding(.horizontal, 14).frame(height: 32)
            .foregroundStyle(primary ? Color.onAccent : PS.accent)
            .background(primary ? PS.accent : PS.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .hoverWash(radius: 8).contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}
/// A button that reads as a link: accent text, underlined under the pointer.
struct TextLink: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(PS.accent).underline(over && enabled).contentShape(Rectangle())
            .onHover { over = $0 }.opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}
/// The everyday button and menu: a quiet raised key. Set once at the window, so a plain `Button` gets it.
struct QuietButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @Environment(\.colorScheme) private var scheme
    func makeBody(configuration: Configuration) -> some View {
        let small = size == .small || size == .mini, shape = RoundedRectangle(cornerRadius: small ? 6 : 8, style: .continuous)
        configuration.label.font(.role(small ? .caption : .body)).lineLimit(1)
            .padding(.horizontal, small ? 9 : 12).frame(height: small ? 24 : 30)
            .foregroundStyle(configuration.role == .destructive ? PS.loss : PS.ink)
            .background {
                shape.fill(scheme == .dark ? PS.bright.opacity(0.09) : PS.panel)
                    .shadow(color: PS.lift.opacity(scheme == .dark ? 0 : 0.07), radius: 1, y: 1)
            }
            .overlay(shape.strokeBorder(PS.ink.opacity(0.13)))
            .hoverWash(radius: small ? 6 : 8).contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}
private struct LeadSurface: ViewModifier {
    let inset: CGFloat
    @Environment(\.lead) private var lead
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PS.radius, style: .continuous)
        content.foregroundStyle(PS.ink).tint(PS.accent)
            .padding(inset).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LinearGradient(colors: [PS.fixed(lead.top), PS.fixed(lead.bottom)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(alignment: .bottom) {
                        ZStack {
                            Ridge(points: [(0, 0.62), (0.24, 0.30), (0.50, 0.58), (0.78, 0.10), (1, 0.34)]).fill(PS.bright.opacity(0.026))
                            Ridge(points: [(0, 0.50), (0.30, 0.78), (0.62, 0.46), (0.86, 0.66), (1, 0.52)]).fill(PS.bright.opacity(0.026))
                            Ridge(points: [(0, 0.92), (0.22, 0.74), (0.52, 0.95), (0.80, 0.80), (1, 0.90)]).fill(PS.fixed(lead.bottom).opacity(0.35))
                        }.frame(height: 190)
                    }
                    .clipShape(shape).accessibilityHidden(true)
            }
            .overlay(shape.strokeBorder(PS.bright.opacity(0.08)))
            .shadow(color: PS.lift.opacity(0.16), radius: 18, y: 8)
            .environment(\.colorScheme, .dark).environment(\.onLead, true)
    }
}
extension EnvironmentValues {
    /// Whether the view already stands on a card, so it doesn't draw another.
    @Entry var insideCard = false
    /// Whether the view is on the lead panel.
    @Entry var onLead = false
    /// The paint of this area's lead panels.
    @Entry var lead = Palette.Lead.petrol
}
extension Color {
    /// The soft fill under a line: its own colour, gone by the baseline.
    var fade: LinearGradient { LinearGradient(colors: [opacity(0.30), opacity(0.02)], startPoint: .top, endPoint: .bottom) }
}
/// A large amount with its cents set smaller, so the figure reads at a glance and stays exact.
struct MoneyFigure: View {
    let text: String
    var role: TypeRole = .figureLead
    init(_ text: String, _ role: TypeRole = .figureLead) { self.text = text; self.role = role }
    var body: some View {
        RollingFigure(text) { figure($0) }
    }
    private func figure(_ text: String) -> some View {
        // Only a two-digit ending is cents; "~$1,200 to $1,400" and "48%" stay whole.
        let cut = text.count > 3 && text.suffix(2).allSatisfy(\.isNumber) && ".,".contains(text[text.index(text.endIndex, offsetBy: -3)])
            ? text.index(text.endIndex, offsetBy: -3) : text.endIndex
        let whole = Text(text[..<cut]).font(.role(role))
        let cents = Text(text[cut...]).font(.system(size: role.size * 0.6, weight: .semibold).monospacedDigit())
        return Text("\(whole)\(cents)").lineLimit(1).minimumScaleFactor(0.6)
    }
}
/// A panel's figure, with rolling digits.
struct PulseFigure: View {
    let text: String
    var font: Font
    init(_ text: String, _ font: Font = PS.title) { self.text = text; self.font = font }
    var body: some View { RollingFigure(text) { Text($0).pulseMetric(font) } }
}
/// The one control for picking between a few views of the same thing: every option in sight, the chosen one raised.
struct Choice<Value: Hashable>: View {
    struct Option {
        let value: Value
        let title: String
        var symbol: String?
        /// What VoiceOver says when the title is an abbreviation.
        var spoken: String?
        var identifier: String?
        init(_ title: String, _ value: Value, symbol: String? = nil, spoken: String? = nil, identifier: String? = nil) {
            self.title = title; self.value = value; self.symbol = symbol; self.spoken = spoken; self.identifier = identifier
        }
    }
    let label: String
    @Binding var selection: Value
    let options: [Option]
    @Environment(\.isEnabled) private var enabled

    init(_ label: String, selection: Binding<Value>, _ options: [Option]) {
        self.label = label; self._selection = selection; self.options = options
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let chosen = option.value == selection
                Button { selection = option.value } label: {
                    Group {
                        if let symbol = option.symbol { Image(systemName: symbol) } else { Text(option.title).lineLimit(1).fixedSize() }
                    }.font(PS.small.weight(.semibold))
                        .padding(.horizontal, 11).frame(height: 29)
                        .foregroundStyle(chosen ? PS.ink : PS.secondary)
                        .background(chosen ? PS.panel : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.row(radius: 7)).accessibilityLabel(option.spoken ?? option.title)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier(option.identifier ?? option.title)
            }
        }.padding(4).background(PS.soft, in: RoundedRectangle(cornerRadius: 10)).opacity(enabled ? 1 : 0.5)
            .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

/// `Choice` over the positions of a list, for tabs that switch what a screen shows.
struct PulseTabs: View {
    let labels: [String]
    @Binding var value: Int
    var label = "View"
    var identifier: ((Int) -> String)? = nil
    var body: some View {
        Choice(label, selection: $value, labels.indices.map { .init(labels[$0], $0, identifier: identifier?($0)) })
    }
}
struct PulseHeading: View {
    let title: String
    /// How to read the panel, or what it leaves out. It waits behind an `InfoSign`.
    var info: String?
    var action: (() -> Void)?
    init(_ title: String, info: String? = nil, action: (() -> Void)? = nil) { self.title = title; self.info = info; self.action = action }
    var body: some View {
        HStack {
            Text(title).font(PS.heading).lineLimit(2).minimumScaleFactor(0.8)
            if let info { InfoSign(info, about: title) }
            Spacer(minLength: 4)
            if let action {
                Button(action: action) { Image(systemName: "arrow.up.right").frame(width: 30,height: 30).background(PS.soft,in: Circle()) }
                    .buttonStyle(.pressable).accessibilityLabel("Explore " + title)
            }
        }
    }
}
struct PulseNote: View {
    let text: String
    /// How the fact was worked out. It waits behind an `InfoSign`.
    var info: String?
    init(_ text: String, info: String? = nil) { self.text = text; self.info = info }
    var body: some View {
        HStack(spacing: Space.x1) {
            Text(text).font(PS.note).foregroundStyle(PS.secondary).fixedSize(horizontal: false, vertical: true)
            if let info { InfoSign(info, about: text) }
        }
    }
}
struct PulseLegend: View {
    let name: String
    let color: Color
    var value: String?
    init(_ name: String, _ color: Color, _ value: String? = nil) { self.name = name; self.color = color; self.value = value }
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 9,height: 9)
            Text(name).foregroundStyle(PS.secondary).lineLimit(1)
            if let value { Spacer(minLength: 3); Text(value).font(.role(.amountStrong)).foregroundStyle(PS.ink).lineLimit(1).fixedSize() }
        }.font(PS.small)
    }
}
struct PulseBar: View {
    let fraction: Double
    var tone = PS.accent
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(PS.rule.opacity(0.7)).overlay(alignment: .leading) {
                Capsule().fill(tone).frame(width: max(0,min(1,fraction)) * geo.size.width).growsIn().motion(.value, value: fraction)
            }
        }.frame(height: 7)
    }
}
/// Two views of one subject on one card, divided by a hairline: side by side when the labels have room, stacked when not.
struct PulsePair<A: View,B: View>: View {
    var width: CGFloat
    var fraction: CGFloat = 0.635
    @ViewBuilder var leading: () -> A
    @ViewBuilder var trailing: () -> B
    var body: some View {
        Group {
            if width >= 1000 {
                HStack(alignment: .top,spacing: 0) {
                    leading().frame(width: (width - PS.gap) * fraction)
                    Rectangle().fill(PS.rule).frame(width: Metrics.hairline).padding(.vertical, PS.inset)
                    trailing()
                }.fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 0) { leading(); Rule().padding(.horizontal, PS.inset); trailing() }
            }
        }.environment(\.insideCard, true)
            .clipShape(RoundedRectangle(cornerRadius: PS.radius, style: .continuous)).cardSurface()
    }
}
private struct CardUnlessInside: ViewModifier {
    let fill: Color
    @Environment(\.insideCard) private var inside
    @ViewBuilder func body(content: Content) -> some View {
        if inside { content.background(fill) } else { content.cardSurface(fill) }
    }
}

/// Keep the audit trail accessible without displaying internal messages in the conversation.
struct SharingDetails: View {
    let content: String
    var body: some View {
        Button {
            SensitivePasteboard.copy(content)
        } label: {
            Label("Copy sharing details", systemImage: "doc.on.doc").font(PS.small)
        }
        .buttonStyle(.pressable).foregroundStyle(PS.accent)
        .help("Copies the prepared message to the clipboard for one minute. It can contain personal information.")
    }
}
