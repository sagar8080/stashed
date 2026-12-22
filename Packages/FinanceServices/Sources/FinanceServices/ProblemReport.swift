import Foundation

/// A report about the app itself, for the person to read and pass on. Every line is written here from checked
/// numbers and names of code. Nothing from the workspace, and no text macOS or a crash supplied, is copied in.
public struct ProblemReport: Equatable, Sendable {
    public let version: String
    public let build: String
    public let system: OperatingSystemVersion
    public let chip: String
    public let memory: UInt64
    public let failures: [Failure]

    public init(version: String, build: String, system: OperatingSystemVersion, chip: String, memory: UInt64, failures: [Failure]) {
        self.version = version
        self.build = build
        self.system = system
        self.chip = chip
        self.memory = memory
        self.failures = failures
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text }

    /// A crash or a hang macOS recorded.
    public struct Failure: Equatable, Sendable {
        public enum Kind: String, Sendable { case crash = "Crash", hang = "Hang" }
        /// One place in the code: the program or library, and how far into it.
        public struct Frame: Equatable, Sendable {
            let binary: String
            let offset: UInt64
        }

        public let kind: Kind
        let version: String?
        let signal: Int?
        let exception: Int?
        let code: Int?
        let seconds: Double?
        let frames: [Frame]
    }

    public var text: String {
        var lines = ["Stashed problem report", "",
                     "Stashed \(Self.version(version) ?? "unknown") (\(Self.version(build) ?? "unknown"))",
                     "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
                     "\(Self.chip(chip) ?? "Unknown chip"), \(memory / 1_073_741_824) GB memory", ""]
        if failures.isEmpty { lines.append("macOS has no crashes or hangs to report.") }
        for failure in failures.prefix(10) {
            var heading = failure.kind.rawValue
            if let version = failure.version { heading += " in version \(version)" }
            if let seconds = failure.seconds { heading += ", \(seconds.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US_POSIX")))) seconds" }
            lines.append(heading)
            let numbers = [("exception", failure.exception), ("code", failure.code), ("signal", failure.signal)].compactMap { name, value in value.map { "\(name) \($0)" } }
            if !numbers.isEmpty { lines.append("  " + numbers.joined(separator: ", ")) }
            lines += failure.frames.map { "  \($0.binary) + \($0.offset)" }
            lines.append("")
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Reading what macOS recorded

    /// Reads crashes and hangs from MetricKit's JSON. Only numbers, version numbers and the names of known code
    /// come out; messages, reasons, regions, file paths and anything unexpected are left behind.
    public static func failures(in payload: Data) -> [Failure] {
        guard payload.count < 20_000_000, let root = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return [] }
        func read(_ key: String, _ kind: Failure.Kind) -> [Failure] {
            (root[key] as? [[String: Any]] ?? []).prefix(10).map { item in
                let meta = item["diagnosticMetaData"] as? [String: Any] ?? [:]
                return Failure(kind: kind, version: (meta["appVersion"] as? String).flatMap(version), signal: number(meta["signal"]),
                               exception: number(meta["exceptionType"]), code: number(meta["exceptionCode"]), seconds: kind == .hang ? seconds(meta["hangDuration"]) : nil,
                               frames: frames(item["callStackTree"]))
            }
        }
        return read("crashDiagnostics", .crash) + read("hangDiagnostics", .hang)
    }

    /// The first 40 places of the thread that failed, innermost first.
    private static func frames(_ tree: Any?) -> [Failure.Frame] {
        guard let stacks = (tree as? [String: Any])?["callStacks"] as? [[String: Any]] else { return [] }
        let blamed = stacks.first { ($0["threadAttributed"] as? Bool) == true } ?? stacks.first
        var frames: [Failure.Frame] = [], next = (blamed?["callStackRootFrames"] as? [[String: Any]])?.first
        while let frame = next, frames.count < 40 {
            if let name = (frame["binaryName"] as? String).flatMap(binary), let offset = (frame["offsetIntoBinaryTextSegment"] as? NSNumber)?.uint64Value {
                frames.append(.init(binary: name, offset: offset))
            }
            next = (frame["subFrames"] as? [[String: Any]])?.first
        }
        return frames
    }

    private static let own: Set<String> = ["Stashed", "Stashed.debug.dylib", "SQLCipher"]

    /// Stashed's own code by name; Apple's when it looks like a library's name. Everything else, such as a
    /// program or plug-in the person installed, becomes "other".
    static func binary(_ name: String) -> String? {
        if own.contains(name) { return name }
        let apple = ["AppKit", "SwiftUI", "SwiftUICore", "SwiftData", "Foundation", "CoreFoundation", "HIToolbox", "QuartzCore", "CoreGraphics", "CoreText",
                     "AttributeGraph", "Charts", "PDFKit", "Vision", "WidgetKit", "Security", "LocalAuthentication", "UserNotifications", "FoundationModels",
                     "Metal", "Combine", "CFNetwork", "Network", "dyld"]
        if apple.contains(name) || name.wholeMatch(of: /lib(system|swift|objc|dispatch|c\+\+|sqlite)[A-Za-z0-9_+]{0,30}(\.[0-9A-Z]{1,3})?\.dylib/) != nil { return name }
        return "other"
    }

    static func version(_ text: String) -> String? {
        text.wholeMatch(of: /[0-9]{1,6}(\.[0-9]{1,6}){0,3}/) == nil ? nil : text
    }

    static func chip(_ text: String) -> String? {
        text.wholeMatch(of: /Apple M[0-9]{1,2}( (Pro|Max|Ultra))?/) == nil ? nil : text
    }

    private static func number(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }

    /// MetricKit writes "20 sec" in the person's own number format.
    private static func seconds(_ value: Any?) -> Double? {
        guard let text = value as? String, let match = text.wholeMatch(of: /([0-9]{1,5})([.,][0-9]{1,6})?\s*(sec|s|ms)/) else { return nil }
        let amount = Double(match.1 + (match.2.map { "." + $0.dropFirst() } ?? "")) ?? 0
        return match.3 == "ms" ? amount / 1000 : amount
    }
}
