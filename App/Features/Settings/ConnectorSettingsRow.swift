import SwiftUI
import FinanceCloud

/// Turns the connector on, after saying what it shares, and shows the setup for each kind of app.
struct ConnectorSettingsRow: View {
    let state: AppState
    @State private var consenting = false
    @State private var renewing = false
    @State private var client = Client.claudeCode
    @State private var copied = false

    enum Client: String, CaseIterable, Identifiable {
        case claudeCode = "Claude Code", other = "Another app"
        var id: Self { self }

        func setup(port: UInt16, token: String) -> String {
            let address = "http://127.0.0.1:\(port)/mcp"
            return switch self {
            case .claudeCode: "claude mcp add --transport http --scope user stashed \(address) --header \"Authorization: Bearer \(token)\""
            case .other: "{\"mcpServers\": {\"stashed\": {\"type\": \"http\", \"url\": \"\(address)\", \"headers\": {\"Authorization\": \"Bearer \(token)\"}}}}"
            }
        }
    }

    var body: some View {
        let settings = state.feature(ConnectorSettings.self)
        VStack(alignment: .leading, spacing: Space.x3) {
            Caption("Other apps on this Mac")
            HStack(spacing: Space.x1) {
                Toggle("Let other apps look up figures", isOn: Binding(get: { settings.isOn }, set: { on in
                    if on { consenting = true } else { state.setConnector(on: false) }
                })).accessibilityIdentifier("connector-toggle")
                InfoSign("Works with Claude Code and other apps that can open a local MCP address with a token. ChatGPT and the Claude app’s custom connectors can’t. They connect from the internet, and Stashed answers only on this Mac.", about: "connected apps")
            }
            if settings.isOn {
                if let server = state.connector { ready(server.port, settings.token) } else { stopped }
            }
        }
        .sheet(isPresented: $consenting) { ConnectorConsentSheet(state: state) }
        .confirmationDialog("Make a new token?", isPresented: $renewing) {
            Button("New Token", role: .destructive) { state.renewConnector(); copied = false }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Every app you set up stops working until you set it up again.") }
    }

    @ViewBuilder private func ready(_ port: UInt16, _ token: String) -> some View {
        Label("Listening while Stashed is unlocked", systemImage: "checkmark.circle")
            .font(.role(.body)).foregroundStyle(.textSecondary).accessibilityIdentifier("connector-status")
        Picker("Set up", selection: $client) {
            ForEach(Client.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).accessibilityIdentifier("connector-client").onChange(of: client) { copied = false }
        Text(client.setup(port: port, token: "••••••••"))
            .font(.role(.caption)).monospaced().foregroundStyle(.textSecondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .accessibilityLabel("Setup text, with the token hidden").accessibilityIdentifier("connector-setup")
        HStack {
            Button(copied ? "Copied for a Minute" : "Copy with Token") {
                SensitivePasteboard.copy(client.setup(port: port, token: token))
                copied = true
            }
            .accessibilityIdentifier("connector-copy")
            .task(id: copied) {
                guard copied, (try? await Task.sleep(for: SensitivePasteboard.lifetime)) != nil else { return }
                copied = false
            }
            Button("New Token…") { renewing = true }.accessibilityIdentifier("connector-renew")
            InfoSign("The other app keeps the token in its own settings. Anyone who can read it can look figures up while Stashed is unlocked. A new token cuts them off.", about: "the token")
        }
    }

    @ViewBuilder private var stopped: some View {
        Label(state.connectorProblem ?? "Not listening", systemImage: "exclamationmark.triangle")
            .font(.role(.body)).foregroundStyle(.attention).accessibilityIdentifier("connector-status")
        HStack {
            Button("Try Again") { state.startConnector() }.accessibilityIdentifier("connector-retry")
            Button("Use Another Port") { state.renewConnector(moving: true) }.accessibilityIdentifier("connector-move")
                .help("Apps you set up earlier need the new setup text.")
        }
    }
}

struct ConnectorConsentSheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Let other apps look up figures?").font(.role(.heading))
            Text("Apps you give the token to can ask while Stashed is unlocked, without checking with you each time. They may pass replies to their own AI provider.")
                .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
            CloudConsentSheet.section("What they can get", [
                "Rounded totals, counts and changes.",
                "Today’s date, currency, months, standard categories and account types.",
                "Whether you have records from a merchant they name."
            ])
            CloudConsentSheet.section("What they never get", [
                "Exact amounts, balances, or merchant and account names.",
                "Merchants you made private or marked Never send, by name.",
                "Any way to change your records."
            ])
            Text("Every reply is written to Sharing history first.").font(.role(.caption)).foregroundStyle(.textSecondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Turn On") { state.setConnector(on: true); dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("connector-turn-on")
            }
        }
        .padding(Space.x6).frame(width: 480)
        .onChange(of: state.personalReady) { if !state.personalReady { dismiss() } }
    }
}
