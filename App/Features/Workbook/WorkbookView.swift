import SwiftUI
import FinanceCore
import FinanceIntelligence

/// Old workbook and cloud log text predates the current ledger labels. Match complete
/// names and their known aliases in that text without changing any saved records.
struct HistoricalMerchantPrivacy: Sendable {
    private var names: [String: [[String]]] = [:]
    static let label = LedgerOverlay.privateLabel

    @MainActor init(_ state: AppState) {
        self = state.merchantRedactions
        add(Set(state.overlay.privateMerchants.compactMap { state.intelligence.neverSend[$0] }))
    }

    init(snapshot: LedgerSnapshot, overlay: LedgerOverlay) {
        guard !overlay.privateMerchants.isEmpty else { return }
        var aliases = overlay.privateMerchants
        var descriptors = Set<String>()
        for row in snapshot.transactions where overlay.isPrivate(row) {
            descriptors.insert(row.merchant)
            if let edit = overlay.edits[row.ledgerKey]?.merchant { descriptors.insert(edit) }
            if let name = overlay.rules.first(where: { $0.matches(row) })?.merchant { descriptors.insert(name) }
        }
        for raw in descriptors {
            aliases.insert(raw)
            aliases.insert(MerchantName.display(raw))
            if let cleaned = PrivacyGate.clean(raw) { aliases.insert(cleaned) }
        }
        add(aliases)
    }

    @MainActor static func outbound(_ state: AppState) -> Self {
        var privacy = Self(state)
        privacy.add(Set(state.intelligence.neverSend.keys).union(state.intelligence.neverSend.values))
        return privacy
    }

    private mutating func add(_ aliases: Set<String>) {
        var seen = Set<[String]>()
        for alias in aliases {
            let words = Self.words(alias).map(Self.fold)
            if let first = words.first, seen.insert(words).inserted { names[first, default: []].append(words) }
        }
    }

    private static func words(_ text: String) -> [Substring] {
        text.split { !$0.isLetter && !$0.isNumber }
    }

    private static func fold(_ word: Substring) -> String {
        String(word).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    func display(_ text: String) -> String {
        guard !names.isEmpty else { return text }
        let tokens = Self.words(text)
        let words = tokens.map(Self.fold)
        var result = ""
        var start = text.startIndex
        for index in words.indices where tokens[index].startIndex >= start {
            guard let matches = names[words[index]],
                  let longest = matches.filter({ words[index...].starts(with: $0) }).map(\.count).max() else { continue }
            result.append(contentsOf: text[start..<tokens[index].startIndex])
            result += Self.label
            start = tokens[index + longest - 1].endIndex
        }
        guard start > text.startIndex else { return text }
        result.append(contentsOf: text[start...])
        return result
    }

    func title(_ page: Workbook.Page) -> String {
        // Redact before shortening. A generated title can end in the middle of a name.
        if let question = page.entries.first?.question, page.title == Workbook.title(for: question) {
            return Workbook.title(for: display(question))
        }
        return display(page.title)
    }
}

struct WorkbookView: View {
    let state: AppState

    var body: some View {
        // Decide where to put the chart before laying it out. Rendering inline first
        // and moving it to the side afterwards builds a second copy on wide windows.
        let privacy = HistoricalMerchantPrivacy(state)
        GeometryReader { geometry in
            WorkbookContent(state: state, privacy: privacy, availableWidth: geometry.size.width)
        }
        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset).frame(maxWidth: .infinity)
    }
}

/// Ask Stashed as a workbook. Each page keeps its questions in the order they were asked, each
/// with its answer and the working behind it: how the question was read, tables of exact
/// figures, and every message that left this Mac. The question field stays at the foot.
private struct WorkbookContent: View {
    @Bindable var state: AppState
    let privacy: HistoricalMerchantPrivacy
    @State private var selected: UUID?
    @State private var history = false
    let availableWidth: CGFloat
    @State private var search = ""
    @State private var drafts: [UUID: String] = [:]
    @State private var text = ""
    @State private var preparation: Task<Void, Never>?
    @State private var preparationID: UUID?
    private var preparing: Bool { preparationID != nil }
    @State private var choosingProvider = false
    @State private var pendingChat: ChatPrompt?
    @State private var problem: String?
    /// The one thing missing from a change the person asked for.
    @State private var clarification: String?
    @State private var renaming: Workbook.Page?
    @State private var deleting: Workbook.Page?
    @FocusState private var focused: Bool

    struct ChatPrompt: Identifiable {
        let id = UUID()
        let page: UUID
        let chatID: UUID
        let engine: Engine
        let question: String
        let prompt: String
        let reviewedQuestion: String
        var replacing: UUID?
    }

    private var page: Workbook.Page? { state.workbook.page(selected ?? state.workbook.lastConversation) ?? state.workbook.pages.last }
    private var chat: AssistantChat? { page.flatMap { state.assistantChats[$0.id] } }
    private var isBusy: Bool { preparing || pendingChat != nil || chat?.isWriting == true }

    private var isStart: Bool {
        guard chat?.activeTurn == nil else { return false }
        return page?.entries.isEmpty ?? true
    }

    private var canAsk: Bool {
        !isBusy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !state.snapshot.accounts.isEmpty
    }

    private var showEvidence: Bool {
        guard availableWidth >= 1020, !isBusy, let last = page?.entries.last,
              case .claude(let answer) = last.answer else { return false }
        return !answer.text.isEmpty && answer.tables.contains { $0.presentation(currency: answer.currency) != nil }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if isStart {
                start
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.x8) {
                            if let page { entries(page) }
                            Color.clear.frame(height: 1).id("workbook-end")
                        }
                        .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x6)
                        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .onAppear {
                        // A saved conversation should open at the answer, above the supporting charts.
                        guard chat?.activeTurn == nil, let last = page?.entries.last else { return }
                        if case .claude(let answer) = last.answer, answer.problem != nil { return }
                        proxy.scrollTo(last.id, anchor: .top)
                    }
                    .onChange(of: availableWidth) {
                        // A long previous answer can reflow by several screens. Keep the
                        // latest failed turn's retry controls in reach through that reflow.
                        guard let last = page?.entries.last, case .claude(let answer) = last.answer,
                              answer.problem != nil, chat?.isWriting != true else { return }
                        proxy.scrollTo("workbook-end", anchor: .bottom)
                    }
                    // A new answer opens at its question, as a notebook does, not at the foot of a long table.
                    .onChange(of: page?.entries.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .top) } }
                    .onChange(of: chat?.turns.last?.id) {
                        if let turn = chat?.activeTurn {
                            if let replaced = turn.replaces { proxy.scrollTo(replaced, anchor: .top) }
                            else { proxy.scrollTo("live-\(turn.id)", anchor: .top) }
                        }
                    }
                    .onChange(of: page?.id) { if let id = page?.entries.last?.id { proxy.scrollTo(id, anchor: .top) } }
                }
            }
            composer
        }
    }

    var body: some View {
        VStack(spacing: Space.x2) {
            header
            HStack(alignment: .top, spacing: PS.gap) {
                conversation.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PS.panel, in: RoundedRectangle(cornerRadius: PS.radius))
                    .clipShape(RoundedRectangle(cornerRadius: PS.radius))
                if showEvidence, let last = page?.entries.last, case .claude(let answer) = last.answer {
                    VStack(alignment: .leading, spacing: Space.x5) {
                        Label("Behind the answer", systemImage: "square.3.layers.3d")
                            .font(PS.strong).foregroundStyle(PS.accent)
                        ScrollView {
                            VStack(alignment: .leading, spacing: Space.x5) {
                                ForEach(Array(answer.tables.enumerated()), id: \.offset) { _, table in
                                    if let result = table.presentation(currency: answer.currency) {
                                        Text(privacy.display(table.title)).font(PS.heading)
                                        AnswerVisual(state: state, result: result, columns: table.columns,
                                                     currency: answer.currency, privacy: privacy, snapshot: answer.snapshot)
                                    }
                                }
                            }
                        }.id(last.id)
                        Divider()
                        Button("View transactions") { state.openLedger(allTime: true) }.buttonStyle(.pressable).foregroundStyle(PS.accent)
                    }.pulseCard().frame(width: min(485, availableWidth * 0.36))
                }
            }
            .padding(.horizontal, Metrics.screenInset).padding(.bottom, Space.x6)
        }
        .onDisappear { stopPreparing() }
        .onChange(of: state.currency) { stopPreparing(); pendingChat = nil }
        .onChange(of: state.isLocked) {
            stopPreparing()
            text = ""; drafts = [:]; pendingChat = nil; search = ""; selected = nil; history = false
        }
        .onChange(of: isStart) { focused = true }
        .onAppear {
            if selected == nil { selected = page?.id }
            if let draft = state.pulseQuestion { text = draft; state.pulseQuestion = nil }
            focused = true
        }
        .onChange(of: state.askRequest) { focused = true }
        .onChange(of: state.overlay.privateMerchants) { renaming = nil; deleting = nil; pendingChat = nil }
        .onChange(of: state.intelligence) { pendingChat = nil }
        .onChange(of: state.ledgerRevision) {
            if pendingChat != nil, state.isReady, !state.isLocked {
                problem = "Records changed. Ask again to review the updated question."
            }
            pendingChat = nil
        }
        .sheet(isPresented: $choosingProvider) {
            if state.cloudModelsAllowed { AskProviderSheet(state: state) }
        }
        // Keep approval out of the split view's minimum size. Even a short
        // disclosure can wrap to hundreds of lines during a narrow sizing pass.
        .sheet(item: $pendingChat) { item in
            if state.cloudModelsAllowed {
                chatPreview(item)
            }
        }
        .sheet(item: $renaming) { page in
            RenamePageSheet(title: privacy.title(page) == page.title ? page.title : "") { state.renameWorkbookPage(page.id, to: $0) }
        }
        .confirmationDialog(deleting.map { "Delete “\(privacy.title($0))”?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete conversation", role: .destructive) {
                if let deleting {
                    state.removeWorkbookPage(deleting.id)
                    drafts[deleting.id] = nil
                    if selected == deleting.id {
                        selected = state.workbook.pages.last?.id
                        text = selected.flatMap { drafts[$0] } ?? ""
                    }
                }
                deleting = nil
            }
        } message: {
            Text("Its questions and answers are removed from this Mac. Anything already sent stays listed in Settings, under Sharing history.")
        }
    }

    // MARK: Pages

    private var header: some View {
        HStack(spacing: Space.x3) {
            Text("Ask Stashed").font(availableWidth < 620 ? PS.amount : PS.title).lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1).accessibilityAddTraits(.isHeader)
            if let page, !isStart, availableWidth > 780 {
                Text(privacy.title(page)).font(.role(.body)).foregroundStyle(.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { history = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                .buttonStyle(.pressable).foregroundStyle(PS.secondary)
                .disabled(isBusy).accessibilityIdentifier("ask-history")
                .popover(isPresented: $history) { historyList }
            Button { newPage() } label: { Label("New chat", systemImage: "plus") }.buttonStyle(PulseAction())
                .disabled(isBusy).help("Start a new conversation.")
                .accessibilityIdentifier("workbook-new-page")
            if let page {
                Menu {
                    Button("Rename…") { renaming = page }
                    Button("Delete conversation…", role: .destructive) { deleting = page }
                } label: { Label("Conversation actions", systemImage: "ellipsis.circle") }
                .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                .disabled(isBusy).accessibilityLabel("Conversation actions")
            }
        }
        .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x3)
        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    private var historyList: some View {
        let pages = state.workbook.pages.reversed().filter { item in
            search.isEmpty || privacy.title(item).localizedStandardContains(search) ||
                item.entries.contains { privacy.display($0.question).localizedStandardContains(search) }
        }
        return VStack(alignment: .leading, spacing: Space.x3) {
            TextField("Search conversations", text: $search).accessibilityLabel("Search conversations").textFieldStyle(.roundedBorder)
            if pages.isEmpty { Caption(search.isEmpty ? "No saved conversations" : "No matching conversations") }
            ScrollView {
                LazyVStack(spacing: Space.x1) {
                    ForEach(pages) { item in
                        Button { switchTo(item.id); history = false } label: {
                            HStack {
                                Text(privacy.title(item)).lineLimit(1)
                                Spacer()
                                if let date = item.entries.last?.asked { Caption(date.formatted(date: .abbreviated, time: .omitted)) }
                            }
                            .padding(Space.x2).contentShape(Rectangle())
                            .background(item.id == page?.id ? Color.accentWash : Color.clear, in: RoundedRectangle(cornerRadius: Radius.element))
                        }
                        .buttonStyle(.row).accessibilityAddTraits(item.id == page?.id ? .isSelected : [])
                        .contextMenu {
                            Button("Rename…") { history = false; renaming = item }
                            Button("Delete…", role: .destructive) { history = false; deleting = item }
                        }
                    }
                }
            }
        }
        .padding(Space.x4).frame(width: 380, height: 320)
        .onDisappear { search = "" }
    }

    private func switchTo(_ id: UUID?) {
        if let old = page?.id { drafts[old] = text }
        selected = id
        text = id.flatMap { drafts[$0] } ?? ""
        problem = nil
        clarification = nil
        focused = true
    }

    private func newPage() {
        if let page, page.entries.isEmpty { focused = true; return }
        guard let id = state.addWorkbookPage() else { return }
        switchTo(id)
    }

    // MARK: Answers

    private func entries(_ page: Workbook.Page) -> some View {
        let live = chat?.activeTurn
        return VStack(alignment: .leading, spacing: Space.x8) {
            LazyVStack(alignment: .leading, spacing: Space.x8) {
                ForEach(page.entries) { entry in
                    VStack(alignment: .leading, spacing: Space.x8) {
                        if let turn = live, turn.replaces == entry.id, let chat {
                            WorkbookLiveAnswer(turn: turn, rendering: chat.render(turn), privacy: privacy)
                                .id("live-\(turn.id)")
                        } else {
                            WorkbookEntryView(state: state, entry: entry, page: page.id, privacy: privacy, isBusy: isBusy,
                                              evidenceInPanel: entry.id == page.entries.last?.id && showEvidence,
                                              askAgain: { askAgain(entry, on: page.id) },
                                              askHere: { askAgain(entry, on: page.id, local: true) })
                        }
                        Rule()
                    }
                    .id(entry.id)
                }
            }
            // Keep the ephemeral row outside SwiftUI’s lazy history cache.
            if let chat, let turn = live, turn.replaces == nil {
                WorkbookLiveAnswer(turn: turn, rendering: chat.render(turn), privacy: privacy)
                    .id("live-\(turn.id)")
            }
        }
    }

    private var start: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x6) {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Image(systemName: Destination.workbook.symbol).font(PS.large).foregroundStyle(PS.accent)
                    Text("What’s on your mind?").font(PS.title).accessibilityAddTraits(.isHeader)
                    Text("Ask in your own words or start with a question below.")
                        .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: Space.x3) {
                    if state.snapshot.accounts.isEmpty { Caption("Add an account to start asking questions.") }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.x3), GridItem(.flexible(), spacing: Space.x3)], spacing: Space.x3) {
                        ForEach(state.workbookSuggestions, id: \.self) { suggestion in
                            let kind = Self.kind(of: suggestion)
                            Button {
                                text = suggestion
                                ask()
                            } label: {
                                HStack(alignment: .top, spacing: Space.x3) {
                                    Image(systemName: kind.symbol).font(.role(.heading)).foregroundStyle(.accent)
                                        .frame(width: Metrics.minimumTarget, alignment: .leading)
                                    VStack(alignment: .leading, spacing: Space.x1) {
                                        Text(suggestion).font(PS.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                        Caption(kind.shows)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(Space.x4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(PS.soft, in: RoundedRectangle(cornerRadius: 16))
                            }
                            .buttonStyle(.row).disabled(isBusy || state.snapshot.accounts.isEmpty)
                        }
                    }
                    .accessibilityElement(children: .contain).accessibilityLabel("Suggested questions")
                }
            }
            .frame(maxWidth: WorkbookEntryView.measure, alignment: .leading)
            .padding(.horizontal, Metrics.screenInset).padding(.top, Space.x6).padding(.bottom, Space.x6)
            .frame(maxWidth: .infinity)
        }
    }

    /// What a suggested question's answer looks like, so the card says what to expect.
    private static func kind(of question: String) -> (symbol: String, shows: String) {
        let text = question.lowercased()
        if PlanningQuestion(question: question) != nil { return ("chart.line.uptrend.xyaxis", "Calculated on this Mac") }
        if text.contains("change") { return ("arrow.left.arrow.right", "A comparison by category") }
        if text.contains("each month") { return ("chart.bar", "A chart by month") }
        if text.contains("largest") { return ("list.number", "A ranked list") }
        if text.contains("repeat") { return ("arrow.triangle.2.circlepath", "The charges that come back") }
        if text.contains("came in") { return ("arrow.down.to.line", "A total, with each deposit") }
        return ("sum", "A total, with each transaction")
    }

    // MARK: Asking

    private var composer: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            if let problem {
                Text(problem).font(.role(.body)).foregroundStyle(.attention).lineLimit(3)
            }
            if let clarification { Text(clarification).font(PS.strong).lineLimit(3).accessibilityIdentifier("ask-clarification") }
            if !isBusy, let entry = page?.entries.last, case .claude(let answer) = entry.answer,
               answer.snapshot == state.answerSnapshot, answer.currency == state.currency,
               let table = answer.tables.last, let result = table.presentation(currency: answer.currency) {
                if chat != nil, !result.context.filters.isEmpty {
                    HStack {
                        Text(privacy.display(table.title)).lineLimit(1).truncationMode(.middle)
                            .help(privacy.display(table.title))
                        Spacer()
                        Button("Start fresh") {
                            if let page { state.assistantChats.removeValue(forKey: page.id)?.end() }
                        }.buttonStyle(.pressable).foregroundStyle(.accent)
                    }.font(.role(.caption)).foregroundStyle(.textSecondary)
                }
                if text.isEmpty { AskSuggestions(result: result, privacy: privacy) { question in ask(question) } }
            }
            field
            // No fixed height here: the bar sits outside the scroll view, and text that insists on its
            // full height would make the window taller than the screen when it works out its minimum size.
            engineNote
        }
        .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x4)
        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(PS.panel)
    }

    /// The question field: one rounded well that grows with the question, with the button that sends it inside.
    private var field: some View {
        HStack(alignment: .bottom, spacing: Space.x2) {
            Image(systemName:Destination.workbook.symbol).font(PS.heading).foregroundStyle(PS.accent).padding(.bottom,Space.x1)
            TextField("Question", text: $text, prompt: Text(placeholder), axis: .vertical).accessibilityLabel("Question")
                .textFieldStyle(.plain).font(PS.text).lineLimit(1...5)
                .focused($focused).onSubmit { ask() }
                .padding(.vertical, Space.x1)
                .accessibilityIdentifier("ask-field")
            if let chat, chat.isWriting {
                stopButton { chat.stop() }
            } else if preparing {
                stopButton { stopPreparing() }
            }
            Button { ask() } label: {
                Image(systemName: state.assistantEngine?.engine.isCloud == true ? "eye" : "arrow.up").font(.role(.bodyStrong))
                    .foregroundStyle(canAsk ? Color.onAccent : Color.textTertiary)
                    .frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget)
                    .background(canAsk ? PS.accent : Color.rule, in: Circle())
            }
            .buttonStyle(.pressable).keyboardShortcut(.defaultAction).disabled(!canAsk)
            .accessibilityLabel(state.assistantEngine?.engine.isCloud == true ? "Preview" : "Ask")
            .help(state.assistantEngine?.engine.isCloud == true ? "Preview message" : "Ask")
            .accessibilityIdentifier("ask-button")
        }
        .padding(.leading, Space.x4).padding(.trailing, Space.x2).padding(.vertical, Space.x2)
        .background(PS.panel, in: RoundedRectangle(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(focused ? PS.accent : PS.rule, lineWidth: 1.5) }
        .contentShape(Rectangle()).onTapGesture { focused = true }
        .motion(.state, value: focused).motion(.state, value: canAsk)
    }

    private func stopButton(_ stop: @escaping () -> Void) -> some View {
        Button(action: stop) {
            Image(systemName: "stop.fill").font(.role(.caption)).foregroundStyle(.text)
                .frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).background(Color.rule, in: Circle())
        }
        .buttonStyle(.pressable).accessibilityLabel("Stop").help("Stop").accessibilityIdentifier("ask-stop")
    }

    private var engineNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
            Image(systemName: state.assistantEngine?.engine.isCloud == true ? "cloud" : "lock").imageScale(.small)
            let engine = state.assistantEngine?.engine
            Text(engine?.isCloud == true ? engine?.name ?? "Cloud" : "This Mac").font(.role(.bodyStrong))
            Text(engine?.isCloud == true ? "Preview before sending" : "Calculated locally").lineLimit(1)
            Spacer(minLength: 0)
            if state.cloudModelsAllowed {
                Button("Choose assistant…") { choosingProvider = true }
                    .buttonStyle(.pressable).foregroundStyle(Color.accentColor).fixedSize()
                    .disabled(isBusy).accessibilityIdentifier("ask-choose-provider")
            }
        }
        .font(.role(.caption)).foregroundStyle(.textSecondary)
    }

    private var placeholder: String {
        if chat?.turns.isEmpty == false { return "Ask a follow-up, such as “What if we exclude rent?”" }
        return "Why did my spending change last month?"
    }

    /// Asks on the current page, starting one when there is none.
    private func ask(_ question: String? = nil, replacing entry: UUID? = nil, on pageID: UUID? = nil, local: Bool = false) {
        let question = (question ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isBusy, !state.snapshot.accounts.isEmpty else { return }
        problem = nil
        clarification = nil
        guard let pageID = pageID ?? page?.id ?? state.addWorkbookPage() else { return }
        selected = pageID
        let id = UUID()
        preparationID = id
        let opened = state.session
        preparation = Task {
            let deadline = Task {
                try await Task.sleep(for: .seconds(30))
                guard preparationID == id else { return }
                stopPreparing()
                problem = "That took too long. Your question wasn’t sent. Please try again."
            }
            defer {
                deadline.cancel()
                if preparationID == id { preparationID = nil; preparation = nil }
            }
            guard opened == state.session else { return }
            if let topic = PlanningQuestion(question: question) {
                let input = PulseQuery(state), analytics = state.analytics
                do {
                    let reply = try await AppState.background { try topic.answer(query: input, analytics: analytics) }
                    guard preparationID == id, !Task.isCancelled, opened == state.session, page?.id == pageID,
                          !state.isLocked, input == PulseQuery(state) else { return }
                    let answer = Workbook.ClaudeAnswer(text: reply, tables: [], steps: [], removedFigure: false,
                                                       currency: input.currency, engine: .local(name: "Stashed"), snapshot: state.answerSnapshot)
                    state.addWorkbookEntry(.init(id: entry ?? UUID(), question: question, asked: .now, answer: .claude(answer)),
                                           to: pageID, replacing: entry)
                    if text.trimmingCharacters(in: .whitespacesAndNewlines) == question { text = "" }
                    focused = true
                } catch { if !Task.isCancelled { problem = "Couldn’t calculate this scenario. Please try again." } }
                return
            }
            let (change, certain) = await state.readProposal(question)
            guard preparationID == id, !Task.isCancelled, opened == state.session, page?.id == pageID, !state.isLocked else { return }
            if change != .none, certain || local || state.assistantEngine?.engine.isCloud != true {
                if case .ask(let missing, let choices) = change, choices.isEmpty {
                    // The sentence stays in the field, ready to finish.
                    clarification = missing
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = question }
                } else if state.addProposal(change, question: question, to: pageID), text.trimmingCharacters(in: .whitespacesAndNewlines) == question { text = "" }
                focused = true
                return
            }
            guard let chat = await state.assistantChat(for: pageID, local: local) else {
                if preparationID == id, state.session == opened, page?.id == pageID, !state.isLocked {
                    problem = "The question couldn’t be prepared. Check your assistant and currency, then try again."
                }
                return
            }
            guard preparationID == id, !Task.isCancelled else { return }
            let prompt = await chat.prompt(for: question)
            guard preparationID == id, !Task.isCancelled, opened == state.session, page?.id == pageID, !state.isLocked else { return }
            guard state.assistantChats[pageID] === chat else {
                problem = "Your records or settings changed. Ask again to use the latest data."
                return
            }
            guard !prompt.isEmpty, let reviewed = chat.reviewQuestion(for: prompt) else {
                problem = "This question can’t be shared safely. Remove private details or choose This Mac in the Assistants tab of Settings."
                return
            }
            let item = ChatPrompt(page: pageID, chatID: chat.id, engine: chat.engine,
                                  question: question, prompt: prompt, reviewedQuestion: reviewed, replacing: entry)
            if chat.engine.isCloud { pendingChat = item }
            else { sendChat(item) }
        }
    }

    private func stopPreparing() {
        preparationID = nil
        preparation?.cancel()
        preparation = nil
    }

    private func askAgain(_ entry: Workbook.Entry, on page: UUID, local: Bool = false) {
        guard privacy.display(entry.question) == entry.question else { return }
        // An approved change keeps its own card, with Undo.
        ask(entry.question, replacing: state.proposal(entry.id) == nil ? entry.id : nil, on: page, local: local)
    }

    private func sendChat(_ item: ChatPrompt) {
        pendingChat = nil
        guard let chat = state.assistantChats[item.page], chat.id == item.chatID, chat.engine == item.engine,
              chat.send(item.question, prompt: item.prompt, replacing: item.replacing) else {
            problem = "Your records or settings changed. Ask again to use the latest data."
            return
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == item.question { text = "" }
        focused = true
    }

    private func chatPreview(_ item: ChatPrompt) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Label("Ask \(item.engine.name)?", systemImage: Destination.workbook.symbol)
                .font(PS.heading).accessibilityAddTraits(.isHeader)
            ScrollView {
                Text(verbatim: item.reviewedQuestion).font(PS.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).pulseTile(PS.tint)
            }
            .frame(height: 96)
            .accessibilityLabel("Question to send").accessibilityIdentifier("ask-preview")
            PulseNote("Check your words for personal details. \(item.engine.name) can use recent questions in this chat, dates, currency, categories and account types.")
            Label("Stashed calculates on this Mac", systemImage: "lock.shield").font(PS.strong)
            PulseNote("The assistant can receive rounded results, counts and changes. Account names, merchants and custom categories use substitute labels in calculations.")
            Menu {
                SharingDetails(content: item.prompt)
            } label: {
                Label("Sharing options", systemImage: "hand.raised")
            }.menuStyle(.borderlessButton).fixedSize().foregroundStyle(PS.accent)
            HStack {
                Button("Answer on This Mac") {
                    guard pendingChat?.id == item.id else { return }
                    pendingChat = nil
                    ask(item.question, replacing: item.replacing, on: item.page, local: true)
                }
                .accessibilityIdentifier("ask-approval-local")
                Spacer()
                Button("Cancel") { pendingChat = nil }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("ask-approval-cancel")
                Button("Send") {
                    guard pendingChat?.id == item.id else { return }
                    sendChat(item)
                }
                .buttonStyle(PulseAction(primary: true)).keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("ask-send")
            }
        }
        .padding(PS.inset).frame(width: 520).foregroundStyle(PS.ink).background(PS.panel).tint(PS.accent)
    }
}

/// An answer Stashed is writing now. Once it's done it's kept on the page.
private struct WorkbookLiveAnswer: View {
    let turn: AssistantChat.Turn
    let rendering: AssistantRendering
    let privacy: HistoricalMerchantPrivacy

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text(privacy.display(turn.question)).font(.role(.heading)).fixedSize(horizontal: false, vertical: true)
            if !rendering.text.isEmpty {
                Text(privacy.display(rendering.text)).font(.role(.body)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: WorkbookEntryView.measure, alignment: .leading)
            }
            HStack(spacing: Space.x2) {
                ProgressView().controlSize(.small)
                Text(status).font(.role(.caption)).foregroundStyle(.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workbook-in-progress")
    }

    private var status: String {
        if turn.steps.isEmpty { return "Checking your records…" }
        let looked = turn.steps.count == 1 ? "1 lookup" : "\(turn.steps.count) lookups"
        return rendering.text.isEmpty ? "Calculating, \(looked) so far…" : "Writing the answer after \(looked)…"
    }
}

/// Renames a page. A sheet, not an alert: an alert's field on the Mac doesn't take the keyboard
/// while the question field holds it, so typing went to the question instead.
private struct RenamePageSheet: View {
    @State var title: String
    let rename: (String) -> Void
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Rename Page").font(.role(.heading))
            TextField("Name", text: $title).accessibilityLabel("Name")
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit(save)
                .accessibilityIdentifier("workbook-page-name")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: save).buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(Space.x6).frame(width: 360)
        .onAppear { focused = true }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        rename(trimmed)
        dismiss()
    }
}

/// Expand shortcuts into ordinary, reviewable questions. Never substitute an
/// account or merchant when its original context cannot be reproduced.
private struct AskSuggestions: View {
    let result: AssistantTable.Presentation
    let privacy: HistoricalMerchantPrivacy
    let ask: (String) -> Void

    private struct Suggestion: Identifiable {
        let title: String
        let question: String
        var id: String { question }
    }

    private var options: [Suggestion] {
        let scope = result.context
        guard scope.unrestricted, scope.months.count == 1, scope.measure == .spending,
              let end = scope.months.first, let date = LedgerQuestion.day(end + "-01", calendar: .current),
              let start = Calendar.current.date(byAdding: .month, value: -5, to: date) else { return [] }
        func name(_ date: Date) -> String {
            date.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "en_US")))
        }
        let month = name(date)
        let excluded = scope.exclusions
        guard excluded.allSatisfy({ privacy.display($0) == $0 && CategoryCatalog.groups.flatMap(\.categories).contains($0) }) else { return [] }
        func suffix(_ names: [String]) -> String { names.isEmpty ? "?" : " excluding " + names.joined(separator: " and ") + "?" }
        var choices = [Suggestion]()
        if scope.kind == .comparison, scope.group == .category, scope.prior.count == 1,
           let prior = scope.prior.first, let first = LedgerQuestion.day(prior + "-01", calendar: .current), first < date {
            let question = "Compare spending from " + name(first) + " to " + month
            for category in excluded {
                choices.append(.init(title: "Include " + category, question: question + suffix(excluded.filter { $0 != category })))
            }
            if let category = result.points.first?.label, privacy.display(category) == category,
               CategoryCatalog.groups.flatMap(\.categories).contains(category) {
                choices.append(.init(title: "Exclude " + category, question: question + suffix(excluded + [category])))
                choices.append(.init(title: "Show " + category + " purchases", question: "Largest " + category + " purchases in " + month + "?"))
            }
        } else if scope.kind != .composition {
            choices.append(.init(title: "By category", question: "Spending by category in " + month + suffix(excluded)))
        }
        choices.append(.init(title: "See six months", question: "Spending each month from " + name(start) + " to " + month + suffix(excluded)))
        return choices
    }

    var body: some View {
        let suggestions = options
        if !suggestions.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.x2) {
                    ForEach(suggestions) { item in
                        Button(item.title) { ask(item.question) }.help(item.question)
                    }
                }.padding(.vertical, Space.x1)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}
