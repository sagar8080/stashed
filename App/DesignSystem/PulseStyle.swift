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
    static let canvas = color(0xf5f4f0, 0x171816, contrast: .canvas)
    static let sidebar = Color.canvas
    static let panel = color(0xffffff, 0x262624, contrast: .canvas)
    static let ink = Color.text
    static let secondary = Color.textSecondary
    static let soft = color(0xf4f3ef, 0x333330, contrast: .well)
    static let tint = Color.accentWash
    static let rule = color(0xe1dfdb, 0x42423e, contrast: .ruleStrong)
    static let accent = Color.accent
    static let gain = Color.gain
    static let loss = Color.loss
    static let sea = color(0x42775e, 0x8cbe9e, contrast: .gain)
    static let peach = color(0xb95c32, 0xeda27b, contrast: .loss)
    static let slate = Color.dataNeutral
    static let bright = Color.white
    static let night = color(0x173538)
    static let chart = [accent, sea, peach, color(0x566799, 0x98abda), color(0x954f65, 0xd697ac),
                        color(0x77793a, 0xbabd75), color(0xa07621, 0xe4bf73), slate]
    static func series(_ i: Int) -> Color { chart[i % chart.count] }
    static let gap: CGFloat = 20
    static let inset: CGFloat = 26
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
            .background(fill, in: RoundedRectangle(cornerRadius: PS.radius))
            .overlay(RoundedRectangle(cornerRadius: PS.radius).stroke(PS.ink.opacity(0.045)))
    }
    /// A full-width surface for forms and reports. Preserve intrinsic height in scroll views.
    func reportSurface() -> some View {
        padding(PS.gap).frame(maxWidth: .infinity, alignment: .leading)
            .background(PS.panel, in: RoundedRectangle(cornerRadius: PS.radius))
    }
    func pulseTile(_ fill: Color = PS.soft) -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 10))
    }
    func pulseMetric(_ font: Font = PS.title) -> some View {
        self.font(font).monospacedDigit().lineLimit(1).minimumScaleFactor(0.54)
    }
    func pulseSymbol(_ tone: Color = PS.accent) -> some View {
        font(.system(size: 17, weight: .medium)).foregroundStyle(tone)
            .frame(width: 35, height: 35).background(tone.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
    }
}
struct PulseAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(PS.strong).lineLimit(1).padding(.horizontal, 17).frame(height: 39)
            .foregroundStyle(primary ? Color.onAccent : PS.accent)
            .background(primary ? PS.accent : PS.tint, in: RoundedRectangle(cornerRadius: 9))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.48)
    }
}
struct PulseTabs: View {
    let labels: [String]
    @Binding var value: Int
    var identifier: ((Int) -> String)? = nil
    var body: some View {
        HStack(spacing: 2) {
            ForEach(labels.indices,id: \.self) { i in
                Button { value = i } label: {
                    Text(labels[i]).font(PS.small.weight(.semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 11).frame(height: 29)
                        .foregroundStyle(i == value ? PS.ink : PS.secondary)
                        .background(i == value ? PS.panel : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.row(radius: 7)).accessibilityAddTraits(i == value ? .isSelected : [])
                    .accessibilityIdentifier(identifier?(i) ?? labels[i])
            }
        }.padding(4).background(PS.soft, in: RoundedRectangle(cornerRadius: 10))
    }
}
struct PulseHeading: View {
    let title: String
    var action: (() -> Void)?
    init(_ title: String, action: (() -> Void)? = nil) { self.title = title; self.action = action }
    var body: some View {
        HStack {
            Text(title).font(PS.heading).lineLimit(2).minimumScaleFactor(0.8)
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
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(PS.note).foregroundStyle(PS.secondary).fixedSize(horizontal: false, vertical: true) }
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
            if let value { Spacer(minLength: 3); Text(value).fontWeight(.semibold).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7) }
        }.font(PS.small)
    }
}
struct PulseBar: View {
    let fraction: Double
    var tone = PS.accent
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(PS.rule).overlay(alignment: .leading) {
                Capsule().fill(tone).frame(width: max(0,min(1,fraction)) * geo.size.width)
            }
        }.frame(height: 10)
    }
}
/// Collapse a row to a vertical stack when there isn't room for readable chart labels.
struct PulsePair<A: View,B: View>: View {
    var width: CGFloat
    var fraction: CGFloat = 0.635
    @ViewBuilder var leading: () -> A
    @ViewBuilder var trailing: () -> B
    var body: some View {
        if width >= 1000 {
            HStack(alignment: .top,spacing: PS.gap) {
                leading().frame(width: (width - PS.gap) * fraction)
                trailing()
            }
        } else {
            VStack(spacing: PS.gap) { leading(); trailing() }
        }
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
