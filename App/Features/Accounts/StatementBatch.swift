import Foundation
import FinanceCore
import FinanceIntegrations

/// The batch holds URLs and outcomes only. File data belongs to the active review.
struct StatementBatch {
    struct AutomaticImport {
        let id = UUID()
        let accountID: String
        let currency: String
        let kind: AccountKind
        let convention: CardAmountConvention
        let accountSuffix: String
    }

    enum Outcome: Equatable {
        case waiting, imported(Int), queued, skipped, failed(String)

        var label: String {
            switch self {
            case .waiting: "Waiting"
            case .imported(let count): count == 0 ? "Reconciled" : "\(count) new"
            case .queued: "Saved for review"
            case .skipped: "Skipped"
            case .failed: "Needs attention"
            }
        }

        var imported: Bool {
            if case .imported = self { return true }
            return false
        }
    }

    struct Item: Identifiable {
        let selection: StatementSelection
        var outcome = Outcome.waiting
        var id: UUID { selection.id }
    }

    private(set) var files: [Item] = []
    private(set) var activeID: UUID?
    var reusedAccountID: String?
    var automatic: AutomaticImport?
    var pickerRequest: UUID?
    var confirmedSuffixes: [String: String] = [:]
    var current: StatementSelection? { files.first { $0.id == activeID }?.selection }
    var isBatch: Bool { files.count > 1 }
    var importedCount: Int { files.filter { $0.outcome.imported }.count }

    func matchesPrintedStatement(_ preview: CardStatementPreview, file: URL,
                                 account: FinancialAccount, today: Date = .now) -> Bool {
        guard file.pathExtension.lowercased() == "pdf", preview.extractionSource == .native, !preview.usedOCR, preview.reconcilesPrintedBalances,
              preview.notices.isEmpty, preview.secondReading?.datesDiffer != true,
              let suffix = preview.detectedAccountSuffix, confirmedSuffixes[account.id].map({ $0 == suffix }) ?? true,
              preview.detectedAccountKind == account.kind, preview.detectedCurrency?.uppercased() == account.currency.uppercased(),
              preview.detectedBalance == account.balance, let end = preview.detectedStatementEnd else { return false }
        return Calendar.current.isDate(end, inSameDayAs: account.asOf) &&
               Calendar.current.startOfDay(for: end) <= Calendar.current.startOfDay(for: today)
    }

    func authorizes(_ file: StatementSelection, preview: CardStatementPreview, account: FinancialAccount) -> Bool {
        guard activeID == file.id, let automatic, automatic.accountID == account.id,
              automatic.currency == account.currency, automatic.kind == account.kind,
              automatic.accountSuffix == preview.detectedAccountSuffix else { return false }
        return matchesPrintedStatement(preview, file: file.url, account: account)
    }

    mutating func cancelPendingActions() {
        automatic = nil
        pickerRequest = nil
    }

    mutating func add(_ urls: [URL], appending: Bool) {
        guard !urls.isEmpty else { return }
        pickerRequest = nil
        if !appending { self = Self() }
        var seen = Set(files.map { $0.selection.url.standardizedFileURL })
        for url in urls where seen.insert(url.standardizedFileURL).inserted {
            // Adding files changes the set covered by the user's automatic-import confirmation.
            automatic = nil
            files.append(Item(selection: StatementSelection(url: url)))
        }
        if activeID == nil { selectNext() }
    }

    mutating func finish(_ id: UUID, with outcome: Outcome) {
        guard id == activeID, let index = files.firstIndex(where: { $0.id == id }) else { return }
        files[index].outcome = outcome
        selectNext()
    }

    mutating func retry(_ id: UUID) {
        guard activeID == nil, let index = files.firstIndex(where: { $0.id == id }),
              !files[index].outcome.imported else { return }
        files[index].outcome = .waiting
        activeID = id
    }

    private mutating func selectNext() {
        activeID = files.first { $0.outcome == .waiting }?.id
        if activeID == nil { automatic = nil }
    }
}
