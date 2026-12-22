import Foundation

// Pure colour maths and the palette's source values. No SwiftUI here, so
// Scripts/design-check.sh can compile this file on its own and verify every
// contrast pairing in every appearance. DESIGN.md explains each role.

/// A colour in OKLCH: perceptual lightness (0...1), chroma, and hue in degrees.
/// Equal steps in `l` look like equal steps in lightness, which keeps ramps even.
struct OKLCH: Equatable, Sendable {
    var l: Double
    var c: Double
    var h: Double

    init(_ l: Double, _ c: Double, _ h: Double) {
        self.l = l; self.c = c; self.h = h
    }

    /// Gamma-encoded sRGB components, each clamped to 0...1.
    var sRGB: (r: Double, g: Double, b: Double) {
        let (r, g, b) = linearSRGB
        func encode(_ x: Double) -> Double {
            let v = min(max(x, 0), 1)
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return (encode(r), encode(g), encode(b))
    }

    /// Linear-light sRGB (Björn Ottosson's OKLab matrices), unclamped.
    var linearSRGB: (Double, Double, Double) {
        let radians = h * .pi / 180
        let a = c * cos(radians), b = c * sin(radians)
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let L = l_ * l_ * l_, M = m_ * m_ * m_, S = s_ * s_ * s_
        return (4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S,
                -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S,
                -0.0041960863 * L - 0.7034186147 * M + 1.7076147010 * S)
    }

    /// WCAG 2.x relative luminance.
    var luminance: Double {
        let (r, g, b) = sRGB
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG contrast ratio against another colour, 1...21.
    func contrast(with other: OKLCH) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var hex: String {
        let (r, g, b) = sRGB
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

/// The four appearances macOS can ask for. Increase Contrast is a separate
/// appearance, so it gets its own values rather than a blanket opacity change.
enum Appearance: CaseIterable, Sendable {
    case light, dark, lightHighContrast, darkHighContrast
    var isDark: Bool { self == .dark || self == .darkHighContrast }
    var isHighContrast: Bool { self == .lightHighContrast || self == .darkHighContrast }
}

/// Every colour the app may use, by job. Views never name a hue; they name a role.
enum ColorRole: String, CaseIterable, Sendable {
    /// The reading surface behind content.
    case canvas
    /// A quiet fill that groups or marks without a border: the selected row, a chart's selected band.
    case well
    /// Body text and figures.
    case text
    /// Labels, captions and supporting text.
    case textSecondary
    /// Placeholder and disabled text only. Never carries information on its own.
    case textTertiary
    /// Hairlines between rows and sections. Decorative, so below the 3:1 line on purpose.
    case rule
    /// Edges that carry meaning: a chart's zero line, a meter's track.
    case ruleStrong
    /// Stashed ink: the current selection, the one emphasised series, links and the primary action.
    case accent
    /// A pale wash of the accent behind selected content.
    case accentWash
    /// Needs action now: over budget, a shortfall, a failed sync. Always paired with words or a symbol.
    case attention
    /// A pale wash of attention behind a message about it.
    case attentionWash
    /// Done or settled: a goal reached, a statement that reconciles. Always paired with words or a symbol.
    case positive
    /// Money that went the good way: income, a rise in net worth, spending below last month, a budget with room.
    /// Stashed's forest green. Always beside a sign or an arrow, so it is never the only cue.
    case gain
    /// A pale wash of gain behind a pill or a band.
    case gainWash
    /// Money that went the bad way: a fall in net worth, overspending, a month that spent more than it earned.
    /// Stashed's rust red. Always beside a sign or an arrow.
    case loss
    /// A pale wash of loss behind a pill or a band.
    case lossWash
    /// On the way to a limit but not past it: a budget trending over its pace.
    case caution
    /// Chart marks that are data but not the emphasised series.
    case dataNeutral
    /// Reference marks behind the data: last month, a range, a target.
    case dataContext
}

enum Palette {
    /// The anchor hue every neutral leans toward, so greys read as Stashed's and not a stock grey.
    static let inkHue = 250.0
    static let accentHue = 224.0

    static func value(_ role: ColorRole, _ appearance: Appearance) -> OKLCH {
        let h = inkHue, a = accentHue
        switch (role, appearance) {
        case (.canvas, .light), (.canvas, .lightHighContrast): return OKLCH(0.992, 0.002, h)
        case (.canvas, .dark): return OKLCH(0.205, 0.006, h)
        case (.canvas, .darkHighContrast): return OKLCH(0.170, 0.006, h)

        case (.well, .light): return OKLCH(0.962, 0.006, h)
        case (.well, .lightHighContrast): return OKLCH(0.935, 0.008, h)
        case (.well, .dark): return OKLCH(0.255, 0.008, h)
        case (.well, .darkHighContrast): return OKLCH(0.270, 0.010, h)

        case (.text, .light): return OKLCH(0.235, 0.012, h)
        case (.text, .lightHighContrast): return OKLCH(0.160, 0.012, h)
        case (.text, .dark): return OKLCH(0.940, 0.006, h)
        case (.text, .darkHighContrast): return OKLCH(0.985, 0.004, h)

        case (.textSecondary, .light): return OKLCH(0.490, 0.014, h)
        case (.textSecondary, .lightHighContrast): return OKLCH(0.380, 0.014, h)
        case (.textSecondary, .dark): return OKLCH(0.760, 0.010, h)
        case (.textSecondary, .darkHighContrast): return OKLCH(0.860, 0.008, h)

        case (.textTertiary, .light): return OKLCH(0.640, 0.010, h)
        case (.textTertiary, .lightHighContrast): return OKLCH(0.520, 0.012, h)
        case (.textTertiary, .dark): return OKLCH(0.580, 0.010, h)
        case (.textTertiary, .darkHighContrast): return OKLCH(0.700, 0.010, h)

        case (.rule, .light): return OKLCH(0.905, 0.006, h)
        case (.rule, .lightHighContrast): return OKLCH(0.780, 0.010, h)
        case (.rule, .dark): return OKLCH(0.320, 0.008, h)
        case (.rule, .darkHighContrast): return OKLCH(0.480, 0.010, h)

        case (.ruleStrong, .light): return OKLCH(0.620, 0.010, h)
        case (.ruleStrong, .lightHighContrast): return OKLCH(0.480, 0.012, h)
        case (.ruleStrong, .dark): return OKLCH(0.600, 0.010, h)
        case (.ruleStrong, .darkHighContrast): return OKLCH(0.720, 0.010, h)

        case (.accent, .light): return OKLCH(0.475, 0.095, a)
        case (.accent, .lightHighContrast): return OKLCH(0.380, 0.070, a)
        case (.accent, .dark): return OKLCH(0.790, 0.105, a)
        case (.accent, .darkHighContrast): return OKLCH(0.840, 0.080, a)

        case (.accentWash, .light): return OKLCH(0.945, 0.022, a)
        case (.accentWash, .lightHighContrast): return OKLCH(0.915, 0.035, a)
        case (.accentWash, .dark): return OKLCH(0.300, 0.025, a)
        case (.accentWash, .darkHighContrast): return OKLCH(0.330, 0.038, a)

        case (.attention, .light): return OKLCH(0.520, 0.150, 36)
        case (.attention, .lightHighContrast): return OKLCH(0.430, 0.150, 36)
        case (.attention, .dark): return OKLCH(0.760, 0.110, 42)
        case (.attention, .darkHighContrast): return OKLCH(0.840, 0.090, 45)

        case (.attentionWash, .light): return OKLCH(0.955, 0.020, 36)
        case (.attentionWash, .lightHighContrast): return OKLCH(0.925, 0.035, 36)
        case (.attentionWash, .dark): return OKLCH(0.290, 0.040, 36)
        case (.attentionWash, .darkHighContrast): return OKLCH(0.320, 0.055, 36)

        case (.positive, .light): return OKLCH(0.500, 0.085, 165)
        case (.positive, .lightHighContrast): return OKLCH(0.410, 0.090, 165)
        case (.positive, .dark): return OKLCH(0.780, 0.090, 165)
        case (.positive, .darkHighContrast): return OKLCH(0.860, 0.075, 165)

        case (.gain, .light): return OKLCH(0.520, 0.130, 155)
        case (.gain, .lightHighContrast): return OKLCH(0.420, 0.105, 155)
        case (.gain, .dark): return OKLCH(0.800, 0.150, 155)
        case (.gain, .darkHighContrast): return OKLCH(0.850, 0.110, 155)

        case (.gainWash, .light): return OKLCH(0.955, 0.030, 155)
        case (.gainWash, .lightHighContrast): return OKLCH(0.925, 0.045, 155)
        case (.gainWash, .dark): return OKLCH(0.290, 0.045, 155)
        case (.gainWash, .darkHighContrast): return OKLCH(0.320, 0.060, 155)

        case (.loss, .light): return OKLCH(0.545, 0.185, 27)
        case (.loss, .lightHighContrast): return OKLCH(0.440, 0.160, 30)
        case (.loss, .dark): return OKLCH(0.730, 0.140, 28)
        case (.loss, .darkHighContrast): return OKLCH(0.820, 0.110, 30)

        case (.lossWash, .light): return OKLCH(0.955, 0.022, 30)
        case (.lossWash, .lightHighContrast): return OKLCH(0.925, 0.040, 30)
        case (.lossWash, .dark): return OKLCH(0.290, 0.045, 30)
        case (.lossWash, .darkHighContrast): return OKLCH(0.320, 0.060, 30)

        case (.caution, .light): return OKLCH(0.530, 0.120, 68)
        case (.caution, .lightHighContrast): return OKLCH(0.450, 0.110, 66)
        case (.caution, .dark): return OKLCH(0.800, 0.130, 80)
        case (.caution, .darkHighContrast): return OKLCH(0.870, 0.110, 82)

        case (.dataNeutral, .light): return OKLCH(0.620, 0.012, h)
        case (.dataNeutral, .lightHighContrast): return OKLCH(0.500, 0.014, h)
        case (.dataNeutral, .dark): return OKLCH(0.620, 0.012, h)
        case (.dataNeutral, .darkHighContrast): return OKLCH(0.720, 0.012, h)

        case (.dataContext, .light): return OKLCH(0.860, 0.008, h)
        case (.dataContext, .lightHighContrast): return OKLCH(0.760, 0.010, h)
        case (.dataContext, .dark): return OKLCH(0.380, 0.010, h)
        case (.dataContext, .darkHighContrast): return OKLCH(0.480, 0.012, h)
        }
    }

    /// The pairings the palette promises, with the WCAG 2.2 minimum each must meet.
    /// 4.5 is SC 1.4.3 for text; 3.0 is SC 1.4.11 for marks and control edges that carry meaning.
    static let promises: [(foreground: ColorRole, background: ColorRole, minimum: Double)] = [
        (.text, .canvas, 4.5), (.text, .well, 4.5), (.text, .accentWash, 4.5), (.text, .attentionWash, 4.5),
        (.textSecondary, .canvas, 4.5), (.textSecondary, .well, 4.5), (.textSecondary, .accentWash, 4.5),
        (.accent, .canvas, 4.5), (.accent, .well, 4.5), (.accent, .accentWash, 4.5),
        (.attention, .canvas, 4.5), (.attention, .attentionWash, 4.5), (.attention, .well, 4.5),
        (.positive, .canvas, 4.5), (.positive, .well, 4.5),
        (.ruleStrong, .canvas, 3.0), (.dataNeutral, .canvas, 3.0), (.dataNeutral, .well, 3.0),
        (.accent, .dataNeutral, 1.4),
        (.gain, .canvas, 4.5), (.gain, .well, 4.5), (.gain, .gainWash, 4.5),
        (.loss, .canvas, 4.5), (.loss, .well, 4.5), (.loss, .lossWash, 4.5),
        (.caution, .canvas, 4.5), (.caution, .well, 4.5),
    ]

    /// Category colours. Each category keeps one hue wherever it appears: its icon, its band in the
    /// cash-flow diagram, its bar. Hues avoid the gain green and the loss red so a category is never
    /// read as a verdict, and avoid the ink hue so it is never read as a selection.
    enum CategoryHue: Int, CaseIterable, Sendable {
        case blue, teal, orange, magenta, amber, violet, olive, brown, sky, slate

        var angle: Double {
            switch self {
            case .blue: 245
            case .teal: 192
            case .orange: 52
            case .magenta: 345
            case .amber: 85
            case .violet: 305
            case .olive: 118
            case .brown: 40
            case .sky: 220
            case .slate: 265
            }
        }

        var chroma: Double {
            switch self {
            case .teal: 0.112
            case .sky, .olive: 0.125
            case .brown: 0.085
            case .slate: 0.025
            default: 0.160
            }
        }
    }

    static func category(_ hue: CategoryHue, _ appearance: Appearance) -> OKLCH {
        switch appearance {
        case .light: OKLCH(0.615, hue.chroma, hue.angle)
        case .lightHighContrast: OKLCH(0.500, hue.chroma, hue.angle)
        case .dark: OKLCH(0.730, hue.chroma * 0.9, hue.angle)
        case .darkHighContrast: OKLCH(0.820, hue.chroma * 0.8, hue.angle)
        }
    }

    /// The lead panel's paint, lighter at the top left. Each part of the app has its own, all equally deep, so its
    /// content always uses the dark appearance's roles. Petrol is the one people meet first.
    enum Lead: CaseIterable, Sendable {
        /// Home, Activity and Spending.
        case petrol
        /// Plan: a field after dark.
        case moss
        /// Cards: the last of a sunset.
        case plum
        /// Accounts: a harbour at night.
        case ink
        /// Investments: a ridge in the evening.
        case dusk

        private var hue: Double {
            switch self {
            case .petrol: 224
            case .moss: 168
            case .plum: 345
            case .ink: 258
            case .dusk: 292
            }
        }
        private var strength: Double {
            switch self {
            case .petrol: 0.062
            case .moss: 0.050
            case .plum, .ink, .dusk: 0.068
            }
        }
        var top: OKLCH { OKLCH(0.335, strength, hue) }
        var bottom: OKLCH { OKLCH(0.235, strength * 0.72, hue + 10) }
    }
    /// Roles drawn on the lead panel, checked against its lighter end.
    static let leadPromises: [(role: ColorRole, minimum: Double)] = [
        (.text, 4.5), (.textSecondary, 4.5), (.accent, 4.5), (.gain, 4.5), (.loss, 3.0), (.caution, 4.5),
    ]

    /// The text on a filled accent control. Checked against `accent` in every appearance.
    static func onAccent(_ appearance: Appearance) -> OKLCH {
        appearance.isDark ? value(.canvas, appearance) : OKLCH(0.995, 0.0, 0)
    }
}
