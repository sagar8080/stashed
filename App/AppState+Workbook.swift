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
        assistantChats[page]?.stop()
        assistantChats[page] = nil
        updateWorkbook { $0.pages.removeAll { $0.id == page } }
    }

    /// The conversation with Claude on a page, kept while the ledger stays open. Once the ledger
    /// or the currency has changed, the next question starts a new one, so Claude reads the
    /// ledger as it is now.
    func assistantChat(for page: UUID) -> AssistantChat? {
        if let chat = assistantChats[page], chat.isWriting || (chat.revision == ledgerRevision && chat.currency == currency) {
            return chat
        }
        guard let chat = startAssistantChat(page: page) else { return nil }
        assistantChats[page] = chat
        return chat
    }

    /// Ends every conversation. Called when the ledger locks or the workspace changes.
    func endAssistantChats() {
        for chat in assistantChats.values { chat.stop() }
        assistantChats = [:]
    }

    /// Questions to start a page with, built from what's in this ledger.
    func workbookSuggestions(claude: Bool) -> [String] {
        let since = Calendar.current.date(byAdding: .day, value: -90, to: reference) ?? reference
        let accounts = Set(snapshot.accounts.filter { $0.currency.uppercased() == currency }.map(\.id))
        var spent: [String: Decimal] = [:]
        for row in snapshot.transactions where accounts.contains(row.accountID) && !row.isPending && row.amount < 0 &&
            row.date >= since && row.date <= reference && row.transferPeer == nil && !SpendingCategory.isTransfer(row.category) &&
            !CashTotals.isIncome(row) && SpendingCategory.key(row.category) != "uncategorized" {
            spent[CashTotals.expenseName(row), default: 0] -= row.amount
        }
        var questions: [String] = []
        if let top = spent.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key {
            questions.append("How much did I spend on \(top) last month?")
        }
        questions.append("What were my largest purchases last month?")
        questions.append("How much did I spend each month this year?")
        questions.append(claude ? "Which charges repeat every month?" : "How much money came in last month?")
        return questions
    }

    /// Who reads a question, and what leaves this Mac, in a sentence.
    func askEngineNote(claude: Bool) -> String {
        if claude {
            return "Claude works from totals Stashed adds up on this Mac. It never sees a merchant’s name, a date, an exact amount or an account, and every figure in its answer comes from your ledger."
        }
        guard let engine = questionReader?.engine else {
            return "No model is on, so Stashed searches for the words you type. Turn one on in Settings to ask in your own words."
        }
        if engine.isCloud {
            return "\(engine.name) reads the question after names, addresses and long numbers are removed. You see exactly what’s sent first, and it never sees a transaction."
        }
        return "\(engine.name) reads the question. Nothing leaves this Mac, and the answer is worked out from your ledger in code."
    }
}
