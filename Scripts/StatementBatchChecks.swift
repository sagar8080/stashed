import FinanceCore
import FinanceIntegrations
import Foundation
@testable import Stashed

@MainActor
func checkStatementBatch(state: AppState, folder: URL) async throws {
    let january = folder.appendingPathComponent("January.pdf")
    let february = folder.appendingPathComponent("February.pdf")
    let unidentified = folder.appendingPathComponent("Unidentified.pdf")
    let unreconciled = folder.appendingPathComponent("Unreconciled.pdf")
    try ArchiveStatementFixture.write(0, to: january)
    try ArchiveStatementFixture.write(0, to: february, suffix: "0001")
    try ArchiveStatementFixture.write(0, to: unidentified, suffix: nil)
    try ArchiveStatementFixture.write(0, to: unreconciled, closingAdjustment: 1)

    let reader = StatementReviewReader()
    func preview(_ url: URL) async throws -> CardStatementPreview {
        guard case .tabular(let preview) = try await reader.read(StatementSelection(url: url),
            convention: .signedLedger, ending: nil, accountKind: nil) else {
            throw Failure("Expected a tabular review of the synthetic PDF")
        }
        return preview
    }
    let printed = try await preview(january)
    guard let date = printed.detectedStatementEnd, let balance = printed.detectedBalance else {
        throw Failure("Missing printed closing date or balance")
    }
    let account = FinancialAccount(id: "fixture-checking", name: "Checking", institution: "Cedar",
                                   kind: .checking, currency: "USD", balance: balance, asOf: date)
    let policy = StatementBatch.AutomaticImport(accountID: account.id, currency: "USD", kind: .checking,
                                               convention: .signedLedger, accountSuffix: "4628")
    var queue = StatementBatch()
    queue.add([january, january, february], appending: false)
    guard let first = queue.current, first.url == january, queue.files.count == 2 else {
        throw Failure("Statement selection lost order or retained duplicate URLs")
    }
    queue.automatic = policy
    queue.confirmedSuffixes[account.id] = "4628"
    try check(queue.authorizes(first, preview: printed, account: account), "A fully reconciled matching PDF was rejected")
    let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("UITests/Fixtures")
    let structuredFile = StatementSelection(url: fixtures.appendingPathComponent("docling-checking.pdf"))
    let sidecar = fixtures.appendingPathComponent("docling-checking.stashed-extract")
    guard case .tabular(let structured) = try await reader.read(structuredFile, convention: .signedLedger, ending: nil,
        accountKind: nil, using: .docling(sidecar)) else { throw Failure("Expected Docling table preview") }
    try check(structured.extractionSource == .docling && structured.canImport && structured.reconcilesPrintedBalances,
              "The source-bound Docling fixture lost its reconciliation")
    try check(!queue.matchesPrintedStatement(structured, file: structuredFile.url, account: account),
              "An external table extraction became eligible for automatic posting")
    let otherAccount = FinancialAccount(id: "other-checking", name: "Other checking", institution: "Cedar",
                                        kind: .checking, currency: "USD", balance: balance, asOf: date)
    try check(!queue.authorizes(first, preview: printed, account: otherAccount), "Accepted an unapproved destination account")
    try check(!queue.authorizes(StatementSelection(url: january), preview: printed, account: account),
              "A previous review of the same URL kept its authority")
    var changed = account
    changed.balance += 1
    try check(!queue.authorizes(first, preview: printed, account: changed), "Accepted an edited balance")
    changed = account
    changed.kind = .credit
    try check(!queue.authorizes(first, preview: printed, account: changed), "Accepted a different account type")
    changed = account
    changed.currency = "EUR"
    try check(!queue.authorizes(first, preview: printed, account: changed), "Accepted a different currency")
    changed = account
    changed.asOf = date.addingTimeInterval(172800)
    try check(!queue.authorizes(first, preview: printed, account: changed), "Accepted an edited closing date")
    try check(!queue.matchesPrintedStatement(printed, file: january, account: account, today: date.addingTimeInterval(-172800)),
              "Accepted a future statement")
    let csv = january.deletingPathExtension().appendingPathExtension("csv")
    try check(!queue.matchesPrintedStatement(printed, file: csv, account: account), "Accepted a non-PDF file")
    queue.confirmedSuffixes[account.id] = "0001"
    try check(!queue.authorizes(first, preview: printed, account: account), "Ignored a prior account suffix")
    queue.confirmedSuffixes[account.id] = "4628"
    let missing = try await preview(unidentified)
    try check(missing.detectedAccountSuffix == nil && !queue.matchesPrintedStatement(missing, file: unidentified, account: account),
              "Accepted a statement without a printed account suffix")
    let unbalanced = try await preview(unreconciled)
    changed = account
    changed.balance += 1 // Match the altered printed closing balance; the postings still disagree.
    try check(!unbalanced.reconcilesPrintedBalances && !queue.matchesPrintedStatement(unbalanced, file: unreconciled, account: changed),
              "Accepted a statement whose activity does not reconcile")
    queue.finish(UUID(), with: .imported(4))
    try check(queue.current == first && queue.importedCount == 0, "A stale completion advanced the queue")
    queue.finish(first.id, with: .imported(4))
    guard let second = queue.current, second.url == february else { throw Failure("Queue failed to advance") }
    let wrongSuffix = try await preview(february)
    try check(wrongSuffix.detectedAccountSuffix == "0001" && !queue.authorizes(second, preview: wrongSuffix, account: account),
              "Accepted a different printed account suffix")
    queue.add([unidentified], appending: true)
    try check(queue.automatic == nil && queue.current == second, "Queue extension retained batch approval or changed the active file")
    queue.finish(second.id, with: .failed("Review required"))
    guard let third = queue.current else { throw Failure("Missing last file") }
    queue.finish(third.id, with: .skipped)
    queue.retry(first.id)
    try check(queue.current == nil && queue.importedCount == 1, "Retried a completed import")
    queue.retry(second.id)
    try check(queue.current == second && queue.files[1].outcome == .waiting, "Failed statement could not be retried")

    try checkPickerLifetime(state: state, january: january, february: february, policy: policy)
}

@MainActor
private func checkPickerLifetime(state: AppState, january: URL, february: URL, policy: StatementBatch.AutomaticImport) throws {
    func begin() throws -> UUID {
        guard let ticket = state.beginStatementPicker() else { throw Failure("Could not open the fixture file picker") }
        return ticket
    }
    let selection = Result<[URL], Error>.success([january, february])
    state.openSample()
    state.add(.file)
    let sourceTicket = try begin()
    state.source = .manual
    state.source = .file
    state.finishStatementPicker(sourceTicket, result: selection)
    try check(state.statementBatch.files.isEmpty, "A picker reopened the queue after changing source")

    let closed = try begin()
    state.showingAddData = false
    state.finishStatementPicker(closed, result: selection)
    try check(!state.showingAddData && state.statementBatch.files.isEmpty, "A late picker reopened a dismissed sheet")
    state.add(.file)
    let preLock = try begin()
    state.lock()
    try check(state.isSample && !state.showingAddData, "Sample lock retained the open import sheet")
    state.add(.file)
    let current = try begin()
    state.finishStatementPicker(preLock, result: selection)
    state.finishStatementPicker(closed, result: .failure(Failure("obsolete picker")))
    try check(state.statementBatch.files.isEmpty && state.errorMessage == nil && state.statementBatch.pickerRequest == current,
              "An obsolete picker altered a later import session")
    state.finishStatementPicker(current, result: selection)
    try check(state.statementBatch.files.count == 2 && state.statementBatch.pickerRequest == nil, "A current picker result was lost")
    state.finishStatementPicker(current, result: .failure(Failure("repeated result")))
    try check(state.errorMessage == nil, "A picker callback was accepted twice")
    state.statementBatch.automatic = policy
    state.source = .bank
    state.source = .file
    try check(state.statementBatch.automatic == nil, "Returning to Statement resumed an obsolete automatic import")
    state.showingAddData = false
    state.didDismissDataSheet()
}
