import AppIntents
import SwiftUI

enum QuickDestination: String, AppEnum {
    case pulse, bills, portfolio, ask
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stashed screen")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pulse: "Financial pulse", .bills: "Recurring payments", .portfolio: "Investments", .ask: "Ask Stashed"
    ]
    init?(url: URL) {
        guard let choice = Self(rawValue: url.lastPathComponent),
              url.absoluteString == "stashed://open/" + choice.rawValue else { return nil }
        self = choice
    }
    @MainActor func open(in state: AppState) {
        guard state.isReady, !state.workspaceHidden, !state.isLocked else { return }
        switch self {
        case .pulse: state.destination = .pulse
        case .bills: state.destination = .recurring
        case .portfolio: state.destination = .portfolio
        case .ask: state.ask()
        }
    }
}

@MainActor @Observable
final class QuickNavigation {
    static let shared = QuickNavigation()
    var pending: QuickDestination?
    func deliver(to state: AppState) {
        guard let pending, state.isReady, !state.isLocked, !state.workspaceHidden else { return }
        self.pending = nil
        pending.open(in: state)
    }
}

struct OpenStashedScreen: AppIntent {
    static let title: LocalizedStringResource = "Open a Stashed screen"
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Screen") var screen: QuickDestination
    @MainActor func perform() async throws -> some IntentResult {
        QuickNavigation.shared.pending = screen
        return .result()
    }
}

struct StashedShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenStashedScreen(), phrases: ["Open \(\.$screen) in \(.applicationName)"],
                    shortTitle: "Open Stashed screen", systemImageName: "waveform.path.ecg")
    }
}
