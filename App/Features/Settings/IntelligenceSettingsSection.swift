import SwiftUI
import FinanceCloud
import FinanceIntelligence
import FoundationModels

/// Which engine suggests categories on this Mac, cloud help and its consent, the Never send
/// list and the log of everything sent.
struct IntelligenceSettingsSection: View {
    let state: AppState
    @State private var consenting: IntelligenceSettings.CloudProvider?
    @State private var showingLog = false

    var body: some View {
        let tier = state.hardwareTier
        let memory = Measurement(value: Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824, unit: UnitInformationStorage.gibibytes)
        let ready = state.isReady && !state.isLocked
        VStack(alignment: .leading, spacing: Space.x3) {
            Label("Assistants and suggestions", systemImage: Destination.workbook.symbol).font(PS.heading)
            if state.intelligence.privacySettingsUnavailable {
                Text("Saved privacy preferences could not be read. Model requests are disabled. Restore a trusted workspace backup to recover your settings.")
                    .font(.role(.body)).foregroundStyle(Color.attention)
            }
            LabeledContent("This Mac", value: memory.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))) + " of memory")
            LabeledContent("Automatic suggestions", value: state.purchaseEngine?.engine.name ?? "Rules and history")
                .accessibilityIdentifier("intelligence-automatic")
            LabeledContent("Merchant review", value: state.reviewProvider?.title ?? state.reviewEngine?.name ?? "Rules and history")
                .accessibilityIdentifier("intelligence-review")
            Toggle("Categorize unclassified purchases on this Mac", isOn: Binding(
                get: { state.intelligence.classifyPlaidPurchases },
                set: { on in state.updateIntelligence { $0.classifyPlaidPurchases = on } }
            )).disabled(!ready).accessibilityIdentifier("local-plaid-categories")
            Text("Your edits and specific bank categories come first. Rules and merchant history work on every Mac. Automatic suggestions stay on this Mac.")
                .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Use Apple’s on-device model", isOn: Binding(get: { state.intelligence.useOnDeviceModel }, set: { on in
                state.updateIntelligence { $0.useOnDeviceModel = on }
            })).disabled(!ready || !SystemLanguageModel.default.isAvailable)
            if !SystemLanguageModel.default.isAvailable {
                Text("Apple Intelligence is unavailable on this Mac. You can still review purchases and use optional cloud suggestions.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if tier == .local {
                DisclosureGroup("Downloaded models") { LocalModelSection(state: state) }
            } else {
                Text("Downloaded models require 24 GB of memory. Cloud review has no memory requirement.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary)
            }
            if state.personalReady {
                Rule()
                Caption("Connected intelligence")
                AskProviderSettings(state: state)
                Picker("Merchant suggestions", selection: Binding(get: { state.reviewProvider }, set: { provider in
                    if let provider { consenting = provider } else { state.updateIntelligence { $0.cloudProvider = nil } }
                })) {
                    Text("Off").tag(IntelligenceSettings.CloudProvider?.none)
                    ForEach(state.availableProviders) { provider in
                        Text(provider.title).tag(Optional(provider)).disabled(state.cloudStatus(provider) != .available)
                    }
                }.disabled(state.suggesting != nil).accessibilityIdentifier("cloud-provider")
                Text("Ask can explain changes and answer follow-ups. Stashed calculates each figure locally. Review cloud questions and merchant requests before sending.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if !state.intelligence.neverSend.isEmpty {
                Caption("Never send")
                let privacy = HistoricalMerchantPrivacy(state)
                let visible = state.intelligence.neverSend.filter {
                    !state.overlay.privateMerchants.contains($0.key) && privacy.display($0.value) == $0.value
                }
                if visible.count < state.intelligence.neverSend.count {
                    Label(HistoricalMerchantPrivacy.label, systemImage: "lock")
                        .help("Unhide a private merchant before changing its sending preference.")
                }
                ForEach(visible.sorted { $0.value < $1.value }, id: \.key) { key, name in
                    HStack {
                        Text(name).font(.role(.body))
                        Spacer()
                        Button { state.updateIntelligence { $0.neverSend[key] = nil } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Allow sending").accessibilityLabel("Allow sending \(name)")
                    }
                }
            }
            HStack {
                Button("Sharing history…") { showingLog = true }.disabled(!ready)
                Button("Forget Suggestions") { state.clearModelSuggestions() }
                    .disabled(!ready || state.modelSuggestions == ModelSuggestionCache())
                    .help("Model suggestions are kept so each merchant is asked about once. Forgetting them lets Stashed ask again.")
            }
        }
        .disabled(state.intelligence.privacySettingsUnavailable)
        .sheet(item: $consenting) { provider in CloudConsentSheet(state: state, provider: provider) }
        .sheet(isPresented: $showingLog) { CloudLogSheet(state: state) }
    }
}

/// Names the provider and says exactly what leaves the Mac before cloud help is turned on,
/// as App Store guideline 5.1.2(i) asks.
struct CloudConsentSheet: View {
    let state: AppState
    let provider: IntelligenceSettings.CloudProvider
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Use \(provider.title) for Review?").font(.role(.heading))
            Text("When your own history can’t place a merchant, Stashed can ask \(provider.engine.name). You see each request before it’s sent.")
                .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
            Self.section("What is sent", [
                "Cleaned merchant names, such as “Blue Bottle Coffee”.",
                "A rough amount band, such as “10 to 50”.",
                "Built-in spending categories and random item IDs.",
            ])
            Self.section("What never leaves this Mac", [
                "Dates, exact amounts and balances.",
                "Accounts, account numbers and banks.",
                "Notes, statements and people’s names.",
                "Payments to people, checks, transfers, card payments and income.",
            ])
            if provider == .chatGPT {
                Self.section("Your ChatGPT plan", [
                    "Approved requests use your plan or credits. OpenAI processes them under your account settings.",
                    "Merchant suggestions stay optional. You choose which to apply."
                ])
                PlanUsageLink()
            } else {
                Self.section("Provider access", provider == .claude ? Self.anthropicHandling : [
                    "Apple Private Cloud Compute uses your Apple Account.",
                ])
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                ProviderConsentButton(state: state, provider: provider, forAsk: false)
            }
        }
        .padding(Space.x6).frame(width: 480)
    }

    static let anthropicHandling = [
        "Retention depends on the provider’s policies and account settings.",
        "Your Mac proves it’s running a genuine copy of Stashed. Anthropic sees your IP address, not who you are.",
        "Claude can’t search the web or run code for these requests.",
    ]

    static func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Text(title).font(.role(.bodyStrong))
            ForEach(lines, id: \.self) { line in
                Label { Text(line).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "minus").foregroundStyle(.textTertiary) }
                    .font(.role(.body)).labelStyle(.titleAndIcon)
            }
        }
    }
}

/// Answering questions and suggesting categories have independent permissions.
struct AnswersConsentSheet: View {
    let state: AppState
    let provider: IntelligenceSettings.CloudProvider
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Answer questions with \(provider.title)?").font(.role(.heading))
            Text("Stashed calculates figures on this Mac. The model can request read-only comparisons and explain the results. It cannot change your records or move money.")
                .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
            CloudConsentSheet.section("What you share", [
                "Each question after a preview. Check for personal details in your own words.",
                "Today’s date, currency, available months, standard categories and account types.",
                "Rounded totals, counts, changes and substitute names for accounts, merchants and custom categories."
            ])
            CloudConsentSheet.section("Follow-up questions", [
                provider != .chatGPT ? "The model uses this page’s active conversation." :
                    "The provider may receive the opening context and up to three previous questions with their lookup results.",
                provider == .chatGPT ? "Each question can use your plan or credits several times. OpenAI processes requests under your account settings." :
                    "Processing and retention depend on the provider.",
                "Changing providers or locking Stashed clears the active conversation. Saved answers stay in the encrypted workbook."
            ])
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if provider == .chatGPT { PlanUsageLink() }
                ProviderConsentButton(state: state, provider: provider, forAsk: true)
            }
        }
        .padding(Space.x6).frame(width: 480)
        .onChange(of: state.personalReady) { if !state.personalReady { dismiss() } }
    }
}

/// Availability does not prove that the provider will authorize this app.
/// A late response can never opt a different account or workspace in.
private struct ProviderConsentButton: View {
    let state: AppState
    let provider: IntelligenceSettings.CloudProvider
    let forAsk: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var checking = false
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        if let failure { Text(failure).font(.role(.caption)).foregroundStyle(.attention) }
        if checking { ProgressView().controlSize(.small) }
        Button(forAsk ? "Use for Ask" : "Turn On") {
            let opened = state.session, plan = state.chatGPTSelection
            checking = true
            task = Task {
                defer { checking = false }
                guard state.cloudModelsAllowed, state.cloudStatus(provider) == .available else { dismiss(); return }
                do {
                    if provider == .claude { try await CloudEngines.prepareClaude(clientID: AppState.claudeClientID) }
                    if provider == .privateCloudCompute, case .unavailable(let reason) = CloudEngines.privateCloudComputeStatus {
                        failure = reason
                        return
                    }
                } catch {
                    failure = AppState.cloudProblem(error, engine: provider.engine)
                    return
                }
                guard !Task.isCancelled, state.session == opened, state.cloudModelsAllowed,
                      state.cloudStatus(provider) == .available, plan == state.chatGPTSelection else { dismiss(); return }
                state.updateIntelligence {
                    if forAsk { $0.answerProvider = provider; $0.claudeAnswers = false }
                    else { $0.cloudProvider = provider }
                }
                dismiss()
            }
        }.keyboardShortcut(.defaultAction).disabled(checking)
            .accessibilityIdentifier(forAsk ? "answer-provider-consent" : "cloud-consent")
            .onDisappear { task?.cancel() }
            .onChange(of: state.personalReady) { if !state.personalReady { dismiss() } }
    }
}

/// Every payload Stashed sent to a cloud engine, newest first, with current privacy labels.
struct CloudLogSheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingClear = false

    var body: some View {
        let privacy = HistoricalMerchantPrivacy(state)
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Sharing history").font(.role(.heading))
            if state.cloudLog.entries.isEmpty {
                Text("Nothing has been shared from this workspace.").font(.role(.body)).foregroundStyle(.textSecondary)
            } else {
                Text(state.overlay.privateMerchants.isEmpty
                     ? "Review what Stashed prepared for each assistant. A request can appear here even if it failed."
                     : "Private merchant names are masked here. Hiding a name doesn’t change what was already sent.")
                    .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                List(state.cloudLog.entries) { entry in
                    DisclosureGroup {
                        SharingDetails(content: privacy.display(entry.preview))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        HStack {
                            Text(entry.engine.name).font(.role(.bodyStrong))
                            Spacer()
                            Text(privacy.display(entry.summary)).font(.role(.caption)).foregroundStyle(.textSecondary)
                            Text(entry.sentAt.formatted(date: .abbreviated, time: .shortened)).font(.role(.caption))
                                .foregroundStyle(.textSecondary).monospacedDigit()
                        }
                    }
                }.frame(minHeight: 260)
            }
            HStack {
                if state.activeChatGPT != nil { PlanUsageLink() }
                Button("Clear Log…") { confirmingClear = true }.disabled(state.cloudLog.entries.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.x6).frame(width: 560)
        .confirmationDialog("Clear the log of what was sent?", isPresented: $confirmingClear) {
            Button("Clear Log", role: .destructive) { state.clearCloudLog() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the record from this Mac. It doesn’t recall anything already sent.") }
        .onChange(of: state.isLocked) { if state.isLocked { dismiss() } }
    }
}
