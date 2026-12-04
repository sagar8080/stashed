import SwiftUI
import FinanceCore
import FinanceIntelligence

/// Ask Stashed as a workbook. Each page keeps its questions in the order they were asked, each
/// with its answer and the working behind it: how the question was read, tables of exact
/// figures, and every message that left this Mac. The question field stays at the foot.
struct WorkbookView: View {
    @Bindable var state: AppState
    @State private var selected: UUID?
    @State private var text = ""
    /// A question a model is reading into a search right now.
    @State private var reading: Asking?
    /// A question waiting for the person to see exactly what is sent.
    @State private var pending: PendingRead?
    @State private var pendingChat: ChatPrompt?
    @State private var problem: String?
    @State private var renaming: Workbook.Page?
    @State private var deleting: Workbook.Page?
    @FocusState private var focused: Bool

    struct Asking: Equatable {
        let id = UUID()
        let page: UUID
        let question: String
    }

    struct PendingRead {
        let page: UUID
        let question: String
        let prepared: PendingQuestion
    }

    struct ChatPrompt: Equatable {
        let page: UUID
        let question: String
        let prompt: String
        var replacing: UUID?
    }

    private var page: Workbook.Page? { state.workbook.page(selected) ?? state.workbook.pages.last }
    private var usesClaude: Bool { state.assistantEngine != nil }
    private var chat: AssistantChat? { page.flatMap { state.assistantChats[$0.id] } }
    private var isBusy: Bool { reading != nil || pending != nil || pendingChat != nil || chat?.isWriting == true }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rule()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.x8) {
                        if let page, !page.entries.isEmpty || chat?.turns.contains(where: \.isWriting) == true || reading?.page == page.id {
                            entries(page)
                        } else {
                            empty
                        }
                        Color.clear.frame(height: 1).id("workbook-end")
                    }
                    .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x6)
                    .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                // A new answer opens at its question, as a notebook does, not at the foot of a long table.
                .onChange(of: page?.entries.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .top) } }
                .onChange(of: chat?.turns.last?.id) {
                    if let turn = chat?.turns.last { proxy.scrollTo(turn.replaces ?? turn.id, anchor: .top) }
                }
                .onChange(of: reading) { _, reading in if reading != nil { proxy.scrollTo("workbook-end", anchor: .bottom) } }
                .onChange(of: selected) { if let id = page?.entries.last?.id { proxy.scrollTo(id, anchor: .top) } }
            }
            composer
        }
        .onAppear {
            if selected == nil { selected = state.workbook.pages.last?.id }
            focused = true
        }
        .onChange(of: state.askRequest) { focused = true }
        .sheet(item: $renaming) { page in
            RenamePageSheet(title: page.title) { state.renameWorkbookPage(page.id, to: $0) }
        }
        .confirmationDialog(deleting.map { "Delete “\($0.title)”?" } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Page", role: .destructive) {
                if let deleting {
                    state.removeWorkbookPage(deleting.id)
                    if selected == deleting.id { selected = state.workbook.pages.last?.id }
                }
                deleting = nil
            }
        } message: {
            Text("Its questions and answers are removed from this Mac. Anything already sent stays listed in Settings, under Sent to the Cloud.")
        }
    }

    // MARK: Pages

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack(alignment: .center, spacing: Space.x4) {
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text(Destination.workbook.rawValue).font(.role(.title)).accessibilityAddTraits(.isHeader)
                    Text(Destination.workbook.subtitle).font(.role(.body)).foregroundStyle(.textSecondary)
                }
                Spacer()
                Button { newPage() } label: { Label("New Page", systemImage: "plus") }
                    .disabled(isBusy).help("Start a new page. With Claude, each page is its own conversation.")
                    .accessibilityIdentifier("workbook-new-page")
                if let page {
                    Menu {
                        Button("Rename Page…") { renaming = page }
                        Button("Delete Page…", role: .destructive) { deleting = page }
                    } label: { Label("Page actions", systemImage: "ellipsis.circle") }
                    .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                    .disabled(isBusy).accessibilityLabel("Page actions")
                }
            }
            if state.workbook.pages.count > 1 { pageTabs }
        }
        .padding(.horizontal, Metrics.screenInset).padding(.top, Space.x6).padding(.bottom, Space.x4)
        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    /// The pages, like a workbook's sheets, newest last.
    private var pageTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.x1) {
                    ForEach(state.workbook.pages) { item in
                        let isCurrent = item.id == page?.id
                        Button { selected = item.id } label: {
                            Text(item.title).font(.role(isCurrent ? .bodyStrong : .body)).lineLimit(1)
                                .foregroundStyle(isCurrent ? Color.text : Color.textSecondary)
                                .padding(.horizontal, Space.x3).frame(minHeight: Metrics.minimumTarget)
                                .background {
                                    if isCurrent { RoundedRectangle(cornerRadius: Radius.element).fill(.accentWash) }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(isBusy && !isCurrent)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .contextMenu {
                            Button("Rename Page…") { renaming = item }
                            Button("Delete Page…", role: .destructive) { deleting = item }
                        }
                        .id(item.id)
                    }
                }
            }
            .onAppear { proxy.scrollTo(page?.id) }
            .onChange(of: page?.id) { proxy.scrollTo(page?.id) }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Pages")
    }

    private func newPage() {
        if let page, page.entries.isEmpty { focused = true; return }
        guard let id = state.addWorkbookPage() else { return }
        selected = id
        problem = nil
        focused = true
    }

    // MARK: Answers

    private func entries(_ page: Workbook.Page) -> some View {
        let live = chat?.turns.filter(\.isWriting) ?? []
        return VStack(alignment: .leading, spacing: Space.x8) {
            ForEach(page.entries) { entry in
                VStack(alignment: .leading, spacing: Space.x8) {
                    if let turn = live.first(where: { $0.replaces == entry.id }), let chat {
                        WorkbookLiveAnswer(turn: turn, rendering: chat.render(turn))
                    } else {
                        WorkbookEntryView(state: state, entry: entry, page: page.id, isBusy: isBusy) { askAgain(entry, on: page.id) }
                    }
                    Rule()
                }
                .id(entry.id)
            }
            if let chat {
                ForEach(live.filter { $0.replaces == nil }) { turn in
                    WorkbookLiveAnswer(turn: turn, rendering: chat.render(turn)).id(turn.id)
                }
            }
            if let reading, reading.page == page.id {
                VStack(alignment: .leading, spacing: Space.x3) {
                    Text(reading.question).font(.role(.heading)).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Space.x3) {
                        ProgressView().controlSize(.small)
                        Text("Reading your question…").font(.role(.body)).foregroundStyle(.textSecondary)
                        Button("Search for the Words Instead") {
                            self.reading = nil
                            keepSearch(LedgerQuestion(searching: reading.question), engine: nil, question: reading.question, page: reading.page)
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: Space.x4) {
            EmptyMessage(symbol: "book.pages", title: "Ask about your ledger",
                         detail: "Each answer is kept on its page with the working behind it. Answers worked out from your ledger stay current as it changes.")
            VStack(spacing: Space.x2) {
                ForEach(state.workbookSuggestions(claude: usesClaude), id: \.self) { suggestion in
                    Button(suggestion) {
                        text = suggestion
                        ask()
                    }
                    .disabled(isBusy || state.snapshot.accounts.isEmpty)
                }
            }
            .accessibilityElement(children: .contain).accessibilityLabel("Suggested questions")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Asking

    private var composer: some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            if let pending { readPreview(pending) }
            if let pendingChat { chatPreview(pendingChat) }
            if let problem {
                Text(problem).font(.role(.body)).foregroundStyle(.attention).lineLimit(3)
            }
            HStack(spacing: Space.x2) {
                TextField("Question", text: $text, prompt: Text(placeholder))
                    .textFieldStyle(.roundedBorder).focused($focused).onSubmit { ask() }
                    .accessibilityIdentifier("ask-field")
                if let chat, chat.isWriting {
                    Button("Stop") { chat.stop() }.accessibilityIdentifier("ask-stop")
                } else if reading != nil {
                    // The model may still answer; its reading is then ignored.
                    Button("Stop") { reading = nil }.accessibilityIdentifier("ask-stop")
                }
                Button("Ask") { ask() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(isBusy || text.trimmingCharacters(in: .whitespaces).isEmpty || state.snapshot.accounts.isEmpty)
                    .accessibilityIdentifier("ask-button")
            }
            // No fixed height here: the bar sits outside the scroll view, and text that insists on its
            // full height would make the window taller than the screen when it works out its minimum size.
            Text(state.askEngineNote(claude: usesClaude)).font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(3)
        }
        .padding(.horizontal, Metrics.screenInset).padding(.vertical, Space.x4)
        .frame(maxWidth: Metrics.contentWidth + 2 * Metrics.screenInset, alignment: .leading)
        .frame(maxWidth: .infinity)
        .background(.canvas)
        .overlay(alignment: .top) { Rule() }
    }

    private var placeholder: String {
        if page?.entries.isEmpty == false, usesClaude { return "Ask a follow-up, or anything else about your ledger" }
        return "How much did I spend on coffee since September?"
    }

    /// Asks on the current page, starting one when there is none.
    private func ask(_ question: String? = nil, replacing entry: UUID? = nil, on pageID: UUID? = nil) {
        let question = (question ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isBusy, !state.snapshot.accounts.isEmpty else { return }
        problem = nil
        guard let pageID = pageID ?? page?.id ?? state.addWorkbookPage() else { return }
        selected = pageID
        if usesClaude {
            guard let chat = state.assistantChat(for: pageID) else {
                problem = "Claude isn’t available right now. Check Settings, under Intelligence."
                return
            }
            Task {
                let prompt = await chat.prompt(for: question)
                let item = ChatPrompt(page: pageID, question: question, prompt: prompt, replacing: entry)
                if state.intelligence.previewQuestions { pendingChat = item } else { sendChat(item) }
            }
            return
        }
        guard let prepared = state.prepareQuestion(question) else {
            keepSearch(LedgerQuestion(searching: question), engine: nil, question: question, page: pageID)
            return
        }
        if prepared.engine.isCloud {
            pending = PendingRead(page: pageID, question: question, prepared: prepared)
        } else {
            read(PendingRead(page: pageID, question: question, prepared: prepared))
        }
    }

    private func askAgain(_ entry: Workbook.Entry, on page: UUID) {
        ask(entry.question, replacing: entry.id, on: page)
    }

    private func keepSearch(_ search: LedgerQuestion, engine: Engine?, question: String, page: UUID) {
        state.addWorkbookEntry(Workbook.Entry(question: question, asked: .now, answer: .search(search, engine: engine)), to: page)
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == question { text = "" }
        focused = true
    }

    private func read(_ item: PendingRead) {
        pending = nil
        let asking = Asking(page: item.page, question: item.question)
        reading = asking
        Task {
            // Stopping clears `reading`, and a reading that arrives after that is dropped.
            defer { if reading == asking { reading = nil } }
            do {
                let search = try await state.read(item.prepared)
                guard reading == asking else { return }
                keepSearch(search, engine: item.prepared.engine, question: item.question, page: item.page)
            } catch is CancellationError {
            } catch {
                guard reading == asking else { return }
                problem = "Stashed couldn’t read that question, so it searched for your words instead. " + error.localizedDescription
                keepSearch(LedgerQuestion(searching: item.question), engine: nil, question: item.question, page: item.page)
            }
        }
    }

    private func sendChat(_ item: ChatPrompt) {
        pendingChat = nil
        guard let chat = state.assistantChat(for: item.page) else { return }
        chat.send(item.question, prompt: item.prompt, replacing: item.replacing)
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == item.question { text = "" }
        focused = true
    }

    private func readPreview(_ item: PendingRead) -> some View {
        sentPreview(title: "This is sent to \(item.prepared.engine.name)", sent: item.prepared.request.preview,
                    detail: nil, search: { keepSearch(LedgerQuestion(searching: item.question), engine: nil, question: item.question, page: item.page); pending = nil },
                    cancel: { pending = nil }, send: { read(item) })
    }

    private func chatPreview(_ item: ChatPrompt) -> some View {
        sentPreview(title: "This is sent to Claude", sent: item.prompt,
                    detail: "Claude then asks Stashed for totals. Each reply is sent as Stashed works it out, and every message is kept in Settings, under Sent to the Cloud.",
                    search: { keepSearch(LedgerQuestion(searching: item.question), engine: nil, question: item.question, page: item.page); pendingChat = nil },
                    cancel: { pendingChat = nil }, send: { sendChat(item) }, offersSkip: true)
    }

    private func sentPreview(title: String, sent: String, detail: String?, search: @escaping () -> Void,
                             cancel: @escaping () -> Void, send: @escaping () -> Void, offersSkip: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Caption(title)
            ScrollView {
                Text(sent).font(.role(.code)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(Space.x3)
            }
            .frame(maxHeight: 160).background(.well, in: RoundedRectangle(cornerRadius: Radius.element))
            if let detail {
                Text(detail).font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(3)
            }
            HStack {
                Button("Search Without Sending", action: search)
                if offersSkip {
                    Toggle("Don’t show questions first", isOn: Binding(get: { !state.intelligence.previewQuestions }, set: { skip in
                        state.updateIntelligence { $0.previewQuestions = !skip }
                    })).toggleStyle(.checkbox)
                }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Send", action: send).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("ask-send")
            }
        }
        .padding(.bottom, Space.x2)
    }
}

/// An answer Claude is writing now. Once it's done it's kept on the page.
private struct WorkbookLiveAnswer: View {
    let turn: AssistantChat.Turn
    let rendering: AssistantRendering

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text(turn.question).font(.role(.heading)).fixedSize(horizontal: false, vertical: true)
            if !rendering.text.isEmpty {
                Text(rendering.text).font(.role(.body)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: WorkbookEntryView.measure, alignment: .leading)
            }
            HStack(spacing: Space.x2) {
                ProgressView().controlSize(.small)
                Text(status).font(.role(.caption)).foregroundStyle(.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        if turn.steps.isEmpty { return "Sending your question…" }
        let looked = turn.steps.count == 1 ? "1 lookup" : "\(turn.steps.count) lookups"
        return rendering.text.isEmpty ? "Claude is working it out, \(looked) so far…" : "Claude is writing, after \(looked)…"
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
            TextField("Name", text: $title)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit(save)
                .accessibilityIdentifier("workbook-page-name")
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename", action: save).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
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
