import Foundation
import FinanceCore
import FinanceIntegrations

/// Adding statements and accounts by hand.
extension AppState {
    func addStatement(forAccountID id: String) {
        guard isReady, !isLocked, !isBusy else { return }
        add(.file)
        statementAccountID = id
    }

    func addStatement(_ url: URL) {
        addStatements([url])
    }

    func beginStatementPicker() -> UUID? {
        guard showingAddData, source == .file, isReady, !isLocked, !isBusy, statementBatch.automatic == nil else { return nil }
        let request = UUID()
        statementBatch.pickerRequest = request
        return request
    }

    func consumeStatementPicker(_ request: UUID) -> Bool {
        guard statementBatch.pickerRequest == request else { return false }
        statementBatch.pickerRequest = nil
        return showingAddData && source == .file && isReady && !isLocked && !isBusy && statementBatch.automatic == nil
    }

    func finishStatementPicker(_ request: UUID, result: Result<[URL], Error>) {
        guard consumeStatementPicker(request) else { return }
        switch result {
        case .success(let urls): addStatements(urls, appending: statementBatch.isBatch)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { errorMessage = error.localizedDescription }
        }
    }

    func addStatements(_ urls: [URL], appending: Bool = false) {
        guard isReady, !isLocked, !isBusy else { return }
        guard !urls.isEmpty, !readingStatements else { return }
        if personalReady, statementAccountID == nil, !reviewBeforeImport, !appending {
            let generation = session
            showingAddData = false
            readingStatements = true
            notice = "Reading statements…"
            Task { [weak self] in
                guard let self, session == generation, personalReady else { return }
                await importAutomatically(urls)
            }
            return
        }
        source = .file
        if !showingAddData { statementAccountID = nil }
        statementBatch.add(urls, appending: appending)
        if isSample { privacyMonitor.arm() }
        showingAddData = true
    }

    func add(_ type: DataSource = .file) {
        guard isReady, !isLocked, !isBusy else { return }
        reviewBeforeImport = false
        statementAccountID = nil
        statementBatch = StatementBatch()
        source = type
        if isSample { privacyMonitor.arm() }
        showingAddData = true
    }

    func didDismissDataSheet() {
        reviewBeforeImport = false
        statementAccountID = nil
        if personalReady, statementBatch.isBatch, statementBatch.importedCount > 0 {
            let processed = statementBatch.importedCount
            let entries = statementBatch.files.reduce(0) { count, file in
                if case .imported(let added) = file.outcome { return count + added }
                return count
            }
            notice = "Processed \(processed) of \(statementBatch.files.count) files. " +
                (entries == 0 ? "No new transactions." : "Added \(entries) new transaction\(entries == 1 ? "" : "s").")
        }
        statementBatch = StatementBatch()
        statementAccountID = nil
        if isSample { privacyMonitor.disarm() }
    }

    func importData(origin: ImportSource = ImportSource(.statement, label: "Statement"),
                    _ read: @escaping @Sendable () throws -> LedgerSnapshot) async -> Bool {
        guard isReady, !isLocked else { return false }
        return await performOperation { [self] in
            try await activatePersonal()
            guard let store else { throw AppIssue.workspaceUnavailable }
            let ledger = rawSnapshot
            // Rows another file already brought in, under a different description, are left out here.
            let (file, overlap) = try await Self.background { () throws -> (LedgerSnapshot, ImportOverlap) in
                let read = try read()
                guard origin.kind == .statement else { return (read, ImportOverlap(new: read.transactions, known: [], repeats: [])) }
                let trimmed = read.removingRepeats(of: ledger)
                return (trimmed.snapshot, trimmed.overlap)
            }
            lastOverlap = overlap
            let (combined, edits, history) = try await Self.background {
                try store.merge(file, source: origin)
                let snapshot = try store.snapshot(), edits = try store.overlay()
                return (snapshot, edits, try store.imports())
            }
            let projection = try await preparedLedger(combined, overlay: edits)
            let previousCount = rawSnapshot.transactions.count
            present(combined, overlay: edits, imports: history, preparation: projection)
            scheduleLocalPurchaseCategories()
            await refreshReminders()
            try Task.checkCancellation()
            if let account = file.accounts.first { currency = account.currency.uppercased() }
            selectionDate = min(file.transactions.map(\.date).max() ?? file.accounts.map(\.asOf).max() ?? .now, .now)
            let added = max(0, combined.transactions.count - previousCount)
            if showingAddData, source == .file, statementBatch.isBatch { return }
            if file.transactions.isEmpty { notice = "Account saved." }
            else if added == 0 { notice = "Statement reconciled. All postings were already in the ledger." }
            else {
                let already = overlap.known.count + overlap.repeats.count
                notice = "Imported \(added) new transaction\(added == 1 ? "" : "s")." +
                    (already == 0 ? "" : " \(already) were already in the ledger.")
            }
            destination = .today
        }
    }
}
