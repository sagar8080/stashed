import AppKit
import SwiftUI
import UniformTypeIdentifiers
import FinanceCore
import FinanceIntegrations

extension LedgerOverlay {
    /// Import previews and drafts precede the ledger projection. Apply privacy only to the
    /// display copy so matching, duplicate detection and editing retain the original posting.
    func statementMerchant(_ name: String) -> String {
        guard !privateMerchants.isEmpty, privateMerchants.contains(MerchantName.key(name)) else { return name }
        return Self.privateLabel
    }

    /// Parsing failures can quote an entire source line without a trustworthy merchant field.
    func statementDiagnostic(_ message: String) -> String {
        guard !privateMerchants.isEmpty else { return message }
        if message.contains(": duplicate transaction ID.") { return "Duplicate transaction ID. Check the source file." }
        if let range = message.range(of: "check the date, description and amount (") {
            return String(message[..<range.lowerBound]) + "check the date, description and amount."
        }
        if let range = message.range(of: " in “") { return String(message[..<range.lowerBound]) + "." }
        return message
    }
}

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
    var suggestedSignApplied = false
    /// True once the person chose the purchase sign themselves.
    var editedSign = false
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
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x3) {
                Image(systemName: "doc.text").font(.role(.heading)).foregroundStyle(Color.textSecondary)
                VStack(alignment: .leading, spacing: Space.x1) {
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
                        fileList.frame(width: 330).padding(Space.x3)
                    }
                }
                if state.personalReady && state.statementSelection == nil && state.statementAccountID == nil {
                    Toggle("Review first", isOn: $state.reviewBeforeImport)
                        .accessibilityIdentifier("import-manual-review")
                }
                Button(state.statementBatch.isBatch ? "Add files…" : state.statementSelection == nil ? "Choose files…" : "Change file…") {
                    pickerRequest = state.beginStatementPicker()
                }
                    .accessibilityIdentifier("import-choose-file").disabled(state.isBusy || state.statementBatch.automatic != nil)
            }.padding(Space.x3).background(Color.well, in: RoundedRectangle(cornerRadius: 7))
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
                    } else if result.imported || result == .queued {
                        finish()
                    }
                }.id(file.id)
            } else if state.statementBatch.isBatch {
                VStack(alignment: .leading, spacing: Space.x3) {
                    Text("\(state.statementBatch.importedCount) of \(state.statementBatch.files.count) files imported")
                        .font(.role(.bodyStrong)).accessibilityIdentifier("import-batch-summary")
                    fileList
                    HStack {
                        Button("Done", action: finish).accessibilityIdentifier("import-batch-done")
                        Spacer()
                        Button("View history") { state.destination = .history; finish() }
                            .buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction)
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
                  !urls.isEmpty, urls.contains(where: StatementDocument.supports) else { return false }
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
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(file.selection.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            if case .failed(let message) = file.outcome {
                                Text(state.overlay.statementDiagnostic(message)).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                            }
                        }
                        Spacer()
                        Text(file.id == state.statementBatch.activeID ? "In review" : file.outcome.label)
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        if state.statementBatch.activeID == nil, !file.outcome.imported {
                            Button("Review") { state.statementBatch.retry(file.id) }.controlSize(.small)
                                .accessibilityLabel("Review " + file.selection.url.lastPathComponent)
                        }
                    }.padding(.vertical, Space.x2)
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
    @State private var sourceDigest: String?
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
    private var inReviewQueue: Bool {
        guard let sourceDigest else { return false }
        return state.statementDrafts.contains { $0.id == sourceDigest }
    }

    private var canSave: Bool {
        guard !inReviewQueue, !saving, !state.isBusy, parsedKey == key, let parsed, !state.isLocked, state.isReady, !state.isSample else { return false }
        switch parsed {
        case .bank(let batch): return !batch.accounts.isEmpty
        case .tabular(let preview):
            guard preview.canImport, let account, plan.confirmedDate || plan.printedEnd != nil else { return false }
            if let printed = preview.detectedAccountSuffix, let known = state.overlay.accountSuffixes[account.id], known != printed { return false }
            if let end = plan.printedEnd, Calendar.current.startOfDay(for: end) > Calendar.current.startOfDay(for: Date()) { return false }
            guard Calendar.current.startOfDay(for: account.asOf) <= Calendar.current.startOfDay(for: Date()) else { return false }
            return preview.detectedCurrency.map { $0.caseInsensitiveCompare(account.currency) == .orderedSame } ?? true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if file.url.pathExtension.lowercased() == "pdf", state.personalReady, state.statementBatch.automatic == nil {
                HStack(spacing: Space.x2) {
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
            if inReviewQueue {
                Text("This statement is already in Needs review. Open the saved draft from the sidebar to finish correcting it.")
                    .font(.role(.body)).foregroundStyle(Color.textSecondary)
            }
            if let problem {
                HStack {
                    Text(state.overlay.statementDiagnostic(problem)).font(.role(.body)).foregroundStyle(Color.attention).textSelection(.enabled)
                    Spacer()
                    Button("Retry") { attempt += 1 }.disabled(state.isBusy)
                }
            }
            if let parsed {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.x3) {
                        switch parsed {
                        case .bank(let batch):
                            ForEach(batch.accounts) { destination in
                                let rows = batch.transactions.filter { $0.accountID == destination.id }
                                VStack(alignment: .leading, spacing: Space.x1) {
                                    Caption(destination.name)
                                    Text("Closing balance  " + money(destination.balance, destination.currency, cents: true))
                                        .font(.role(.amountStrong))
                                    Text(destination.asOf.formatted(date: .abbreviated, time: .omitted)).font(.role(.caption))
                                    PostingPreviewTable(rows: rows.map { .init(id: AppState.rowKey($0), date: $0.date, merchant: $0.merchant,
                                                                                amount: $0.amount, category: $0.category, evidence: $0.id, overlay: state.overlay) },
                                                        currency: destination.currency)
                                }
                            }
                        case .tabular(let preview): tabularReview(preview)
                        }
                    }.padding(.trailing, Space.x1).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(inspected ? 445 : 355, max(210, (NSScreen.main?.visibleFrame.height ?? 760) - 340)))
                 .disabled(state.statementBatch.automatic != nil || saving)
            } else if problem == nil {
                ProgressView("Reading statement on this Mac…").font(.role(.body)).padding(.vertical, Space.x3)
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
                    Label("Encrypted on this Mac", systemImage: "lock").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                Spacer()
                if state.isBusy || saving || (parsed != nil && parsedKey != key) { ProgressView().controlSize(.small) }
                if state.statementBatch.isBatch, plan.reuseAccount, state.statementBatch.automatic == nil,
                   case .tabular(let preview) = parsed, let account, matchesPrintedStatement(preview, account: account) {
                    Button("Import matching PDFs…") { confirmAutomatic = true }
                        .disabled(!canSave).accessibilityIdentifier("import-matching-pdfs")
                }
                if inReviewQueue {
                    Button(state.statementBatch.isBatch ? "Keep draft and continue" : "Keep saved draft") {
                        state.notice = "Already saved in Needs review. Your draft edits are unchanged."
                        finish(.queued, plan, nil, nil)
                    }.disabled(state.isBusy || saving || state.statementBatch.automatic != nil)
                } else if parsedKey == key, let sourceDigest, case .tabular(let preview) = parsed,
                          preview.canDraft, !preview.canImport, state.statementBatch.automatic == nil {
                    Button("Import for review") {
                        guard let draft = preview.draft(digest: sourceDigest) else { return }
                        saving = true
                        Task {
                            defer { saving = false }
                            guard state.statementBatch.activeID == file.id, state.showingAddData, state.source == .file else { return }
                            if await state.saveForReview(draft) { finish(.queued, plan, nil, nil) }
                        }
                    }.buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(saving || state.isBusy)
                        .accessibilityIdentifier("import-for-review")
                } else {
                    Button(state.statementBatch.isBatch ? "Import and continue" : "Import statement") { save() }
                        .buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("import-commit").disabled(!canSave || state.statementBatch.automatic != nil)
                }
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
                let (result, digest) = try await reader.readWithIdentity(file, convention: request.convention, ending: request.anchor,
                                                   accountKind: request.accountKind, using: request.reader)
                guard activeReview(request), state.personalReady else { return }
                sourceDigest = digest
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
        plan.suggestedSignApplied = false
        plan.reader = method
        attempt += 1
    }

    private func tabularReview(_ preview: CardStatementPreview) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            if let opening = preview.detectedOpeningBalance, let closing = preview.detectedBalance,
               let calculated = preview.calculatedClosingBalance, calculated != closing {
                let unit = preview.detectedCurrency ?? currency
                let gap = money(abs(calculated - closing), unit, cents: true)
                let direction = calculated > closing ? "above" : "below"
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text("Calculated balance is \(gap) \(direction) the printed balance").font(.role(.bodyStrong))
                    Text("The statement opens at \(money(opening, unit, cents: true)). Net activity is \(signedMoney(calculated - opening, unit, cents: true)).")
                    Text("That gives \(money(calculated, unit, cents: true)). The statement closes at \(money(closing, unit, cents: true)).")
                    if preview.canDraft {
                        Text("Import for review to correct transactions later. This statement stays out of your totals until you resolve it.")
                    }
                    if let other = preview.suggestedConvention(for: existingAccount?.kind ?? plan.draft.kind ?? .other, reading: plan.convention) {
                        Text("Choose \(other == .chargesPositive ? "Positive" : "Negative") for purchases to match the printed balances.")
                    } else {
                        Text("Check for missing or repeated transactions and compare the signs with the statement.")
                    }
                }
                .font(.role(.caption)).monospacedDigit().foregroundStyle(Color.attention)
                .textSelection(.enabled).accessibilityIdentifier("import-balance-difference")
            }
            if preview.extractionSource != .native {
                let source = preview.extractionSource == .docling ? "Docling extraction matched to this PDF." : "Table layout recognized on this Mac."
                Text(source + (preview.reconcilesPrintedBalances ? " The rows reconcile to the printed balances." : " Compare the rows with the original statement."))
                    .font(.role(.body)).accessibilityIdentifier("import-extraction-evidence")
                if let explanation = balanceExplanation(preview) {
                    Text(explanation).font(.role(.body)).foregroundStyle(Color.textSecondary)
                        .accessibilityIdentifier("import-balance-explanation")
                }
            }
            VStack(alignment: .leading, spacing: Space.x2) {
                Text("Which account is this statement for?").font(.role(.bodyStrong)).accessibilityIdentifier("import-account-heading")
                Text("A file does not always say. The account and its type decide how amounts are read and which rows are already in your records.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                ImportAccountFields(draft: editableDraft, available: accounts, manual: false, suffixes: state.overlay.accountSuffixes)
                if let code = preview.detectedCurrency, code.caseInsensitiveCompare(currency) != .orderedSame {
                    Text("This statement is in " + code + ". Choose an account in that currency.")
                        .font(.role(.caption)).foregroundStyle(Color.attention)
                }
                if let suffix = preview.detectedAccountSuffix {
                    Text("Printed account ending in " + suffix).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    if let known = recordedSuffix, known != suffix {
                        Text("This account ends in " + known + ", so the statement belongs to another account. Choose that account or create it.")
                            .font(.role(.caption)).foregroundStyle(Color.attention).accessibilityIdentifier("import-suffix-mismatch")
                    } else if let account, let prior = state.statementBatch.confirmedSuffixes[account.id], prior != suffix {
                        Text("Earlier statements sent to this account ended in " + prior + ". Check the destination.")
                            .font(.role(.caption)).foregroundStyle(Color.attention)
                    }
                }
                if let kind = preview.detectedAccountKind, let chosen = existingAccount?.kind ?? plan.draft.kind, kind != chosen {
                    Text("The statement reads as a " + kind.title.lowercased() + " account, not " + chosen.title.lowercased() + ". Check the account.")
                        .font(.role(.caption)).foregroundStyle(Color.attention)
                }
                if let overlap = overlap(preview) {
                    let already = overlap.known.count + overlap.repeats.count
                    Text(already == 0 ? "All \(overlap.new.count) transactions are new to this account."
                         : overlap.new.isEmpty ? "All \(already) transactions are already in your records. Importing updates the balance only."
                         : "\(already) of these are already in your records and \(overlap.new.count) are new. Only the new ones are added.")
                        .font(.role(.body)).accessibilityIdentifier("import-overlap")
                    if !overlap.repeats.isEmpty {
                        Text("\(overlap.repeats.count) matched a transaction from another file by amount and date, under a different description.")
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                    }
                }
            }
            Rule()
            if let second = preview.secondReading { secondReading(second, preview: preview) }
            HStack {
                Text("Purchases in a single amount column").font(.role(.body))
                Spacer()
                Picker("Purchase sign", selection: Binding(get: { plan.convention }, set: { plan.convention = $0; plan.editedSign = true })) {
                    Text("Negative").tag(CardAmountConvention.signedLedger)
                    Text("Positive").tag(CardAmountConvention.chargesPositive)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 155).accessibilityIdentifier("import-sign")
            }
            if !preview.issues.isEmpty {
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text("Review the source file").font(.role(.bodyStrong))
                    ForEach(Array(preview.issues.prefix(8).enumerated()), id: \.offset) { _, issue in
                        Text(state.overlay.statementDiagnostic(issue)).font(.role(.caption))
                    }
                    if preview.issues.count > 8 { Text("Plus \(preview.issues.count - 8) more issues.").font(.role(.caption)) }
                }.foregroundStyle(Color.attention).textSelection(.enabled)
            }
            if !preview.notices.isEmpty {
                VStack(alignment: .leading, spacing: Space.x1) {
                    Text("Check before importing").font(.role(.bodyStrong))
                    ForEach(Array(preview.notices.prefix(4).enumerated()), id: \.offset) { _, notice in Text(notice).font(.role(.caption)) }
                }.textSelection(.enabled).accessibilityIdentifier("import-notices")
            }
            HStack(spacing: Space.x6) {
                metric("Transactions", String(preview.rows.count))
                metric("Money out", money(preview.charges, currency, cents: true))
                metric("Money in", money(preview.payments, currency, cents: true))
            }.accessibilityIdentifier("import-review-totals")
            DisclosureGroup(isExpanded: $inspected) {
                PostingPreviewTable(rows: preview.rows.map { .init(id: $0.id, date: $0.date, merchant: $0.merchant,
                                                                   amount: $0.amount, category: $0.category, evidence: $0.evidence, overlay: state.overlay) },
                                    currency: currency)
            } label: {
                Text(preview.usedOCR ? "Review recognized transactions" : "Review transactions")
                    .font(.role(.bodyStrong))
            }.accessibilityIdentifier("import-review-rows")
            Divider()
            Caption("Post to account")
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
        if !plan.edited.contains(.kind) { plan.draft.kind = value.detectedAccountKind }
        let kind = existingAccount?.kind ?? plan.draft.kind
        if !plan.edited.contains(.balance) {
            // The reader already signs a card's balance: owed is negative. One in credit keeps its plus, so
            // the field's rule (a plain number on a card is a debt) does not turn it round.
            plan.draft.balance = value.detectedBalance.map { ($0 > 0 && (kind == .credit || kind == .loan) ? "+" : "") + NSDecimalNumber(decimal: $0).stringValue } ?? ""
        }
        if !plan.edited.contains(.currency) {
            if let code = value.detectedCurrency { plan.draft.currency = code }
            else if plan.hadPrintedCurrency { plan.draft.currency = "" }
        }
        plan.hadPrintedCurrency = value.detectedCurrency != nil
        if plan.draft.suffix.isEmpty, let suffix = value.detectedAccountSuffix { plan.draft.suffix = suffix }
        // The new convention starts another read. Fixed-sign columns must never cause a retry loop.
        if state.statementBatch.automatic == nil, !plan.editedSign, !plan.suggestedSignApplied, let kind,
           let better = value.suggestedConvention(for: kind, reading: plan.convention) {
            plan.suggestedSignApplied = true
            plan.convention = better
        }
        if !plan.edited.contains(.date) {
            if let end = value.detectedStatementEnd { plan.draft.asOf = end }
            else if plan.printedEnd != nil { plan.draft.asOf = .now }
        }
        plan.printedEnd = value.detectedStatementEnd
        if !plan.initialSuggestionsApplied {
            plan.initialSuggestionsApplied = true
            inspected = value.usedOCR || value.extractionSource != .native || !value.issues.isEmpty || !value.notices.isEmpty || value.secondReading?.disagrees == true
        }
    }

    @ViewBuilder private func secondReading(_ second: StatementAgreement, preview: CardStatementPreview) -> some View {
        if second.agrees {
            Text("A second reading from the page images found the same \(second.matched) transactions" +
                 (second.comparedBalance ? " and closing balance." : "."))
                .font(.role(.caption)).foregroundStyle(Color.textSecondary).accessibilityIdentifier("import-second-reading")
        } else if let reason = second.unavailable {
            Text("A second reading from the page images was not possible. " + reason)
                .font(.role(.caption)).foregroundStyle(Color.textSecondary).accessibilityIdentifier("import-second-reading")
        } else {
            let count = second.differences.count
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(count == 1 ? "Two readings of this PDF differ on one point" : "Two readings of this PDF differ on \(count) points")
                    .font(.role(.bodyStrong))
                Text(preview.reconcilesPrintedBalances && !second.datesDiffer
                     ? "The rows below come from the PDF's text and reconcile to the printed balances, so the difference is most likely in the image reading. Check these against the statement."
                     : "The rows below come from the PDF's text. Check these against the statement before importing.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                ForEach(Array(second.differences.prefix(8).enumerated()), id: \.offset) { _, difference in
                    Text(describe(difference)).font(.role(.caption))
                }
                if count > 8 { Text("Plus \(count - 8) more.").font(.role(.caption)) }
            }.textSelection(.enabled).accessibilityIdentifier("import-second-reading")
        }
    }

    private func describe(_ difference: StatementAgreement.Difference) -> String {
        func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
        func amount(_ value: Decimal) -> String { signedMoney(value, currency, cents: true) }
        switch difference {
        case .onlyText(let posting):
            return "\(day(posting.date)), \(state.overlay.statementMerchant(posting.merchant)), \(amount(posting.amount)): found in the text only."
        case .onlyTable(let posting):
            return "\(day(posting.date)), \(state.overlay.statementMerchant(posting.merchant)), \(amount(posting.amount)): found in the page image only, and not in the rows below."
        case .amount(let posting, let other):
            return "\(day(posting.date)), \(state.overlay.statementMerchant(posting.merchant)): \(amount(posting.amount)) in the text, \(amount(other)) in the page image."
        case .date(let posting, let other):
            return "\(state.overlay.statementMerchant(posting.merchant)), \(amount(posting.amount)): \(day(posting.date)) in the text, \(day(other)) in the page image."
        case .openingBalance(let text, let table):
            return "Opening balance: \(amount(text)) in the text, \(amount(table)) in the page image."
        case .closingBalance(let text, let table):
            return "Closing balance: \(amount(text)) in the text, \(amount(table)) in the page image."
        case .closingDate(let text, let table):
            return "Closing date: \(day(text)) in the text, \(day(table)) in the page image."
        }
    }

    /// The last four digits recorded for the chosen account.
    private var recordedSuffix: String? { existingAccount.flatMap { state.overlay.accountSuffixes[$0.id] } }

    /// What this statement would add to the chosen account, once every field needed to place its rows is set.
    private func overlap(_ preview: CardStatementPreview) -> ImportOverlap? {
        guard preview.canImport, let target = account,
              let rows = try? preview.snapshot(account: target, closingBalance: target.balance, balanceDate: target.asOf).transactions else { return nil }
        return ImportOverlap.sort(incoming: rows, existing: state.rawSnapshot.transactions.filter { $0.accountID == target.id })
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
        VStack(alignment: .leading, spacing: Space.x1) {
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
                if let id = target?.id, state.overlay.accountSuffixes[id] == nil {
                    let typed = String(plan.draft.suffix.filter(\.isNumber).suffix(4))
                    var printed: String?
                    if case .tabular(let preview) = parsed { printed = preview.detectedAccountSuffix }
                    if let digits = printed ?? (typed.count == 4 ? typed : nil) { state.setAccountSuffix(digits, for: id) }
                }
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

    init(id: String, date: Date, merchant: String, amount: Decimal, category: String, evidence: String, overlay: LedgerOverlay) {
        self.id = id
        self.date = date
        self.merchant = overlay.statementMerchant(merchant)
        self.amount = amount
        self.category = category
        self.evidence = self.merchant == LedgerOverlay.privateLabel ? LedgerOverlay.privateLabel : evidence
    }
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
