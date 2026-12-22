import Foundation
import FinanceCore
import FinanceIntelligence

extension AppState {
    /// Opens the workbook with the cursor in the question field.
    func ask() {
        guard isReady, !isLocked else { return }
        ledgerRequest = nil
        destination = .workbook
        askRequest &+= 1
    }

    /// Changes the workbook and saves it in the encrypted ledger. False when it couldn't be saved.
    @discardableResult
    func updateWorkbook(_ change: (inout Workbook) -> Void) -> Bool {
        guard isReady, !isLocked else { return false }
        var next = workbook
        change(&next)
        if next.pages.count > Workbook.pageLimit { next.pages.removeFirst(next.pages.count - Workbook.pageLimit) }
        for index in next.pages.indices where next.pages[index].entries.count > Workbook.entryLimit {
            next.pages[index].entries.removeFirst(next.pages[index].entries.count - Workbook.entryLimit)
        }
        guard next != workbook else { return true }
        if isSample {
            sampleWorkbook = next
            workbook = next
            return true
        }
        guard let store else { return false }
        do {
            try store.setSetting(JSONEncoder().encode(next), for: Workbook.setting)
            workbook = next
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// A new, empty page at the end. Nil when it couldn't be saved.
    func addWorkbookPage() -> UUID? {
        let page = Workbook.Page(title: Workbook.untitled)
        return updateWorkbook { $0.pages.append(page) } ? page.id : nil
    }

    /// Adds an answer to the end of a page, or puts it in place of the answer it replaces. An
    /// untitled page takes its first question as its title.
    func addWorkbookEntry(_ entry: Workbook.Entry, to page: UUID, replacing old: UUID? = nil) {
        updateWorkbook { workbook in
            guard let index = workbook.pages.firstIndex(where: { $0.id == page }) else { return }
            workbook.lastConversation = page
            if let old, let at = workbook.pages[index].entries.firstIndex(where: { $0.id == old }) {
                workbook.pages[index].entries[at] = entry
                return
            }
            if workbook.pages[index].entries.isEmpty, workbook.pages[index].title == Workbook.untitled {
                workbook.pages[index].title = Workbook.title(for: entry.question)
            }
            workbook.pages[index].entries.append(entry)
        }
    }

    /// The person changed how a question was read; the answer follows from the ledger.
    func updateWorkbookSearch(_ entry: UUID, on page: UUID, to question: LedgerQuestion) {
        updateWorkbook { workbook in
            guard let index = workbook.pages.firstIndex(where: { $0.id == page }),
                  let at = workbook.pages[index].entries.firstIndex(where: { $0.id == entry }),
                  case .search(_, let engine) = workbook.pages[index].entries[at].answer else { return }
            workbook.pages[index].entries[at].answer = .search(question, engine: engine)
        }
    }

    func removeWorkbookEntry(_ entry: UUID, from page: UUID) {
        updateWorkbook { workbook in
            guard let index = workbook.pages.firstIndex(where: { $0.id == page }) else { return }
            workbook.pages[index].entries.removeAll { $0.id == entry }
        }
        if proposal(entry) != nil { saveProposal(nil, for: entry) }
    }

    func renameWorkbookPage(_ page: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        updateWorkbook { workbook in
            guard let index = workbook.pages.firstIndex(where: { $0.id == page }) else { return }
            workbook.pages[index].title = String(title.prefix(80))
        }
    }

    /// Removes a page and its answers, and ends its conversation with Claude.
    func removeWorkbookPage(_ page: UUID) {
        assistantChats[page]?.end()
        assistantChats[page] = nil
        updateWorkbook {
            $0.pages.removeAll { $0.id == page }
            if $0.lastConversation == page { $0.lastConversation = nil }
        }
        // Changes asked for on this page go with it.
        let kept = Set(workbook.pages.flatMap(\.entries).map(\.id.uuidString))
        if feature(SavedProposals.self).records.keys.contains(where: { !kept.contains($0) }) {
            updateFeature(SavedProposals.self) { $0.records = $0.records.filter { kept.contains($0.key) } }
        }
    }

    /// Conversation context stays with one page, engine and revision.
    func assistantChat(for page: UUID, local: Bool = false) async -> AssistantChat? {
        let engine = local ? localAssistant.engine : assistantEngine?.engine
        if let chat = assistantChats[page] {
            guard !chat.isWriting else { return nil }
            if chat.revision == ledgerRevision && chat.currency == currency && chat.engine == engine { return chat }
            chat.end()
            assistantChats[page] = nil
        }
        guard let chat = await startAssistantChat(page: page, local: local), workbook.page(page) != nil,
              assistantChats[page] == nil else { return nil }
        assistantChats[page] = chat
        return chat
    }

    /// Ends every conversation. Called when the ledger locks or the workspace changes.
    func endAssistantChats() {
        for chat in assistantChats.values { chat.end() }
        assistantChats = [:]
    }

    /// Fixed examples keep the composer fast and never expose a private label.
    var workbookSuggestions: [String] {
        ["Why did my spending change last month?", "What were my largest purchases last month?",
         "How much did I spend each month this year?", "Which charges repeat every month?",
         PlanningQuestion.runway.rawValue, PlanningQuestion.debt.rawValue]
    }

    var askEngineNote: String {
        guard let engine = assistantEngine?.engine else { return "Open your workspace to ask a question." }
        if engine.isCloud {
            return engine.name + " explains the results. You approve each question. Stashed calculates the figures on this Mac."
        }
        return engine.name + " answers from your records. Questions and calculations stay on this Mac."
    }
}
