import SwiftUI
import FinanceCore
import FinanceIntegrations

struct StatementDraftReview: View {
    @Bindable var state: AppState
    @State private var selected: String?
    @State private var hasChanges = false
    @State private var confirmClose = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            HStack {
                Text("Statements to review").font(.role(.title))
                Spacer()
                Button("Close") {
                    if hasChanges { confirmClose = true } else { state.showingStatementReview = false }
                }.disabled(state.isBusy)
                    .confirmationDialog("Close without saving your row edits?", isPresented: $confirmClose) {
                        Button("Close without saving", role: .destructive) { state.showingStatementReview = false }
                    }
            }
            Text("These imports stay out of balances and reports until you post them.")
                .font(.role(.body)).foregroundStyle(Color.textSecondary)
            if let draft = state.statementDrafts.first(where: { $0.id == selected }) ?? state.statementDrafts.first {
                if state.statementDrafts.count > 1 {
                    Picker("Statement", selection: Binding(get: { draft.id }, set: { selected = $0 })) {
                        ForEach(Array(state.statementDrafts.enumerated()), id: \.element.id) { index, item in
                            Text("\(index + 1). " + title(item)).tag(item.id)
                        }
                    }.disabled(state.isBusy || hasChanges)
                } else {
                    Text(title(draft)).font(.role(.bodyStrong))
                }
                StatementDraftEditor(state: state, source: draft, hasChanges: $hasChanges).id(draft.id)
            }
        }
        .padding(Space.x5).frame(width: 690, height: min(670, (NSScreen.main?.visibleFrame.height ?? 800) - 80))
        .background(Color.canvas).foregroundStyle(Color.text)
        .interactiveDismissDisabled(state.isBusy || hasChanges)
    }

    private func title(_ item: StatementDraft) -> String {
        let account = item.institution ?? item.kind?.title ?? "Statement"
        let suffix = item.suffix.map { " ending in " + $0 } ?? ""
        let end = item.end.map { ", " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
        return account + suffix + end
    }
}

private struct StatementDraftEditor: View {
    @Bindable var state: AppState
    let source: StatementDraft
    @Binding var hasChanges: Bool
    @State private var draft: StatementDraft
    @State private var target: ImportAccountDraft
    @State private var editing: StatementDraft.Entry?
    @State private var removing = false

    init(state: AppState, source: StatementDraft, hasChanges: Binding<Bool>) {
        _hasChanges = hasChanges
        self.state = state
        self.source = source
        _draft = State(initialValue: source)
        var destination = ImportAccountDraft(kind: source.kind)
        destination.currency = source.currency ?? state.currency
        destination.institution = source.institution ?? ""
        destination.suffix = source.suffix ?? ""
        if let end = source.end { destination.asOf = end }
        if let closing = source.closing {
            destination.balance = (closing > 0 ? "+" : "") + NSDecimalNumber(decimal: closing).stringValue
        }
        _target = State(initialValue: destination)
    }

    private var accounts: [FinancialAccount] { state.snapshot.accounts }
    private var account: FinancialAccount? { target.account(in: accounts, manual: false) }
    private var unit: String { draft.currency ?? account?.currency ?? target.currency.uppercased() }
    private var invalidBalances: Bool {
        [draft.opening, draft.closing].compactMap { $0 }.contains { !CurrencyPrecision.isExact($0, currency: unit) }
    }
    private var gap: Decimal? {
        guard let calculated = draft.calculated, let end = draft.closing ?? account?.balance else { return nil }
        return end - calculated
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            let invalidRows = draft.rows.contains { !CurrencyPrecision.isExact($0.amount, currency: unit) }
            if let calculated = draft.calculated, let closing = draft.closing ?? account?.balance {
                HStack {
                    figure("Calculated closing", evidenceMoney(calculated, unit))
                    Spacer()
                    figure("Statement closing", evidenceMoney(closing, unit))
                    Spacer()
                    figure("Still needed", evidenceMoney(closing - calculated, unit, signed: true))
                        .foregroundStyle(closing == calculated ? Color.gain : Color.attention)
                        .accessibilityIdentifier("review-remaining")
                }.padding(Space.x3).background(Color.well, in: RoundedRectangle(cornerRadius: 7))
            } else {
                Text("Check each row and the closing balance against your statement. The file is missing balance information.")
                    .font(.role(.body)).foregroundStyle(Color.attention)
            }
            if invalidBalances || invalidRows {
                Label(invalidBalances ? "A printed balance has invalid precision for \(unit). Check the currency or reimport corrected source data." :
                      "Edit highlighted amounts to match the statement and the precision of \(unit).", systemImage: "exclamationmark.triangle")
                    .font(.role(.body)).foregroundStyle(Color.attention)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.x3) {
                    ImportAccountFields(draft: $target, available: accounts, manual: false,
                        suffixes: state.overlay.accountSuffixes, fixedBalance: draft.closing != nil, fixedDate: draft.end != nil)
                    if let opening = draft.opening {
                        Text("Opening balance \(evidenceMoney(opening, unit))").font(.role(.body))
                    }
                    HStack {
                        Text("\(draft.rows.count) transactions").font(.role(.bodyStrong))
                        Spacer()
                        if draft.rows != source.rows { Button("Reset edits") { draft = source } }
                        Button("Add transaction") {
                            editing = .init(date: draft.end ?? target.asOf, merchant: "", amount: 0, category: "Other")
                        }.accessibilityIdentifier("review-add-row")
                    }
                    LazyVStack(spacing: Space.x1) {
                        ForEach(draft.rows) { row in
                            let merchant = state.overlay.statementMerchant(row.merchant)
                            HStack {
                                Text(row.date.formatted(.dateTime.month(.abbreviated).day())).frame(width: 60, alignment: .leading)
                                Text(merchant).lineLimit(1).help(merchant)
                                Spacer()
                                Text(evidenceMoney(row.amount, unit, signed: true)).monospacedDigit()
                                    .foregroundStyle(CurrencyPrecision.isExact(row.amount, currency: unit) ? Color.text : Color.attention)
                                Button("Edit") { editing = row }.accessibilityIdentifier("review-edit-row")
                                Button { draft.rows.removeAll { $0.id == row.id } } label: {
                                    Image(systemName: "minus.circle")
                                }.accessibilityLabel("Remove transaction").help("Remove a duplicate from this draft")
                            }.font(.role(.body)).padding(.vertical, Space.x1)
                            Divider()
                        }
                    }
                }.padding(.trailing, Space.x1)
            }
            if let error = state.errorMessage { Text(error).font(.role(.caption)).foregroundStyle(Color.attention) }
            HStack {
                Button("Discard draft…", role: .destructive) { removing = true }
                Spacer()
                if draft.rows != source.rows {
                    Button("Save row edits") { Task { await state.saveCorrections(draft) } }
                        .disabled(draft.rows.isEmpty).accessibilityIdentifier("review-save-edits")
                }
                Button("Post to ledger") {
                    guard let account else { return }
                    Task { await state.resolveStatement(draft, account: account) }
                }.buttonStyle(.borderedProminent)
                    .disabled(account == nil || draft.rows.isEmpty || invalidRows || invalidBalances || (gap ?? 0) != 0)
                    .accessibilityIdentifier("review-post")
            }
        }
        .disabled(state.isBusy)
        .confirmationDialog("Discard this draft and its corrections?", isPresented: $removing) {
            Button("Discard draft", role: .destructive) { Task { await state.discardStatement(source) } }
        }
        .sheet(item: $editing) { row in
            StatementRowEditor(row: row, currency: unit, isPrivate: state.overlay.statementMerchant(row.merchant) == LedgerOverlay.privateLabel) { updated in
                if let index = draft.rows.firstIndex(where: { $0.id == updated.id }) { draft.rows[index] = updated }
                else { draft.rows.append(updated) }
            }
        }
        .onChange(of: draft.rows != source.rows, initial: true) { hasChanges = draft.rows != source.rows }
        .onDisappear { state.errorMessage = nil }
    }

    private func figure(_ label: String, _ amount: String) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(label)
            Text(amount).font(.role(.amountStrong)).monospacedDigit()
        }
    }
}

private struct StatementRowEditor: View {
    let row: StatementDraft.Entry
    let currency: String
    let isPrivate: Bool
    let save: (StatementDraft.Entry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var merchant: String
    @State private var date: Date
    @State private var amount: String

    init(row: StatementDraft.Entry, currency: String, isPrivate: Bool, save: @escaping (StatementDraft.Entry) -> Void) {
        self.row = row
        self.currency = currency
        self.isPrivate = isPrivate
        self.save = save
        _merchant = State(initialValue: isPrivate ? "" : row.merchant)
        _date = State(initialValue: row.date)
        _amount = State(initialValue: row.merchant.isEmpty ? "" : NSDecimalNumber(decimal: row.amount).stringValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text("Statement transaction").font(.role(.heading))
            if isPrivate {
                LabeledContent("Description", value: LedgerOverlay.privateLabel)
            } else {
                TextField("Description", text: $merchant).accessibilityIdentifier("review-description")
            }
            DatePicker("Date", selection: $date, in: ...Date(), displayedComponents: .date)
            HStack {
                TextField("Signed amount", text: $amount).accessibilityIdentifier("review-amount")
                Button("Reverse sign") {
                    if let parsed = parsedMoney(amount, currency: currency) {
                        amount = NSDecimalNumber(decimal: -parsed).stringValue
                    }
                }
            }
            Text("Enter money in as positive and money out as negative.").font(.role(.caption))
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply") {
                    guard let value = parsedMoney(amount, currency: currency) else { return }
                    var edited = row
                    edited.date = date
                    if !isPrivate { edited.merchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines) }
                    edited.amount = value
                    if row.merchant != edited.merchant || (row.amount < 0) != (value < 0) {
                        edited.category = MerchantCategorizer.category(merchant: edited.merchant, amount: value)
                    }
                    save(edited)
                    dismiss()
                }.keyboardShortcut(.defaultAction).accessibilityIdentifier("review-apply")
                    .disabled((!isPrivate && merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || parsedMoney(amount, currency: currency) == nil)
            }
        }.padding(Space.x4).frame(width: 390)
    }
}
