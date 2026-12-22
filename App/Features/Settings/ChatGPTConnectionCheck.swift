import SwiftUI
import FinanceCloud
import FinanceCore
import FinanceIntelligence

/// A closed example with its own clock, currency, accounts, rows and
/// conversation. No caller can substitute a prompt, a file or the real book.
enum ChatGPTConnectionCheck {
    static let question = "How much did I spend this month?"
    static let cost = Decimal(1234) / 100

    static func example() -> AssistantBook {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.date(from: DateComponents(year: 2025, month: 10, day: 12))!
        let account = FinancialAccount(id: "example", name: "Example", institution: "", kind: .checking,
                                       currency: "USD", balance: 0, asOf: day)
        let purchase = LedgerTransaction(id: "purchase", accountID: account.id, date: day,
                                         merchant: "Example Market", amount: -cost, category: "Groceries")
        return AssistantBook(snapshot: .init(accounts: [account], transactions: [purchase]), currency: "USD",
                             accounts: [.init(id: account.id, name: account.name, kind: "checking")],
                             categories: ["Groceries"], recurring: [], today: day, calendar: calendar)
    }

    // Only a successful, grounded reply counts. Never display arbitrary model
    // text or a local fallback as a successful test of the connection.
    static func run(engine: any AssistantEngine, record: @escaping @Sendable (AssistantStep) async throws -> Void) async throws {
        guard engine.engine == .openAI else { throw CloudMerchantError.input }
        let book = example()
        let prompt = await book.opening(question: question)
        let toolbox = AssistantToolbox(book: book) { reply in
            try Task.checkCancellation()
            try await record(.init(title: "Connection test calculation", sent: reply.step.sent))
        }
        let conversation = engine.conversation(instructions: AssistantInstructions.text, toolbox: toolbox)
        try Task.checkCancellation()
        try await record(.init(title: "Connection test question", sent: prompt))
        var answer = ""
        for try await text in conversation.send(prompt) { answer = text }
        try Task.checkCancellation()
        let slots = await book.currentSlots()
        guard slots.validates(answer), slots.facts.enumerated().contains(where: {
            $0.element.value == .money(cost) && answer.contains("[F\($0.offset + 1)]")
        }) else { throw ChatGPTAnswerError.evidence }
    }
}

struct ChatGPTConnectionSheet: View {
    let state: AppState
    let plan: ChatGPTSelection
    @Environment(\.dismiss) private var dismiss
    @State private var preview = ""
    @State private var operation: Task<Void, Never>?
    @State private var runID: UUID?
    @State private var result: String?
    @State private var code = "idle"
    @State private var calculating = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Label("Test ChatGPT", systemImage: Destination.workbook.symbol).font(PS.heading)
            PulseNote("Try a made-up grocery purchase using your ChatGPT plan. Your accounts and conversations stay out of this test.")
            Text(ChatGPTConnectionCheck.question).font(PS.text).pulseTile(PS.tint)
            PulseNote("ChatGPT can ask for a rounded total and count. Stashed checks the answer and saves the test in your sharing history.")
            SharingDetails(content: preview).disabled(preview.isEmpty)
            if let result {
                Label(result, systemImage: code == "passed" ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.role(.bodyStrong)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chatgpt-check-" + code)
            } else if operation != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(calculating ? "Verifying the answer…" : "Checking the first request…").font(.role(.caption))
                }
            }
            HStack {
                PlanUsageLink()
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { operation?.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("chatgpt-check-close")
                if operation == nil && result == nil {
                    Button("Run test", action: run).disabled(preview.isEmpty || state.chatGPTSelection != plan)
                        .buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("chatgpt-check-run")
                }
            }
        }
        .padding(Space.x6).frame(width: 490)
        .task { preview = await ChatGPTConnectionCheck.example().opening(question: ChatGPTConnectionCheck.question) }
        .task(id: runID) {
            guard let id = runID else { return }
            do { try await Task.sleep(for: .seconds(75)) } catch { return }
            guard id == runID, !Task.isCancelled else { return }
            operation?.cancel()
            operation = nil
            runID = nil
            code = "timeout"
            result = "ChatGPT took too long to respond. You can close this test and try later."
        }
        .onDisappear { runID = nil; operation?.cancel() }
        .onChange(of: state.chatGPTSelection) { if state.chatGPTSelection != plan { operation?.cancel(); dismiss() } }
    }

    private func run() {
        guard operation == nil, result == nil, state.chatGPTSelection == plan else { return }
        let opened = state.session
        let engine = CloudEngines.chatGPTAssistant(model: plan.model, accessToken: state.planToken(for: plan, use: .connectionTest))
        let id = UUID()
        runID = id
        operation = Task {
            defer {
                if runID == id { operation = nil; runID = nil }
            }
            do {
                try await ChatGPTConnectionCheck.run(engine: engine) { step in
                    try await MainActor.run {
                        guard !Task.isCancelled, runID == id, state.session == opened, state.chatGPTSelection == plan else { throw CancellationError() }
                        try state.recordCloud(.init(sentAt: .now, engine: .openAI, step: step), session: opened)
                        if step.title == "Connection test calculation" { calculating = true }
                    }
                }
                guard !Task.isCancelled, runID == id, state.session == opened, state.chatGPTSelection == plan else { return }
                code = "passed"
                result = "Connected. ChatGPT requested the calculation and Stashed verified the amount."
            } catch {
                guard !Task.isCancelled, runID == id, state.session == opened, state.chatGPTSelection == plan else { return }
                if error as? CloudMerchantError == .credentials { state.chatGPTAccess.clear() }
                let stage = (error as? ChatGPTAnswerError)?.rawValue ?? (error as? CloudMerchantError)?.rawValue ?? "unavailable"
                code = (calculating ? "answer-" : "first-") + stage
                result = AppState.cloudProblem(error, engine: .openAI)
            }
        }
    }
}
