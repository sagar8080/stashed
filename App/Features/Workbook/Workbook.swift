import Foundation
import FinanceIntelligence
import FinanceStorage

/// Ask Stashed's workbook: pages of questions, each kept with its answer and the working
/// behind it. Saved inside the encrypted ledger, in memory for the sample, and dropped from
/// memory when the ledger locks.
struct Workbook: Codable, Equatable {
    /// A page holds one line of questions. With Claude, the questions on a page are one
    /// conversation, so a follow-up can say "and last month?".
    struct Page: Codable, Equatable, Identifiable {
        var id = UUID()
        var title: String
        var entries: [Entry] = []
    }

    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        /// As the person typed it. It stays on this Mac; what was sent is in the answer.
        var question: String
        var asked: Date
        var answer: Answer
    }

    enum Answer: Codable, Equatable {
        /// A search over the ledger, read by `engine`, or from the words typed when it's nil. It's
        /// worked out from the ledger each time it's shown, so it's always current.
        case search(LedgerQuestion, engine: Engine?)
        /// Retain the original encoded case name for existing workbooks.
        case claude(ClaudeAnswer)
    }

    struct ClaudeAnswer: Codable, Equatable {
        /// The answer with Stashed's exact figures and names written in.
        var text: String
        /// What each tool worked out, as the person reads it.
        var tables: [AssistantTable]
        /// Every message sent for this answer, exactly as it left.
        var steps: [AssistantStep]
        /// Stashed left out a sentence with a figure it couldn't check.
        var removedFigure: Bool
        var problem: String?
        /// The currency the figures are in.
        var currency: String
        /// Missing only for answers saved by the original Claude implementation.
        var engine: Engine?
        /// Session-local identity. Reopening the workspace requires a new calculation before drilldown.
        var snapshot: UUID?
        var bankUpdate: Date?
    }

    var pages: [Page] = []

    var lastConversation: UUID?

    static let setting = "ask.workbook.v1"
    static let untitled = "Untitled page"
    /// The most pages kept. Asking on a new page past this removes the oldest.
    static let pageLimit = 60
    /// The most answers kept on one page. The oldest go first.
    static let entryLimit = 120

    static func load(from store: LedgerStore) throws -> Workbook {
        guard let data = try store.setting(setting) else { return Workbook() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Workbook()
    }

    func page(_ id: UUID?) -> Page? { pages.first { $0.id == id } }

    /// A page title from its first question: the question itself, shortened.
    static func title(for question: String) -> String {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "?")))
        guard text.count > 40 else { return text.isEmpty ? untitled : text }
        let cut = text.prefix(40)
        let end = cut.lastIndex(of: " ") ?? cut.endIndex
        return cut[..<end].trimmingCharacters(in: .whitespaces) + "…"
    }
}
