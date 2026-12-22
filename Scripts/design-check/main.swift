import Foundation

// Verifies the palette's promises (Palette.promises) in all four appearances and
// prints the resolved sRGB values. Run through Scripts/design-check.sh.

var failures: [String] = []
let verbose = CommandLine.arguments.contains("--table")

if verbose {
    let header = ["role"] + Appearance.allCases.map { "\($0)" }
    print(header.joined(separator: "\t"))
    for role in ColorRole.allCases {
        print(([role.rawValue] + Appearance.allCases.map { Palette.value(role, $0).hex }).joined(separator: "\t"))
    }
    for hue in Palette.CategoryHue.allCases {
        print((["category.\(hue)"] + Appearance.allCases.map { Palette.category(hue, $0).hex }).joined(separator: "\t"))
    }
    print("")
}

for appearance in Appearance.allCases {
    for promise in Palette.promises {
        let ratio = Palette.value(promise.foreground, appearance).contrast(with: Palette.value(promise.background, appearance))
        let line = String(format: "%-18@ %-14@ on %-14@ %5.2f:1 (needs %.1f)", "\(appearance)" as NSString,
                          promise.foreground.rawValue as NSString, promise.background.rawValue as NSString, ratio, promise.minimum)
        if ratio < promise.minimum { failures.append(line) } else if verbose { print(line) }
    }
    for hue in Palette.CategoryHue.allCases {
        for background in [ColorRole.canvas, .well] {
            let ratio = Palette.category(hue, appearance).contrast(with: Palette.value(background, appearance))
            let line = String(format: "%-18@ category %-9@ on %-8@ %5.2f:1 (needs 3.0)", "\(appearance)" as NSString,
                              "\(hue)" as NSString, background.rawValue as NSString, ratio)
            if ratio < 3.0 { failures.append(line) } else if verbose { print(line) }
        }
    }
    let onAccent = Palette.onAccent(appearance).contrast(with: Palette.value(.accent, appearance))
    if onAccent < 4.5 { failures.append("\(appearance) onAccent on accent \(String(format: "%.2f", onAccent)):1 (needs 4.5)") }
    else if verbose { print(String(format: "%-18@ onAccent on accent %5.2f:1", "\(appearance)" as NSString, onAccent)) }
}

// Lead panels are deep in every appearance, and their content takes the dark roles.
for lead in Palette.Lead.allCases {
    for contrast in [Appearance.dark, .darkHighContrast] {
        for promise in Palette.leadPromises {
            let ratio = Palette.value(promise.role, contrast).contrast(with: lead.top)
            let line = String(format: "%@ lead panel %-14@ %5.2f:1 (needs %.1f)", "\(lead)" as NSString, promise.role.rawValue as NSString, ratio, promise.minimum)
            if ratio < promise.minimum { failures.append(line) } else if verbose { print(line) }
        }
    }
}

if failures.isEmpty {
    print("Palette: every promised pairing meets its contrast minimum in light, dark and both Increase Contrast appearances.")
} else {
    print("Palette contrast failures:")
    failures.forEach { print("  " + $0) }
    exit(1)
}
