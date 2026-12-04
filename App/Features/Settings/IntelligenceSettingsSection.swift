import SwiftUI
import FinanceCloud
import FinanceIntelligence
import FoundationModels

/// Which engine suggests categories on this Mac, cloud help and its consent, the Never send
/// list and the log of everything sent.
struct IntelligenceSettingsSection: View {
    let state: AppState
    @State private var consenting: IntelligenceSettings.CloudProvider?
    @State private var consentingAnswers = false
    @State private var showingLog = false

    var body: some View {
        let tier = state.hardwareTier
        let memory = Measurement(value: Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824, unit: UnitInformationStorage.gibibytes)
        let ready = state.isReady && !state.isLocked
        VStack(alignment: .leading, spacing: 13) {
            Caption("Intelligence")
            LabeledContent("This Mac", value: memory.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))) + " of memory")
            Text(tier == .local
                 ? "This Mac has enough memory to run an open model itself. Until you choose one, Stashed uses Apple’s on-device model."
                 : "Stashed suggests categories with Apple’s on-device model. You can also turn on cloud help, which sends only cleaned merchant names.")
                .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Use Apple’s on-device model", isOn: Binding(get: { state.intelligence.useOnDeviceModel }, set: { on in
                state.updateIntelligence { $0.useOnDeviceModel = on }
            })).disabled(!ready || !SystemLanguageModel.default.isAvailable)
            if !SystemLanguageModel.default.isAvailable {
                Text("Apple’s on-device model is unavailable. Turn on Apple Intelligence in System Settings to use it.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if tier == .local {
                LocalModelSection(state: state)
            }
            if tier == .cloud {
                Picker("Cloud help", selection: Binding(get: { state.intelligence.cloudProvider }, set: { provider in
                    if let provider { consenting = provider } else { state.updateIntelligence { $0.cloudProvider = nil } }
                })) {
                    Text("Off").tag(IntelligenceSettings.CloudProvider?.none)
                    ForEach(IntelligenceSettings.CloudProvider.allCases) { provider in
                        Text(provider.engine.name).tag(Optional(provider)).disabled(state.cloudStatus(provider) != .available)
                    }
                }.disabled(!ready).accessibilityIdentifier("cloud-provider")
                if let provider = state.intelligence.cloudProvider, case .unavailable(let reason) = state.cloudStatus(provider) {
                    Text(reason).font(.role(.caption)).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle("Answer questions with Claude", isOn: Binding(get: { state.intelligence.claudeAnswers }, set: { on in
                if on { consentingAnswers = true } else { state.updateIntelligence { $0.claudeAnswers = false } }
            }))
            .disabled(!ready || (state.cloudStatus(.claude) != .available && !state.intelligence.claudeAnswers))
            .accessibilityIdentifier("claude-answers")
            if case .unavailable(let reason) = state.cloudStatus(.claude) {
                Text(reason).font(.role(.caption)).foregroundStyle(state.intelligence.claudeAnswers ? .attention : .textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("In Ask Stashed, Claude looks figures up with tools that run on this Mac. It gets rounded totals, never a merchant’s name, a date or an exact amount.")
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if state.intelligence.claudeAnswers {
                Toggle("Show each question before it’s sent", isOn: Binding(get: { state.intelligence.previewQuestions }, set: { on in
                    state.updateIntelligence { $0.previewQuestions = on }
                })).disabled(!ready)
            }
            if !state.intelligence.neverSend.isEmpty {
                Caption("Never send")
                ForEach(state.intelligence.neverSend.sorted { $0.value < $1.value }, id: \.key) { key, name in
                    HStack {
                        Text(name).font(.role(.body))
                        Spacer()
                        Button { state.updateIntelligence { $0.neverSend[key] = nil } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("Allow sending").accessibilityLabel("Allow sending \(name)")
                    }
                }
            }
            HStack {
                Button("Sent to the Cloud…") { showingLog = true }.disabled(!ready)
                Button("Forget Suggestions") { state.clearModelSuggestions() }
                    .disabled(!ready || state.modelSuggestions == ModelSuggestionCache())
                    .help("Model suggestions are kept so each merchant is asked about once. Forgetting them lets Stashed ask again.")
            }
        }
        .sheet(item: $consenting) { provider in CloudConsentSheet(state: state, provider: provider) }
        .sheet(isPresented: $consentingAnswers) { ClaudeAnswersConsentSheet(state: state) }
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
            Text("Turn on cloud help with \(provider.engine.name)?").font(.role(.heading))
            Text("When your own history can’t place a merchant, Stashed can ask \(provider.engine.name). You see each request before it’s sent.")
                .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
            Self.section("What is sent", [
                "Cleaned merchant names, such as “Blue Bottle Coffee”.",
                "A rough amount band, such as “10 to 50”.",
                "Your category names.",
            ])
            Self.section("What never leaves this Mac", [
                "Dates, exact amounts and balances.",
                "Accounts, account numbers and banks.",
                "Notes, statements and people’s names.",
                "Payments to people, checks, transfers, card payments and income.",
            ])
            Self.section("How \(provider == .claude ? "Anthropic" : "Apple") handles it", provider == .claude ? Self.anthropicHandling : [
                "Apple says requests aren’t stored, and outside researchers can inspect the servers.",
                "Your Apple Account handles access, with a daily limit.",
            ])
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Turn On") {
                    state.updateIntelligence { $0.cloudProvider = provider }
                    dismiss()
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("cloud-consent")
            }
        }
        .padding(26).frame(width: 480)
    }

    static let anthropicHandling = [
        "Requests are deleted within 30 days and aren’t used for training.",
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

/// Says exactly what Claude gets before it answers questions, and what never leaves the Mac.
struct ClaudeAnswersConsentSheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Answer questions with Claude?").font(.role(.heading))
            Text("Claude, from Anthropic, answers what you ask in Ask Stashed. It looks figures up with tools that run on this Mac, and Stashed writes the exact figures into its answer.")
                .font(.role(.body)).fixedSize(horizontal: false, vertical: true)
            CloudConsentSheet.section("What is sent", [
                "Your question, with names, email addresses and long numbers removed. You see it first.",
                "Totals by month, rounded, such as “Dining ≈690”, with counts and percent changes.",
                "Merchants as ids, such as “M4 (Dining)”, and accounts by kind, such as “A2 (credit card)”.",
                "Your category names. A name that could identify someone goes as an id.",
            ])
            CloudConsentSheet.section("What never leaves this Mac", [
                "Merchant names, transaction dates and exact amounts.",
                "Balances, account names, banks and account numbers.",
                "Notes, statements and people’s names.",
            ])
            CloudConsentSheet.section("How Anthropic handles it", CloudConsentSheet.anthropicHandling)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Turn On") {
                    state.updateIntelligence { $0.claudeAnswers = true }
                    dismiss()
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("claude-answers-consent")
            }
        }
        .padding(26).frame(width: 480)
    }
}

/// Every payload Stashed sent to a cloud engine, newest first, exactly as it left.
struct CloudLogSheet: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Sent to the Cloud").font(.role(.heading))
            if state.cloudLog.entries.isEmpty {
                Text("Nothing has been sent from this ledger.").font(.role(.body)).foregroundStyle(.textSecondary)
            } else {
                Text("Each request as it left this Mac. The time is recorded here only; requests carry none.")
                    .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                List(state.cloudLog.entries) { entry in
                    DisclosureGroup {
                        Text(entry.preview).font(.role(.code)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        HStack {
                            Text(entry.engine.name).font(.role(.bodyStrong))
                            Spacer()
                            Text(entry.summary).font(.role(.caption)).foregroundStyle(.textSecondary)
                            Text(entry.sentAt.formatted(date: .abbreviated, time: .shortened)).font(.role(.caption))
                                .foregroundStyle(.textSecondary).monospacedDigit()
                        }
                    }
                }.frame(minHeight: 260)
            }
            HStack {
                Button("Clear Log…") { confirmingClear = true }.disabled(state.cloudLog.entries.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(26).frame(width: 560)
        .confirmationDialog("Clear the log of what was sent?", isPresented: $confirmingClear) {
            Button("Clear Log", role: .destructive) { state.clearCloudLog() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the record from this Mac. It doesn’t recall anything already sent.") }
        .onChange(of: state.isLocked) { if state.isLocked { dismiss() } }
    }
}
