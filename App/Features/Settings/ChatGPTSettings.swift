import SwiftUI
import FinanceCloud

struct PlanUsageLink: View {
    var body: some View {
        Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
            .fixedSize().font(.role(.caption))
    }
}

extension AppState {
    var availableProviders: [IntelligenceSettings.CloudProvider] {
        IntelligenceSettings.CloudProvider.allCases.filter { $0 == .chatGPT || cloudStatus($0) == .available }
    }
}

struct AskProviderSettings: View {
    let state: AppState
    @State private var consentingAnswers: IntelligenceSettings.CloudProvider?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            ChatGPTSettings(state: state) { consentingAnswers = .chatGPT }
            Rule()
            Picker("Ask Stashed", selection: Binding(get: { state.answerProvider }, set: { provider in
                if let provider { consentingAnswers = provider }
                else { state.updateIntelligence { $0.answerProvider = nil; $0.claudeAnswers = false } }
            })) {
                Text("This Mac").tag(IntelligenceSettings.CloudProvider?.none)
                ForEach(state.availableProviders) { provider in
                    Text(provider.title).tag(Optional(provider)).disabled(state.cloudStatus(provider) != .available)
                }
            }.accessibilityIdentifier("answer-provider")
        }
        .sheet(item: $consentingAnswers) { AnswersConsentSheet(state: state, provider: $0) }
    }
}

struct AskProviderSheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Choose how to answer").font(.role(.heading))
            Text("This Mac answers locally. For cloud answers, you approve each question and Stashed calculates the figures on this Mac.")
                .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            Rule()
            ScrollView {
                AskProviderSettings(state: state)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 330)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.x6).frame(width: 500)
        .onChange(of: state.cloudModelsAllowed) { if !state.cloudModelsAllowed { dismiss() } }
    }
}

private struct ChatGPTSettings: View {
    @Bindable var state: AppState
    let useForAsk: () -> Void
    @State private var showingCheck = false
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack {
                Label("ChatGPT", systemImage: "bubble.left.and.text.bubble.right")
                    .font(.role(.bodyStrong))
                Spacer()
                if state.chatGPTBusy {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { state.chatGPTTask?.cancel() }
                } else if state.chatGPTProfiles.isEmpty {
                    Button("Continue with ChatGPT") { state.connectChatGPT() }
                        .accessibilityIdentifier("chatgpt-connect")
                } else {
                    PlanUsageLink()
                }
            }
            if state.chatGPTProfiles.isEmpty || state.activeChatGPT == nil {
                Text("Use an eligible Plus or Pro plan. Sign in with OpenAI in your browser. Stashed keeps account details in this workspace and sign-in tokens in Keychain. No financial records are shared when you connect.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if !state.chatGPTProfiles.isEmpty {
                VStack(alignment: .leading, spacing: Space.x2) {
                    ForEach(state.chatGPTProfiles) { profile in
                        account(profile)
                    }
                    HStack {
                        Button("Add another ChatGPT account") { state.connectChatGPT() }
                            .buttonStyle(.pressable).foregroundStyle(Color.accentColor)
                        Spacer()
                        if state.chatGPTSelection != nil {
                            Button("Test connection…") { showingCheck = true }
                                .accessibilityIdentifier("chatgpt-check-open")
                        }
                    }
                }
                .disabled(state.chatGPTBusy)
            }
            if let message = state.chatGPTMessage {
                Text(message).font(.role(.caption)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
            }
            if !state.intelligence.keyReferences.isEmpty {
                Text("Stashed no longer uses your saved developer credentials.").font(.role(.caption))
                Button("Remove old credentials…") { removing = true }
                    .confirmationDialog("Remove old AI credentials from Keychain?", isPresented: $removing) {
                        Button("Remove", role: .destructive) { Task { await state.removeLegacyCredentials() } }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text("This leaves your ChatGPT account and bank connections unchanged.") }
            }
        }
        .sheet(isPresented: $showingCheck) {
            if let plan = state.chatGPTSelection {
                ChatGPTConnectionSheet(state: state, plan: plan)
            }
        }
        .alert("You’re using your ChatGPT plan", isPresented: $state.welcomeChatGPT) {
            Button("Use for Ask…") {
                state.updateIntelligence { $0.chatGPT.welcomed = true }
                useForAsk()
            }
            Button("Got it", role: .cancel) { state.updateIntelligence { $0.chatGPT.welcomed = true } }
        } message: {
            Text("Approved requests use your ChatGPT plan or credits. You can manage usage in ChatGPT settings. Ask and merchant suggestions each need your permission.")
        }
    }

    @ViewBuilder private func account(_ profile: ChatGPTAccounts.Profile) -> some View {
        let active = state.activeChatGPT?.id == profile.id
        HStack {
            Label(profile.label, systemImage: active ? "checkmark.circle.fill" : "person.crop.circle")
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            if profile.credential == nil {
                Button(profile.needsPermission ? "Enable plan access" : "Continue with ChatGPT") { state.connectChatGPT(profile) }
            } else {
                Button(active ? "Refresh models" : "Switch") { state.refreshChatGPT(profile) }
                Button("Reconnect") { state.connectChatGPT(profile, reconnect: true) }
                    .help("Sign in again in your browser without reading the old Keychain password.")
                Button("Sign out") { state.signOutChatGPT(profile) }
                    .accessibilityIdentifier("chatgpt-sign-out")
            }
        }
        if active, let selection = profile.selection {
            Picker("ChatGPT model", selection: Binding(get: { selection }, set: state.selectChatGPTModel)) {
                ForEach(profile.models, id: \.slug) { model in
                    Text(model.displayName).tag(model.slug)
                }
            }.accessibilityIdentifier("chatgpt-model")
        } else if active {
            Text("Refresh models to check plan access.").font(.role(.caption)).foregroundStyle(.textSecondary)
        }
    }
}
