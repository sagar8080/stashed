import AppIntents
import SwiftUI

enum QuickDestination: String, AppEnum {
    case pulse, bills, portfolio, ask
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Stashed screen")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pulse: "Home", .bills: "Recurring payments", .portfolio: "Investments", .ask: "Ask Stashed"
    ]
    init?(url: URL) {
        guard let choice = Self(rawValue: url.lastPathComponent),
              url.absoluteString == "stashed://open/" + choice.rawValue else { return nil }
        self = choice
    }
    @MainActor func open(in state: AppState) {
        guard state.isReady, !state.workspaceHidden, !state.isLocked else { return }
        switch self {
        case .pulse: state.destination = .today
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
    /// An opened alert, by the ID in its notification. What it was about is in the workspace.
    var alert: UUID?
    func deliver(to state: AppState) {
        guard pending != nil || alert != nil, state.isReady, !state.isLocked, !state.workspaceHidden else { return }
        pending?.open(in: state)
        pending = nil
        if let alert { self.alert = nil; state.openAlert(alert) }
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
