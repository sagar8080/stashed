import SwiftUI

/// Linking banks through SimpleFIN Bridge, one thing to do at a time.
struct SimpleFINSetup<Footer: View>: View {
    let state: AppState
    @Binding var token: String
    @ViewBuilder let footer: () -> Footer
    @State private var typing = false

    private var ready: Bool { !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            if state.hasConnection {
                Label("SimpleFIN is connected", systemImage: "checkmark.circle").font(.role(.bodyStrong))
                Text("Sync posted transactions and current balances.").foregroundStyle(Color.textSecondary)
            } else {
                step(1, "Link your banks at SimpleFIN",
                     info: "SimpleFIN Bridge is a separate service that reads US and Canadian banks. It charges $1.50 a month or $15 a year plus tax, listed in December 2026. You sign in to your banks there, so Stashed never sees those passwords.") {
                    Link("Open SimpleFIN", destination: URL(string: "https://bridge.simplefin.org/simplefin/create")!)
                        .buttonStyle(PulseAction(primary: !ready)).accessibilityIdentifier("simplefin-open")
                }
                Rule()
                step(2, "Create a setup token there and copy it",
                     info: "A setup token is one long line of letters and numbers. It works once: Stashed trades it for read-only access and keeps that in your encrypted workspace.") { EmptyView() }
                Rule()
                step(3, ready ? "Token ready" : "Bring it here", done: ready) {
                    HStack(spacing: Space.x2) {
                        if ready { Button("Clear") { token = "" } }
                        else {
                            PasteButton(payloadType: String.self) { texts in
                                guard let text = texts.first else { return }
                                Task { @MainActor in token = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4_096)) }
                            }.accessibilityIdentifier("simplefin-paste")
                            Button("Type it") { typing.toggle() }.buttonStyle(TextLink())
                        }
                    }
                }
                if typing {
                    SecureField("Setup token", text: $token).textFieldStyle(.roundedBorder).accessibilityIdentifier("simplefin-token")
                }
            }
            footer()
        }
    }

    private func step(_ number: Int, _ title: String, info: String? = nil, done: Bool = false,
                      @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: Space.x3) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle.fill").font(.role(.figure))
                .foregroundStyle(done ? Color.positive : Color.accent).accessibilityHidden(true)
            HStack(spacing: Space.x1) {
                Text(title).font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                if let info { InfoSign(info, about: title) }
            }
            Spacer(minLength: Space.x2)
            action()
        }.frame(minHeight: 34).accessibilityElement(children: .contain)
    }
}
