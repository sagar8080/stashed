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

/// The same entry point used by the workspace drop target. No file review is presented.
@MainActor private func waitForIntake(_ state: AppState) async throws {
    let deadline = ContinuousClock.now + .seconds(15)
    while state.readingStatements || state.isBusy {
        guard ContinuousClock.now < deadline else { throw Failure("Automatic import timed out") }
        try await Task.sleep(for: .milliseconds(25))
    }
}

@MainActor
func checkAutomaticIntake(state: AppState, folder: URL) async throws {
    let original = state.rawSnapshot
    let file = folder.appendingPathComponent("intake.csv")
    let invalid = folder.appendingPathComponent("unreadable.pdf")
    try Data("""
    Institution,Example Bank
    Checking account statement
    Account ending in 0123
    Currency,USD
    Statement period: 2025-01-01 to 2025-01-31
    Opening balance,80.00
    Closing balance as of 2025-01-31,480.00
    Date,Description,Amount
    2025-01-02,Payroll,500.00
    2025-01-31,Transfer to savings,-100.00
    """.utf8).write(to: file)
    try Data("invalid document".utf8).write(to: invalid)
    state.addStatements([invalid, file, file])
    try await waitForIntake(state)
    try check(!state.showingAddData && !state.overviewMonthly && state.destination == .overview, "Drop did not finish in All Time")
    try check(state.snapshot.accounts.count == original.accounts.count + 1, "Automatic intake did not isolate a failed file")
    try check(state.rawSnapshot.transactions.count == original.transactions.count + 2, "Duplicate document counted twice")
    try check(state.failedStatements == [invalid], "Failed file was lost")
    guard let id = state.lastStatementGroup else { throw Failure("Missing batch undo") }
    let revision = state.ledgerRevision
    state.addStatements([file])
    try await waitForIntake(state)
    try check(state.ledgerRevision == revision && state.failedStatements.isEmpty && state.lastStatementGroup == id,
              "Unchanged file regenerated the ledger or displaced undo")
    guard let row = state.snapshot.transactions.first(where: { $0.merchant == "Payroll" && $0.amount == 500 }) else {
        throw Failure("Missing imported income")
    }
    state.setPurpose(.unresolved, for: row)
    try check(state.ledgerRevision == revision + 1 && state.snapshot.transactions.first(where: { $0.ledgerKey == row.ledgerKey })?.economicKind == .unresolved,
              "Purpose correction did not update the ledger")
    state.setOwnership(.external, for: row.accountID)
    try check(state.snapshot.accounts.count == original.accounts.count && state.rawSnapshot.accounts.count == original.accounts.count + 1,
              "Account exclusion changed source evidence")
    state.setOwnership(.owned, for: row.accountID)
    try check(state.snapshot.transactions.first(where: { $0.ledgerKey == row.ledgerKey })?.economicKind == .unresolved,
              "Restoring an account lost a purpose correction")
    await state.undoStatementGroup(id)
    try check(state.rawSnapshot == original && state.failedStatements.isEmpty, "Batch undo changed existing evidence")
    state.addStatements([file])
    state.lock()
    try await Task.sleep(for: .milliseconds(100))
    try check(state.journal == nil && state.failedStatements.isEmpty && state.snapshot.accounts.isEmpty,
              "Late statement work survived lock")
    await state.openPersonal()
    try check(state.rawSnapshot == original, "Cancelled drop changed the ledger")

    let mismatch = folder.appendingPathComponent("unbalanced.csv")
    let input = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "480.00", with: "481.00")
    try Data(input.utf8).write(to: mismatch)
    state.lastStatementGroup = UUID()
    state.addStatements([mismatch, mismatch])
    try await waitForIntake(state)
    try check(state.lastStatementGroup == nil, "A draft-only receipt offered to undo a previous import")
    try check(state.rawSnapshot == original && state.statementDrafts.count == 1 && state.failedStatements.isEmpty,
              "Balance mismatch affected totals or was lost")
    state.showingStatementReview = true
    state.lock()
    try check(state.statementDrafts.isEmpty && !state.showingStatementReview, "Review details survived lock")
    await state.openPersonal()
    guard var draft = state.statementDrafts.first, let end = draft.end else { throw Failure("Draft lost after reopening") }
    try check(draft.difference == 1, "Draft gap changed after reopening")
    let account = CardStatementImporter.account(name: "Reviewed checking", institution: "Example Bank", kind: .checking,
                                               currency: "USD", closingBalance: 481, asOf: end)
    await state.resolveStatement(draft, account: account)
    try check(state.rawSnapshot == original && state.statementDrafts.count == 1, "Uncorrected statement reached the ledger")
    draft.rows.append(.init(date: end, merchant: "Interest", amount: Decimal(25) / 100, category: "Income"))
    await state.saveCorrections(draft)
    state.lock()
    await state.openPersonal()
    try check(state.statementDrafts == [draft] && state.rawSnapshot == original, "Unfinished corrections were lost or posted")
    draft.rows[2].amount = 1
    await state.resolveStatement(draft, account: account)
    try check(state.statementDrafts.isEmpty && state.rawSnapshot.transactions.count == original.transactions.count + 3,
              "Corrected statement failed to post")
    let posted = state.rawSnapshot
    state.addStatements([mismatch])
    try await waitForIntake(state)
    try check(state.rawSnapshot == posted && state.statementDrafts.isEmpty, "Corrected statement was queued twice")
    guard let reviewed = state.lastStatementGroup else { throw Failure("No undo for reviewed statement") }
    await state.undoStatementGroup(reviewed)
    try check(state.rawSnapshot == original, "Review undo did not restore original ledger")
}
