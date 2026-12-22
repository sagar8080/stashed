import FinanceServices
import SwiftUI

/// Finds out whether a newer Stashed has been published. It never downloads or installs one.
@MainActor @Observable
final class AppUpdates {
    enum Status: Equatable {
        case idle, checking
        case done(ReleaseCheck.Outcome)
        case failed(ReleaseCheck.Problem)
    }

    static let shared = AppUpdates()
    static let weekly = "updateChecks"
    private static let last = "lastUpdateCheck"
    private static let shown = "lastUpdateShown"

    private(set) var status = Status.idle
    let installed: ReleaseVersion
    private let release: ReleaseCheck
    private let defaults: UserDefaults

    init(release: ReleaseCheck = ReleaseCheck(), defaults: UserDefaults = .standard,
         installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") {
        self.release = release
        self.defaults = defaults
        self.installed = ReleaseVersion(installed) ?? ReleaseVersion("0")!
    }

    func check() async {
        guard status != .checking else { return }
        status = .checking
        do throws(ReleaseCheck.Problem) {
            status = .done(try await release.latest(installed: installed))
            defaults.set(Date.now, forKey: Self.last)
        } catch { status = .failed(error) }
    }

    /// Once a week when the person asked for it. True when there is a version they haven't been shown.
    func checkIfDue() async -> Bool {
        guard defaults.bool(forKey: Self.weekly) else { return false }
        if let last = defaults.object(forKey: Self.last) as? Date, abs(last.timeIntervalSinceNow) < 7 * 86_400 { return false }
        await check()
        guard case .done(.newer(let found)) = status, defaults.string(forKey: Self.shown) != found.version.description else { return false }
        defaults.set(found.version.description, forKey: Self.shown)
        return true
    }
}

struct UpdateWindow: View {
    let updates: AppUpdates
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack(alignment: .top, spacing: Space.x4) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(title).font(PS.title).accessibilityAddTraits(.isHeader)
                    Text(detail).font(.role(.body)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if updates.status == .checking { ProgressView().controlSize(.small) }
            }
            if case .done(.newer(let release)) = updates.status, !release.notes.isEmpty {
                ScrollView {
                    Text(Self.plain(release.notes)).font(.role(.body)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 220).reportSurface()
            }
            HStack {
                Spacer()
                if case .done(.newer(let release)) = updates.status {
                    Button("Open Release Page") { openURL(release.page) }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("update-open")
                } else {
                    Button("Check Again") { Task { await updates.check() } }.disabled(updates.status == .checking).accessibilityIdentifier("update-check")
                }
            }
        }
        .padding(PS.gap).frame(width: 540).fixedSize(horizontal: false, vertical: true)
        .background(PS.canvas).foregroundStyle(PS.ink).tint(PS.accent).buttonStyle(QuietButton())
    }

    private var title: String {
        switch updates.status {
        case .idle, .checking: "Checking for updates"
        case .done(.newer(let release)): "Stashed \(release.version.description) is available"
        case .done(.current): "Stashed is up to date"
        case .done(.none): "No releases yet"
        case .failed(.offline): "Couldn’t reach GitHub"
        case .failed(.busy): "GitHub is busy"
        case .failed(.unreadable): "Couldn’t read the answer"
        }
    }

    private var detail: String {
        let have = "You have \(updates.installed.description)."
        switch updates.status {
        case .done(.newer(let release)):
            return have + (release.published.map { " Published \($0.formatted(date: .long, time: .omitted))." } ?? "") + " Download it from the release page."
        case .failed(.offline): return have + " Check your internet connection."
        case .failed(.busy(let until)):
            return have + (until.map { " It answers again at \($0.formatted(date: .omitted, time: .shortened))." } ?? " Try again later.")
        case .failed(.unreadable): return have + " Try again later."
        default: return have
        }
    }

    /// Release notes as text: headings and lists without their marks, and no live links.
    static func plain(_ notes: String) -> AttributedString {
        let lines = notes.replacingOccurrences(of: "\r", with: "").split(separator: "\n", omittingEmptySubsequences: false).map { line -> AttributedString in
            var text = String(line)
            let heading = text.hasPrefix("#")
            if heading { text = String(text.drop { $0 == "#" || $0 == " " }) }
            else if text.hasPrefix("- ") || text.hasPrefix("* ") { text = "\u{2022} " + text.dropFirst(2) }
            var styled = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
            styled.link = nil
            if heading { styled.font = .role(.bodyStrong) }
            return styled
        }
        return lines.enumerated().reduce(into: AttributedString()) { result, line in
            if line.offset > 0 { result += AttributedString("\n") }
            result += line.element
        }
    }
}
