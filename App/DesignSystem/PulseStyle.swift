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
    static let canvas = color(0xf4f5fa, 0x0f111d, contrast: .canvas)
    static let sidebar = color(0xfdfdff, 0x151722, contrast: .canvas)
    static let panel = color(0xffffff, 0x1c1f2e, contrast: .canvas)
    static let ink = color(0x161827, 0xf7f7fb, contrast: .text)
    static let secondary = color(0x5c6075, 0xb3b6ca, contrast: .textSecondary)
    static let soft = color(0xf3f4f9, 0x272a3d, contrast: .well)
    static let tint = color(0xeeecff, 0x303053, contrast: .accentWash)
    static let rule = color(0xe5e6f0, 0x383c53, contrast: .ruleStrong)
    static let accent = color(0x5849d3, 0xb7adff, contrast: .accent)
    static let iris = color(0x6658ed, 0xa697ff, contrast: .accent)
    static let gain = color(0x066f50, 0x65d9ac, contrast: .gain)
    static let loss = color(0xa84c25, 0xffbc96, contrast: .loss)
    static let sea = color(0x1baf86, 0x47cba3)
    static let peach = color(0xfb936d, 0xffab88)
    static let slate = color(0x929acc, 0xa3a7c7)
    static let bright = Color.white
    static let night = LinearGradient(colors: [color(0x272453),color(0x393683),color(0x6154ae)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let spark = LinearGradient(colors: [color(0x6a57ed),color(0x5941d1)], startPoint: .leading, endPoint: .trailing)
    static let chart = [iris, sea, peach, color(0x729bf0), color(0xd68fcc),color(0x59bbc9),color(0xe7ba64),slate]
    static func series(_ i: Int) -> Color { chart[i % chart.count] }
    static let gap: CGFloat = 20
    static let inset: CGFloat = 26
    static let radius: CGFloat = 24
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
            .background(fill, in: RoundedRectangle(cornerRadius: 16))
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
            .foregroundStyle(primary ? PS.bright : PS.accent)
            .background(primary ? AnyShapeStyle(PS.spark) : AnyShapeStyle(PS.tint), in: Capsule())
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
                        .background(i == value ? PS.panel : .clear, in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(.row(radius: 13)).accessibilityAddTraits(i == value ? .isSelected : [])
                    .accessibilityIdentifier(identifier?(i) ?? labels[i])
            }
        }.padding(4).background(PS.soft, in: RoundedRectangle(cornerRadius: 17))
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
    var tone = PS.iris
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
