import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FinanceCore
import FinanceIntegrations

private struct StatementReviewPlan {
    var reader = PDFStatementReader.standard
    var draft = ImportAccountDraft(kind: nil)
    var convention = CardAmountConvention.signedLedger
    var confirmedDate = false
    var reuseAccount = false
    enum EditedField: Hashable { case balance, currency, kind, date }
    var edited: Set<EditedField> = []
    var hadPrintedCurrency = false
    var printedEnd: Date?
    var initialSuggestionsApplied = false
}

private struct ImportPreviewKey: Equatable {
    let reader: PDFStatementReader
    let convention: CardAmountConvention
    let anchor: Date?
    let accountKind: AccountKind?
    let attempt: Int
}

struct StatementImportView: View {
    @Bindable var state: AppState
    let accounts: [FinancialAccount]
    let finish: () -> Void
    @State private var pickerRequest: UUID?
    @State private var showFiles = false
    @State private var plans: [UUID: StatementReviewPlan] = [:]
    @State private var reader = StatementReviewReader()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                Image(systemName: "doc.text").font(.role(.heading)).foregroundStyle(Color.textSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headerTitle)
                        .font(.role(.bodyStrong)).lineLimit(1).truncationMode(.middle)
                    if state.statementBatch.isBatch, let index = state.statementBatch.files.firstIndex(where: { $0.id == state.statementBatch.activeID }) {
                        Text("File \(index + 1) of \(state.statementBatch.files.count), \(state.statementBatch.importedCount) imported")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary).accessibilityIdentifier("import-batch-progress")
                    } else if state.statementBatch.files.isEmpty {
                        Text("Select one or more PDF, CSV, Excel (.xlsx), OFX or QFX files.")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    }
                }
                Spacer()
                if state.statementBatch.isBatch, state.statementSelection != nil, !state.isSample {
                    Button("File list") { showFiles.toggle() }.popover(isPresented: $showFiles) {
                        fileList.frame(width: 330).padding(12)
                    }
                }
                Button(state.statementBatch.isBatch ? "Add files…" : state.statementSelection == nil ? "Choose files…" : "Change file…") {
                    pickerRequest = state.beginStatementPicker()
                }
                    .accessibilityIdentifier("import-choose-file").disabled(state.isBusy || state.statementBatch.automatic != nil)
            }.padding(12).background(Color.well, in: RoundedRectangle(cornerRadius: 7))
            if let file = state.statementSelection {
                StatementFileReview(state: state, accounts: accounts, file: file, reader: reader,
                                    initial: initialPlan(file)) { result, plan, accountID, suffix in
                    guard state.showingAddData, state.statementBatch.activeID == file.id, !state.isLocked else { return }
                    state.errorMessage = nil
                    if result.imported {
                        plans[file.id] = nil
                        if let accountID, state.statementBatch.isBatch {
                            state.statementBatch.reusedAccountID = plan.reuseAccount ? accountID : nil
                            if state.statementBatch.confirmedSuffixes[accountID] == nil {
                                state.statementBatch.confirmedSuffixes[accountID] = suffix
                            }
                        }
                    } else {
                        plans[file.id] = plan
                    }
                    if state.statementBatch.isBatch {
                        state.statementBatch.finish(file.id, with: result)
                    } else if result.imported {
                        finish()
                    }
                }.id(file.id)
            } else if state.statementBatch.isBatch {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(state.statementBatch.importedCount) of \(state.statementBatch.files.count) files imported")
                        .font(.role(.bodyStrong)).accessibilityIdentifier("import-batch-summary")
                    fileList
                    HStack {
                        Button("Done", action: finish).accessibilityIdentifier("import-batch-done")
                        Spacer()
                        Button("View history") { state.destination = .history; finish() }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("import-view-history")
                    }
                }
            }
        }
        .background {
            if let request = pickerRequest {
                StatementFilePicker(request: request) { completed, result in
                    state.finishStatementPicker(completed, result: result)
                    if pickerRequest == completed { pickerRequest = nil }
                }.id(request)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard state.showingAddData, state.source == .file, !state.isBusy, !state.isLocked,
                  !urls.isEmpty, urls.allSatisfy(StatementDocument.supports) else { return false }
            state.addStatements(urls, appending: !state.statementBatch.files.isEmpty)
            return true
        }
    }

    private func initialPlan(_ file: StatementSelection) -> StatementReviewPlan {
        if let existing = plans[file.id] { return existing }
        var plan = StatementReviewPlan()
        if let id = state.statementBatch.reusedAccountID ?? (state.statementBatch.importedCount == 0 ? state.statementAccountID : nil) {
            plan.draft.target = .existing(id)
            plan.reuseAccount = true
        }
        if let policy = state.statementBatch.automatic { plan.convention = policy.convention }
        return plan
    }

    private var headerTitle: String {
        if let file = state.statementSelection {
            return state.isSample ? "Unlock to review selected statements" : file.url.lastPathComponent
        }
        return state.statementBatch.isBatch ? "Statement review complete" : "Choose or drop statements"
    }

    private var fileList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(state.statementBatch.files) { file in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.selection.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            if case .failed(let message) = file.outcome {
                                Text(message).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                            }
                        }
                        Spacer()
                        Text(file.id == state.statementBatch.activeID ? "In review" : file.outcome.label)
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        if state.statementBatch.activeID == nil, !file.outcome.imported {
                            Button("Review") { state.statementBatch.retry(file.id) }.controlSize(.small)
                                .accessibilityLabel("Review " + file.selection.url.lastPathComponent)
                        }
                    }.padding(.vertical, 6)
                    Divider()
                }
            }
        }.frame(height: min(210, CGFloat(state.statementBatch.files.count) * 37 + 6))
    }
}

private struct StatementFilePicker: View {
    let request: UUID
    var types = StatementDocument.types
    var allowsMultiple = true
    let complete: (UUID, Result<[URL], Error>) -> Void
    @State private var presented = false

    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .fileImporter(isPresented: $presented, allowedContentTypes: types,
                          allowsMultipleSelection: allowsMultiple) { result in complete(request, result) }
            .onAppear { presented = true }
    }
}

private struct StatementFileReview: View {
    @Bindable var state: AppState
    let accounts: [FinancialAccount]
    let file: StatementSelection
    let reader: StatementReviewReader
    let finish: (StatementBatch.Outcome, StatementReviewPlan, String?, String?) -> Void
    @State private var plan: StatementReviewPlan
    @State private var parsed: ReviewedStatement?
    @State private var parsedKey: ImportPreviewKey?
    @State private var problem: String?
    @State private var inspected = false
    @State private var saving = false
    @State private var attempt = 0
    @State private var confirmAutomatic = false
    @State private var pauseReason: String?
    @State private var extractionPicker: UUID?

    init(state: AppState, accounts: [FinancialAccount], file: StatementSelection, reader: StatementReviewReader,
         initial: StatementReviewPlan, finish: @escaping (StatementBatch.Outcome, StatementReviewPlan, String?, String?) -> Void) {
        self.state = state
        self.accounts = accounts
        self.file = file
        self.reader = reader
        self.finish = finish
        _plan = State(initialValue: initial)
    }

    private var existingAccount: FinancialAccount? {
        guard case .existing(let id) = plan.draft.target else { return nil }
        return accounts.first { $0.id == id }
    }
    private var key: ImportPreviewKey {
        let kind = existingAccount?.kind ?? (plan.edited.contains(.kind) ? plan.draft.kind : nil)
        let date = plan.confirmedDate && plan.printedEnd == nil ? Calendar.current.startOfDay(for: plan.draft.asOf) : nil
        return ImportPreviewKey(reader: plan.reader, convention: plan.convention, anchor: date,
                                accountKind: state.statementBatch.automatic != nil ? nil : kind,
                                attempt: attempt)
    }
    private var account: FinancialAccount? { plan.draft.account(in: accounts, manual: false) }
    private var currency: String { existingAccount?.currency ?? plan.draft.currency.uppercased() }
    private var canSave: Bool {
        guard !saving, !state.isBusy, parsedKey == key, let parsed, !state.isLocked, state.isReady, !state.isSample else { return false }
        switch parsed {
        case .bank(let batch): return !batch.accounts.isEmpty
        case .tabular(let preview):
            guard preview.canImport, let account, plan.confirmedDate || plan.printedEnd != nil else { return false }
            if let end = plan.printedEnd, Calendar.current.startOfDay(for: end) > Calendar.current.startOfDay(for: Date()) { return false }
            guard Calendar.current.startOfDay(for: account.asOf) <= Calendar.current.startOfDay(for: Date()) else { return false }
            return preview.detectedCurrency.map { $0.caseInsensitiveCompare(account.currency) == .orderedSame } ?? true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if file.url.pathExtension.lowercased() == "pdf", state.personalReady, state.statementBatch.automatic == nil {
                HStack(spacing: 8) {
                    Text("PDF reader").font(.role(.body)).foregroundStyle(Color.textSecondary)
                    Menu(plan.reader.title) {
                        Button("PDF text and OCR") { selectReader(.standard) }
                        Button("Recognize table layout on this Mac") { selectReader(.documentRecognition) }
                            .accessibilityIdentifier("import-reader-vision")
                        Divider()
                        Button("Choose Docling extraction…") { extractionPicker = state.beginStatementPicker() }
                            .accessibilityIdentifier("import-reader-docling")
                        Button("Show Docling converter and guide in Finder") {
                            if let launcher = Bundle.main.url(forResource: "Convert Statements", withExtension: "command", subdirectory: "Docling") {
                                NSWorkspace.shared.activateFileViewerSelecting([launcher])
                            }
                        }
                    }.fixedSize().accessibilityIdentifier("import-pdf-reader")
                    Spacer()
                    if needsTableRecognition {
                        Button("Try table layout") { selectReader(.documentRecognition) }
                            .accessibilityLabel("Try on-device table recognition")
                            .accessibilityIdentifier("import-try-table-layout")
                    }
                }.disabled(saving || state.isBusy)
            }
            if state.statementBatch.automatic != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Importing reconciled PDFs to " + (existingAccount?.name ?? plan.draft.name)).font(.role(.body))
                    Spacer()
                    Button(saving || state.isBusy ? "Stop after this file" : "Stop automatic import") {
                        state.statementBatch.automatic = nil
                        pauseReason = "Automatic import stopped."
                    }
                        .accessibilityIdentifier("import-stop-automatic")
                }
            } else if let pauseReason {
                Text(pauseReason).font(.role(.body)).foregroundStyle(Color.textSecondary)
            }
            if let problem {
                HStack {
                    Text(problem).font(.role(.body)).foregroundStyle(Color.attention).textSelection(.enabled)
                    Spacer()
                    Button("Retry") { attempt += 1 }.disabled(state.isBusy)
                }
            }
            if let parsed {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch parsed {
                        case .bank(let batch):
                            ForEach(batch.accounts) { destination in
                                let rows = batch.transactions.filter { $0.accountID == destination.id }
                                VStack(alignment: .leading, spacing: 5) {
                                    Caption(destination.name)
                                    Text("Closing balance  " + money(destination.balance, destination.currency, cents: true))
                                        .font(.role(.amountStrong))
                                    Text(destination.asOf.formatted(date: .abbreviated, time: .omitted)).font(.role(.caption))
                                    PostingPreviewTable(rows: rows.map { .init(id: AppState.rowKey($0), date: $0.date, merchant: $0.merchant,
                                                                                amount: $0.amount, category: $0.category, evidence: $0.id) },
                                                        currency: destination.currency)
                                }
                            }
                        case .tabular(let preview): tabularReview(preview)
                        }
                    }.padding(.trailing, 4).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(inspected ? 445 : 355, max(210, (NSScreen.main?.visibleFrame.height ?? 760) - 340)))
                 .disabled(state.statementBatch.automatic != nil || saving)
            } else if problem == nil {
                ProgressView("Reading statement on this Mac…").font(.role(.body)).padding(.vertical, 10)
            }
            HStack {
                if state.statementBatch.isBatch {
                    Button("Skip file") {
                        var message = problem ?? state.errorMessage
                        if case let .tabular(value) = parsed { message = message ?? value.issues.first }
                        finish(message.map(StatementBatch.Outcome.failed) ?? .skipped, plan, nil, nil)
                    }.disabled(state.isBusy || saving || state.statementBatch.automatic != nil)
                     .accessibilityIdentifier("import-skip-file")
                } else {
                    Label("Local, encrypted ledger", systemImage: "lock").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                if state.isBusy || saving || (parsed != nil && parsedKey != key) { ProgressView().controlSize(.small) }
                if state.statementBatch.isBatch, plan.reuseAccount, state.statementBatch.automatic == nil,
                   case .tabular(let preview) = parsed, let account, matchesPrintedStatement(preview, account: account) {
                    Button("Import matching PDFs…") { confirmAutomatic = true }
                        .disabled(!canSave).accessibilityIdentifier("import-matching-pdfs")
                }
                Button(state.statementBatch.isBatch ? "Import and continue" : "Import statement") { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("import-commit").disabled(!canSave || state.statementBatch.automatic != nil)
            }
        }
        .confirmationDialog("Import reconciled PDFs to " + (account?.name ?? "this account") + "?",
                            isPresented: $confirmAutomatic) {
            Button("Import matching PDFs") {
                guard state.showingAddData, state.source == .file, state.statementSelection?.id == file.id,
                      canSave, let account, case .tabular(let preview) = parsed, let suffix = preview.detectedAccountSuffix,
                      matchesPrintedStatement(preview, account: account), plan.reuseAccount else { return }
                let policy = StatementBatch.AutomaticImport(accountID: account.id, currency: account.currency,
                                                            kind: account.kind, convention: plan.convention,
                                                            accountSuffix: suffix)
                state.statementBatch.automatic = policy
                save(automatic: policy.id)
            }.accessibilityIdentifier("import-confirm-matching-pdfs")
            Button("Cancel", role: .cancel) {}
        } message: {
            if case .tabular(let preview) = parsed, let suffix = preview.detectedAccountSuffix {
                Text("This includes the current file and remaining PDFs in this selection. Each must show account ending in " + suffix + ", match the account type and currency, and reconcile to its printed balances. Review resumes at the first uncertain file.")
            }
        }
        .task(id: key) {
            let request = key
            guard activeReview(request) else { return }
            problem = nil
            if state.isSample { await state.openPersonal() }
            guard activeReview(request) else { return }
            guard state.isReady, !state.isLocked, !state.isSample else {
                problem = "Unlock your personal workspace to review this statement."
                return
            }
            do {
                let result = try await reader.read(file, convention: request.convention, ending: request.anchor,
                                                   accountKind: request.accountKind, using: request.reader)
                guard activeReview(request), state.personalReady else { return }
                parsed = result
                parsedKey = request
                if case .tabular(let preview) = result { apply(preview) }
                if let policy = state.statementBatch.automatic, !saving {
                    if case .tabular(let preview) = result, let target = account,
                       state.statementBatch.authorizes(file, preview: preview, account: target), canSave {
                        save(automatic: policy.id)
                    } else {
                        state.statementBatch.automatic = nil
                        pauseReason = "Automatic import paused. Review this file’s account, dates and balances."
                    }
                }
            } catch {
                guard activeReview(request), state.personalReady else { return }
                parsed = nil
                parsedKey = nil
                problem = error.localizedDescription
                state.statementBatch.automatic = nil
            }
        }
        .background {
            if let request = extractionPicker {
                StatementFilePicker(request: request, types: [UTType(exportedAs: "com.stashed.personal.statement-extract")],
                                    allowsMultiple: false) { completed, result in
                    guard extractionPicker == completed else { return }
                    extractionPicker = nil
                    guard state.consumeStatementPicker(completed), state.personalReady,
                          state.statementSelection?.id == file.id else { return }
                    switch result {
                    case .success(let urls):
                        if urls.count == 1, let url = urls.first { selectReader(.docling(url)) }
                    case .failure(let error):
                        if (error as NSError).code != NSUserCancelledError { problem = "The extraction file could not be selected." }
                    }
                }.id(request)
            }
        }
    }

    private func activeReview(_ request: ImportPreviewKey) -> Bool {
        !Task.isCancelled && request == key && state.showingAddData && state.source == .file &&
            state.statementBatch.activeID == file.id && !state.isLocked
    }

    private var needsTableRecognition: Bool {
        guard plan.reader == .standard else { return false }
        if problem != nil { return true }
        guard parsedKey == key, case let .tabular(preview) = parsed else { return false }
        return !preview.canImport && !preview.requiresStatementEnd
    }

    private func selectReader(_ method: PDFStatementReader) {
        guard state.personalReady, state.statementBatch.activeID == file.id, !saving, !state.isBusy else { return }
        state.statementBatch.automatic = nil
        parsed = nil
        parsedKey = nil
        problem = nil
        state.errorMessage = nil
        if !plan.edited.contains(.date) {
            if plan.printedEnd != nil { plan.draft.asOf = .now }
            plan.confirmedDate = false
        }
        plan.printedEnd = nil
        if !plan.edited.contains(.balance) { plan.draft.balance = "" }
        if !plan.edited.contains(.kind) { plan.draft.kind = nil }
        if plan.hadPrintedCurrency, !plan.edited.contains(.currency) { plan.draft.currency = "" }
        plan.hadPrintedCurrency = false
        plan.initialSuggestionsApplied = false
        plan.reader = method
        attempt += 1
    }

    private func tabularReview(_ preview: CardStatementPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if preview.extractionSource != .native {
                let source = preview.extractionSource == .docling ? "Docling extraction matched to this PDF." : "Table layout recognized on this Mac."
                Text(source + (preview.reconcilesPrintedBalances ? " The rows reconcile to the printed balances." : " Compare the rows with the original statement."))
                    .font(.role(.body)).accessibilityIdentifier("import-extraction-evidence")
                if let explanation = balanceExplanation(preview) {
                    Text(explanation).font(.role(.body)).foregroundStyle(Color.textSecondary)
                        .accessibilityIdentifier("import-balance-explanation")
                }
            }
            HStack {
                Text("Purchases in a single amount column").font(.role(.body))
                Spacer()
                Picker("Purchase sign", selection: $plan.convention) {
                    Text("Negative").tag(CardAmountConvention.signedLedger)
                    Text("Positive").tag(CardAmountConvention.chargesPositive)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 155).accessibilityIdentifier("import-sign")
            }
            if !preview.issues.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Review the source file").font(.role(.bodyStrong))
                    ForEach(Array(preview.issues.prefix(8).enumerated()), id: \.offset) { _, issue in Text(issue).font(.role(.caption)) }
                    if preview.issues.count > 8 { Text("Plus \(preview.issues.count - 8) more issues.").font(.role(.caption)) }
                }.foregroundStyle(Color.attention).textSelection(.enabled)
            }
            if !preview.notices.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Check before importing").font(.role(.bodyStrong))
                    ForEach(Array(preview.notices.prefix(4).enumerated()), id: \.offset) { _, notice in Text(notice).font(.role(.caption)) }
                }.textSelection(.enabled).accessibilityIdentifier("import-notices")
            }
            HStack(spacing: 22) {
                metric("Transactions", String(preview.rows.count))
                metric("Money out", money(preview.charges, currency, cents: true))
                metric("Money in", money(preview.payments, currency, cents: true))
            }.accessibilityIdentifier("import-review-totals")
            DisclosureGroup(isExpanded: $inspected) {
                PostingPreviewTable(rows: preview.rows.map { .init(id: $0.id, date: $0.date, merchant: $0.merchant,
                                                                   amount: $0.amount, category: $0.category, evidence: $0.evidence) },
                                    currency: currency)
            } label: {
                Text(preview.usedOCR ? "Review recognized transactions" : "Review transactions")
                    .font(.role(.bodyStrong))
            }.accessibilityIdentifier("import-review-rows")
            Divider()
            Caption("Post to account")
            ImportAccountFields(draft: editableDraft, available: accounts, manual: false)
            if let code = preview.detectedCurrency, code.caseInsensitiveCompare(currency) != .orderedSame {
                Text("This statement is in " + code + ". Choose an account in that currency.")
                    .font(.role(.caption)).foregroundStyle(Color.attention)
            }
            if let suffix = preview.detectedAccountSuffix {
                Text("Printed account ending in " + suffix).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                if let account, let prior = state.statementBatch.confirmedSuffixes[account.id], prior != suffix {
                    Text("Earlier statements sent to this account ended in " + prior + ". Check the destination.")
                        .font(.role(.caption)).foregroundStyle(Color.attention)
                }
            }
            if plan.printedEnd == nil {
                Toggle("I checked the statement end date", isOn: Binding(get: { plan.confirmedDate }, set: {
                    plan.confirmedDate = $0
                    if $0 { plan.edited.insert(.date) }
                }))
                    .font(.role(.body)).accessibilityIdentifier("import-confirm-date")
                Text("The file has no identifiable closing date. Use the date printed on your statement.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
            } else if let end = plan.printedEnd, Calendar.current.startOfDay(for: end) > Calendar.current.startOfDay(for: Date()) {
                Text("The printed statement end is in the future. Check the original file.")
                    .font(.role(.caption)).foregroundStyle(Color.attention)
            }
            if state.statementBatch.isBatch {
                Toggle("Use this account for the remaining files", isOn: $plan.reuseAccount)
                    .font(.role(.body)).accessibilityIdentifier("import-reuse-account")
            }
        }
    }

    // Only edits from the controls count as explicit choices. A parsed suggestion can be
    // replaced by a later reader, even when it has the same value as a form default.
    private var editableDraft: Binding<ImportAccountDraft> {
        Binding(get: { plan.draft }, set: { updated in
            let previous = plan.draft
            if previous.balance != updated.balance { plan.edited.insert(.balance) }
            if previous.currency != updated.currency { plan.edited.insert(.currency) }
            if previous.kind != updated.kind { plan.edited.insert(.kind) }
            if previous.asOf != updated.asOf {
                plan.edited.insert(.date)
                plan.confirmedDate = true
            }
            plan.draft = updated
        })
    }

    private func apply(_ value: CardStatementPreview) {
        if !plan.edited.contains(.balance) {
            plan.draft.balance = value.detectedBalance.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
        }
        if !plan.edited.contains(.currency) {
            if let code = value.detectedCurrency { plan.draft.currency = code }
            else if plan.hadPrintedCurrency { plan.draft.currency = "" }
        }
        plan.hadPrintedCurrency = value.detectedCurrency != nil
        if !plan.edited.contains(.kind) { plan.draft.kind = value.detectedAccountKind }
        if !plan.edited.contains(.date) {
            if let end = value.detectedStatementEnd { plan.draft.asOf = end }
            else if plan.printedEnd != nil { plan.draft.asOf = .now }
        }
        plan.printedEnd = value.detectedStatementEnd
        if !plan.initialSuggestionsApplied {
            plan.initialSuggestionsApplied = true
            inspected = value.usedOCR || value.extractionSource != .native || !value.issues.isEmpty || !value.notices.isEmpty
        }
    }

    private func balanceExplanation(_ preview: CardStatementPreview) -> String? {
        guard preview.reconcilesPrintedBalances, let opening = preview.detectedOpeningBalance,
              let closing = preview.detectedBalance else { return nil }
        let unit = preview.detectedCurrency ?? currency
        let end = money(closing, unit, cents: true)
        if closing == opening { return "The opening and closing balances were both \(end)." }
        let verb = closing > opening ? "rose" : "fell"
        let change = money(abs(closing - opening), unit, cents: true)
        return "The balance \(verb) by \(change), from \(money(opening, unit, cents: true)) to \(end)."
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Caption(title)
            Text(value).font(.role(.figure)).monospacedDigit()
        }
    }

    private func matchesPrintedStatement(_ preview: CardStatementPreview, account: FinancialAccount) -> Bool {
        state.statementBatch.matchesPrintedStatement(preview, file: file.url, account: account)
    }

    private func save(automatic policyID: UUID? = nil) {
        guard canSave, let parsed else { return }
        let target = account
        let previousCount = state.snapshot.transactions.count
        saving = true
        state.errorMessage = nil
        Task {
            defer { saving = false }
            guard state.statementBatch.activeID == file.id, state.showingAddData, state.source == .file,
                  policyID == nil || state.statementBatch.automatic?.id == policyID else { return }
            let saved = await state.importData(origin: ImportSource(.statement, label: file.url.lastPathComponent)) {
                switch parsed {
                case .bank(let snapshot): return snapshot
                case .tabular(let preview):
                    guard let target else { throw ProviderError.invalidStatement("Choose a destination account.") }
                    return try preview.snapshot(account: target, closingBalance: target.balance, balanceDate: target.asOf)
                }
            }
            if saved {
                let suffix: String?
                if case .tabular(let preview) = parsed, preview.extractionSource == .native, !preview.usedOCR { suffix = preview.detectedAccountSuffix }
                else { suffix = nil }
                finish(.imported(max(0, state.snapshot.transactions.count - previousCount)), plan, target?.id, suffix)
            } else if policyID != nil {
                state.statementBatch.automatic = nil
                pauseReason = "Automatic import paused before the next file."
            }
        }
    }
}

private struct PostingPreviewRow: Identifiable {
    let id: String
    let date: Date
    let merchant: String
    let amount: Decimal
    let category: String
    let evidence: String
}

private struct PostingPreviewTable: View {
    let rows: [PostingPreviewRow]
    let currency: String
    var body: some View {
        Table(rows) {
            TableColumn("Date") { row in Text(row.date.formatted(.dateTime.month(.abbreviated).day())) }
                .width(min: 53, ideal: 65, max: 80)
            TableColumn("Description") { row in Text(row.merchant).lineLimit(1).help(row.evidence) }
            TableColumn("Category") { row in CategoryLabel(category: row.category) }.width(min: 90, ideal: 120)
            TableColumn("Amount") { row in
                Text(money(row.amount, currency, cents: true)).monospacedDigit()
                    .foregroundStyle(Color.amount(row.amount, category: row.category))
            }
                .width(min: 72, ideal: 82, max: 105)
        }.frame(height: min(210, max(72, CGFloat(rows.count) * 28 + 36)))
    }
}
