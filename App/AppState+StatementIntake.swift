import Foundation
import FinanceCore
import FinanceIntegrations
import FinanceStorage

private struct ReadDocument: Sendable {
    let url: URL
    var evidence: StatementEvidence?
    var draft: StatementDraft?
    var problem: AutomaticStatement.Issue?

    var unchanged = false

    static func read(_ url: URL, known: Set<String>) async throws -> Self {
        do {
            try Task.checkCancellation()
            let file = try StatementDocument.read(StatementSelection(url: url))
            // Avoid running OCR and table recognition again for an unchanged archive.
            if !known.isEmpty, known.contains(AutomaticStatement.identity(of: file.data)) {
                return Self(url: url, unchanged: true)
            }
            switch try await AutomaticStatement.intake(data: file.data, filename: file.filename) {
            case .verified(let evidence): return Self(url: url, evidence: evidence)
            case .review(let draft, _): return Self(url: url, draft: draft)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return Self(url: url, problem: error as? AutomaticStatement.Issue ?? .unreadable)
        }
    }
}

extension AppState {
    func inspectStatements() {
        guard personalReady, !isBusy else { return }
        let urls = failedStatements
        add(.file)
        reviewBeforeImport = true
        addStatements(urls)
    }

    private func readDocuments(_ urls: [URL], known: Set<String>) async throws -> [ReadDocument] {
        try await withThrowingTaskGroup(of: ReadDocument.self) { group in
            var result = [ReadDocument]()
            var queue = urls.makeIterator()
            for _ in 0..<2 {
                if let url = queue.next() { group.addTask { try await ReadDocument.read(url, known: known) } }
            }
            while let document = try await group.next() {
                try Task.checkCancellation()
                result.append(document)
                notice = "Read \(result.count) of \(urls.count) statements"
                if let url = queue.next() { group.addTask { try await ReadDocument.read(url, known: known) } }
            }
            return result
        }
    }

    func importAutomatically(_ urls: [URL]) async {
        guard personalReady, let store else { readingStatements = false; return }
        let generation = session, revision = ledgerRevision
        failedStatements = []
        let done = await performOperation { [self] in
            let previous = Set(statementDrafts.map(\.id))
            let known = try await Self.background { try store.documentDigests().union(previous) }
            let files = try await readDocuments(urls, known: known)
            let ledger = rawSnapshot, suffixes = overlay.accountSuffixes
            let candidates = files.compactMap(\.evidence) + deferredDocuments
            let plan = try await Self.background {
                StatementPlan(candidates, stored: ledger, suffixes: suffixes, known: known)
            }
            guard ledgerRevision == revision, session == generation else { throw CancellationError() }
            committingStatements = true
            notice = "Reconciling statements…"
            let group = UUID()
            let drafts = files.compactMap(\.draft)
            let count = try await Self.background { try store.importDocuments(plan.accepted, group: group, drafts: drafts) }
            if !drafts.isEmpty { statementDrafts = try await Self.background { try store.statementDrafts() } }
            if count > 0 {
                try await reloadStatements(store)
                lastStatementGroup = group
                overviewMonthly = false
                destination = .overview
                if !snapshot.accounts.contains(where: { $0.currency.uppercased() == currency }),
                   let code = snapshot.accounts.first?.currency { currency = code.uppercased() }
            }
            deferredDocuments = plan.deferred
            let deferred = Set(plan.deferred.map(\.digest))
            failedStatements = files.filter { !$0.unchanged && $0.draft == nil && ($0.evidence.map { deferred.contains($0.digest) } ?? true) }.map(\.url)
            let reasons = Set(files.compactMap { $0.problem?.rawValue }).sorted()
            let addedDrafts = Set(drafts.map(\.id)).subtracting(previous).count
            // A receipt for drafts alone must never offer to undo an unrelated earlier import.
            if count == 0 && addedDrafts > 0 { lastStatementGroup = nil }
            let unchanged = plan.unchanged + drafts.count - addedDrafts + files.filter(\.unchanged).count
            var summary = ["\(count) imported", "\(unchanged) unchanged"]
            if addedDrafts > 0 { summary.append("\(addedDrafts) saved for review") }
            let pending = files.filter { $0.problem != nil }.count + plan.deferred.count
            if pending > 0 { summary.append("\(pending) left out") }
            if !deferred.isEmpty { summary.append(AutomaticStatement.Issue.conflict.rawValue) }
            notice = (summary + reasons).joined(separator: ", ")
            statementNotice = true
            if count > 0 { await refreshReminders() }
        }
        if generation == session {
            readingStatements = false
            committingStatements = false
            if !done { notice = "Import stopped. Check import history for any completed statements." }
        }
    }

    func saveForReview(_ draft: StatementDraft) async -> Bool {
        guard personalReady, let store else { return false }
        return await performOperation { [self] in
            statementDrafts = try await Self.background {
                _ = try store.importDocuments([], group: UUID(), drafts: [draft])
                return try store.statementDrafts()
            }
            lastStatementGroup = nil
            notice = statementDrafts.contains { $0.id == draft.id }
                ? "Saved for review. Your balances are unchanged." : "This statement is already in your ledger."
            statementNotice = true
        }
    }

    func saveCorrections(_ draft: StatementDraft) async {
        guard personalReady, let store else { return }
        _ = await performOperation { [self] in
            try await Self.background { try store.saveDraftRows(draft.rows, digest: draft.id) }
            if let index = statementDrafts.firstIndex(where: { $0.id == draft.id }) {
                statementDrafts[index].rows = draft.rows
            }
            errorMessage = nil
        }
    }

    func discardStatement(_ draft: StatementDraft) async {
        guard personalReady, let store else { return }
        _ = await performOperation { [self] in
            try await Self.background { try store.discardDraft(draft.id) }
            statementDrafts.removeAll { $0.id == draft.id }
            if statementDrafts.isEmpty { showingStatementReview = false }
            lastStatementGroup = nil
            notice = "Removed the draft. Your ledger is unchanged."
        }
    }

    func resolveStatement(_ draft: StatementDraft, account: FinancialAccount) async {
        guard personalReady, let store, statementDrafts.contains(where: { $0.id == draft.id }) else { return }
        let ledger = rawSnapshot, knownSuffix = overlay.accountSuffixes[account.id]
        _ = await performOperation { [self] in
            if let printed = draft.suffix, let knownSuffix, printed != knownSuffix {
                throw ProviderError.invalidStatement("Choose the account with the matching last four digits.")
            }
            let group = UUID()
            try await Self.background {
                var evidence = try draft.resolved(account: account)
                evidence.snapshot = evidence.snapshot.removingRepeats(of: ledger).snapshot
                _ = try store.importDocuments([evidence], group: group, resolving: draft.id)
            }
            statementDrafts.removeAll { $0.id == draft.id }
            if statementDrafts.isEmpty { showingStatementReview = false }
            try await reloadStatements(store)
            lastStatementGroup = group
            currency = account.currency.uppercased()
            selectionDate = min(draft.rows.map(\.date).max() ?? account.asOf, .now)
            notice = "Reviewed statement posted to the ledger."
            statementNotice = true
            await refreshReminders()
        }
    }

    private func reloadStatements(_ store: LedgerStore) async throws {
        let (snapshot, edits, history) = try await Self.background {
            let snapshot = try store.snapshot(), edits = try store.overlay()
            return (snapshot, edits, try store.imports())
        }
        let projection = try await preparedLedger(snapshot, overlay: edits)
        present(snapshot, overlay: edits, imports: history, preparation: projection)
        scheduleLocalPurchaseCategories()
    }

    func undoStatementGroup(_ id: UUID) async {
        guard personalReady, let store, id == lastStatementGroup else { return }
        let before = Set(rawSnapshot.transactions.map(TransactionKey.init))
        _ = await performOperation { [self] in
            try await Self.background { try store.undoDocuments(id) }
            try await reloadStatements(store)
            forgetTags(missingSince: before)
            lastStatementGroup = nil
            deferredDocuments = []
            failedStatements = []
            notice = "Undid the statement import."
            await refreshReminders()
        }
    }
}
