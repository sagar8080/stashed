import FinanceCore
import FinanceIntelligence
import SwiftUI

/// Everything about one entry, in one order: what it is, its category, your notes, its name,
/// the transfer or refund it belongs to, its receipt, and what can be changed about the entry itself.
struct TransactionInspector: View {
    let state: AppState
    let row: LedgerRow
    let dismiss: () -> Void
    @State private var custom = ""
    /// A rule Stashed offers after a category change, so the merchant's other transactions follow.
    @State private var offer: RuleOffer?
    @State private var confirmingReveal = false
    @State private var note = ""
    @State private var name = ""
    @State private var renaming = false
    /// A transfer match the person just undid, kept so they can take it back.
    @State private var ended: TransferPair?
    @State private var refunding = false
    @State private var refundAmount = ""
    @State private var refundDays = 14
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var splitting = false
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let entry = row.transaction
        let masked = state.isPrivateMerchant(entry)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x4) {
                header(entry, masked: masked)
                Rule()
                facts(entry)
                Rule()
                category(entry, masked: masked)
                split(entry)
                Rule()
                TagEditor(state: state, row: entry)
                if !masked {
                    Rule()
                    notes(entry)
                }
                if entry.transferPeer != nil || ended != nil { transfer(entry) }
                if entry.amount < 0, entry.splitParentID == nil, !entry.isPending, !entry.isMovement { refund(entry) }
                if let receipt = state.receipt(for: entry) { receiptLines(receipt) }
                if state.isHandEntered(entry), entry.splitParentID == nil { handEntered(entry) }
                Rule()
                privacy(entry, masked: masked)
            }.padding(Space.x6)
        }
        .background(Color.canvas).foregroundStyle(Color.text)
        .onChange(of: row.id, initial: true) { reset() }
        .sheet(isPresented: $editing) { HandEntryEditor(state: state, row: entry) }
    }

    private func reset() {
        custom = ""; offer = nil; ended = nil; renaming = false; refunding = false; refundDays = 14; splitting = false
        note = row.transaction.note ?? ""
        name = row.transaction.displayName
        refundAmount = NSDecimalNumber(decimal: abs(row.transaction.amount)).stringValue
    }

    // MARK: What it is

    private func header(_ entry: LedgerTransaction, masked: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack {
                Caption("Transaction detail")
                Spacer()
                Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.pressable)
                    .accessibilityLabel("Close transaction").accessibilityIdentifier("transaction-close")
            }
            if renaming {
                HStack {
                    TextField("Merchant name", text: $name).accessibilityLabel("Merchant name").onSubmit { rename(entry) }.accessibilityIdentifier("transaction-name")
                    Button("Save") { rename(entry) }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") { renaming = false; name = entry.displayName }
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.displayName).font(.role(.heading)).textSelection(.enabled).accessibilityIdentifier("transaction-merchant")
                    Spacer(minLength: Space.x2)
                    if !masked {
                        Button("Rename") { name = entry.displayName; renaming = true }.buttonStyle(.pressable)
                            .font(.role(.caption)).foregroundStyle(Color.accent).accessibilityIdentifier("transaction-rename")
                    }
                }
            }
            Text(money(entry.amount, state.currency, cents: true)).font(.role(.figure)).monospacedDigit()
                .accessibilityIdentifier("transaction-amount")
            if !masked { explanation(entry) }
        }
    }

    private func rename(_ entry: LedgerTransaction) {
        if state.renameMerchant(name, for: entry) { renaming = false }
    }

    /// Who the charge is probably from, when Stashed's tables or a model can say.
    @ViewBuilder private func explanation(_ entry: LedgerTransaction) -> some View {
        if let found = state.explanation(for: entry) {
            let kind = found.kind == .unknown ? nil : "Probably " + found.name + ", " + found.kind.rawValue.lowercased()
            let parts = [kind, found.via].compactMap { $0 }
            if !parts.isEmpty { Caption(parts.joined(separator: ". ") + ".") }
        }
        // A cloud engine needs its own approval, so only the model on this Mac is offered here.
        if entry.amount < 0, !entry.isMovement, let engine = state.chargeExplainer, !engine.engine.isCloud,
           state.prepareExplanations(for: [entry])?.prepared.request.items.isEmpty == false {
            if state.suggesting != nil { ProgressView().controlSize(.small) }
            else {
                Button("What is this charge?") { Task { await state.explainCharges([entry]) } }
                    .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                    .help("Asks \(engine.engine.name). Nothing leaves this Mac.")
                    .accessibilityIdentifier("transaction-explain")
            }
        }
    }

    @ViewBuilder private func facts(_ entry: LedgerTransaction) -> some View {
        LabeledContent("Date", value: entry.date.formatted(date: .abbreviated, time: .omitted))
        LabeledContent("Account", value: state.snapshot.accounts.first { $0.id == entry.accountID }.map(state.label(for:)) ?? row.accountName)
        LabeledContent("Status", value: entry.isPending ? "Pending" : "Posted")
        if let original = state.importedMerchant(of: entry), original != entry.displayName {
            LabeledContent("Text from your bank") { Text(original).textSelection(.enabled) }
                .accessibilityIdentifier("transaction-original")
            if state.edit(for: entry).merchant != nil {
                Button("Use the bank’s name") { state.renameMerchant(nil, for: entry) }
                    .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
            }
        }
        if let kind = entry.economicKind {
            if entry.transferPeer == nil {
                Menu {
                    Button("Use statement evidence") { state.setPurpose(nil, for: entry) }
                    Divider()
                    ForEach(EconomicKind.allCases, id: \.self) { option in
                        Button(option.title) { state.setPurpose(option, for: entry) }
                    }
                } label: { LabeledContent("Purpose", value: kind.title) }
                .accessibilityIdentifier("transaction-purpose")
            }
            if let event = state.journal?.event(for: entry) { Caption(event.explanation) }
        }
    }

    // MARK: Category

    @ViewBuilder private func category(_ entry: LedgerTransaction, masked: Bool) -> some View {
        let categories = Set(state.visibleCategoryNames + ["Transfer", entry.category])
        Picker("Category", selection: Binding(get: { entry.category }, set: { change(entry, to: $0) })) {
            ForEach(CategoryCatalog.arranged(Array(categories), placements: state.overlay.categoryGroups)) { group in
                Section(group.name) { ForEach(group.categories, id: \.self) { Text($0).tag($0) } }
            }
        }.accessibilityIdentifier("transaction-category")
        if let local = state.localCategory(for: entry) {
            Text("Estimated by \(local.engine). Choose a category above to correct it.")
                .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                .accessibilityIdentifier("transaction-local-category")
        }
        if let offer, !masked { ruleOffer(offer) }
        HStack {
            TextField("Custom category", text: $custom).accessibilityLabel("Custom category").onSubmit(saveCustom).accessibilityIdentifier("transaction-custom-category")
            Button("Apply", action: saveCustom).disabled(custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("transaction-apply-category")
        }
        HStack(spacing: Space.x4) {
            Button("Manage categories") { state.destination = .categories }
                .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent).accessibilityIdentifier("transaction-manage-categories")
            if entry.splitParentID == nil, state.edit(for: entry).category != nil {
                Button("Restore imported category") { state.setCategory(nil, for: entry) }
                    .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent).accessibilityIdentifier("transaction-restore-category")
            }
        }
    }

    private func saveCustom() {
        let value = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        change(row.transaction, to: value)
        custom = ""
    }

    private func change(_ entry: LedgerTransaction, to category: String) {
        guard state.setCategory(category, for: entry) else { return }
        offer = state.ruleOffer(for: entry, category: category)
    }

    private func ruleOffer(_ offer: RuleOffer) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: Space.x2) {
                Text("Always put \(offer.merchant) in \(offer.rule.category)?").font(.role(.bodyStrong))
                    .fixedSize(horizontal: false, vertical: true)
                Text(offer.changes == 0 ? "Later imports from \(offer.merchant) will follow."
                     : "\(AppState.count(offer.changes, "other transaction")) change too, and later imports follow.")
                    .font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Space.x2) {
                    Button("Create rule") {
                        state.acceptRuleOffer(offer)
                        self.offer = nil
                    }.buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("transaction-create-rule")
                    Button("Not now") { self.offer = nil }.accessibilityIdentifier("transaction-skip-rule")
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("transaction-rule-offer")
    }

    // MARK: Split

    /// A matched transfer is one movement of money, so it has no parts to give a category.
    @ViewBuilder private func split(_ entry: LedgerTransaction) -> some View {
        let isSplit = state.overlay.splits[entry.ledgerKey] != nil
        if splitting {
            SplitEditor(state: state, row: entry, currency: state.currency) { splitting = false } save: { lines in
                splitting = false
                // The entry that was open is now several, so this one closes.
                if state.decided(state.split(entry, into: lines), "Split Transaction", undoManager) { dismiss() }
            }
        } else if isSplit || entry.splitParentID == nil && entry.transferPeer == nil && !entry.isPending {
            HStack(spacing: Space.x4) {
                Button(isSplit ? "Change the split" : "Split between categories") { splitting = true }.accessibilityIdentifier("transaction-split")
                if isSplit {
                    Button("Make whole") { if state.decided(state.split(entry, into: nil), "Remove Split", undoManager) { dismiss() } }
                        .accessibilityIdentifier("transaction-unsplit")
                }
            }.buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
        }
    }

    // MARK: Notes

    @ViewBuilder private func notes(_ entry: LedgerTransaction) -> some View {
        let changed = note.trimmingCharacters(in: .whitespacesAndNewlines) != (entry.note ?? "")
        TextField("Add a note", text: $note, axis: .vertical).accessibilityLabel("Add a note").lineLimit(1...4).accessibilityIdentifier("transaction-note")
        if changed {
            Button("Save note") { state.setNote(note, for: entry) }.accessibilityIdentifier("transaction-save-note")
        }
    }

    // MARK: Transfer

    @ViewBuilder private func transfer(_ entry: LedgerTransaction) -> some View {
        Rule()
        if let peer = entry.transferPeer {
            LabeledContent("Matched with", value: state.snapshot.accounts.first { $0.id == peer.accountID }.map(state.label(for:)) ?? "Another account")
            Button("These don’t match") {
                let key = entry.ledgerKey
                let pair = entry.amount < 0 ? TransferPair(outflow: key, inflow: peer) : TransferPair(outflow: peer, inflow: key)
                if state.endTransfer(for: entry) { ended = pair }
            }.help("Stops counting these two entries as one transfer").accessibilityIdentifier("transaction-end-transfer")
        } else if let ended {
            HStack {
                Caption("No longer matched as a transfer.")
                Spacer()
                Button("Undo") { if state.confirmTransfer(ended) { self.ended = nil } }.accessibilityIdentifier("transaction-relink")
            }
        }
    }

    // MARK: Refund

    @ViewBuilder private func refund(_ entry: LedgerTransaction) -> some View {
        let status = state.refundStatuses.first { $0.expected.purchase == entry.ledgerKey }
        Rule()
        if let status {
            RefundLine(status: status, currency: state.currency)
            Button("Stop tracking this refund") { state.forgetRefund(status.id) }.accessibilityIdentifier("transaction-forget-refund")
        } else if refunding {
            let amount = parsedMoney(refundAmount, currency: state.currency)
            let valid = amount.map { $0 > 0 && $0 <= -entry.amount } ?? false
            TextField("Refund amount (\(state.currency))", text: $refundAmount).accessibilityLabel("Refund amount (\(state.currency))").accessibilityIdentifier("transaction-refund-amount")
            Stepper("Remind me after \(refundDays) days", value: $refundDays, in: 1...365)
            if !valid { Caption("Enter an amount up to " + money(-entry.amount, state.currency, cents: true) + ".") }
            HStack {
                Button("Track refund") {
                    if state.expectRefund(for: entry, amount: amount, days: refundDays) { refunding = false }
                }.disabled(!valid).accessibilityIdentifier("transaction-track-refund")
                Button("Cancel") { refunding = false }
            }
        } else {
            Button("I expect a refund") { refunding = true }.accessibilityIdentifier("transaction-expect-refund")
        }
    }

    private func receiptLines(_ receipt: Receipt) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Rule()
            DisclosureGroup("Receipt" + (receipt.total.map { ", " + money($0, state.currency, cents: true) } ?? "")) {
                let items = receipt.items ?? []
                if items.isEmpty { Caption("No item lines were read.") }
                ForEach(items.indices, id: \.self) { index in
                    LabeledContent(items[index].name, value: money(items[index].amount, state.currency, cents: true))
                }
                Button("Remove receipt") { state.removeReceipt(from: row.transaction) }
            }
        }
    }

    // MARK: The entry itself

    private func handEntered(_ entry: LedgerTransaction) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            Rule()
            Caption("You entered this yourself.")
            HStack {
                Button("Edit entry…") { editing = true }.accessibilityIdentifier("transaction-edit")
                Button("Delete entry…", role: .destructive) { confirmingDelete = true }.accessibilityIdentifier("transaction-delete")
            }
        }
        .confirmationDialog("Delete this entry?", isPresented: $confirmingDelete) {
            Button("Delete entry", role: .destructive) {
                Task { if await state.deleteTransaction(entry) { dismiss() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This removes the entry and its notes for good.") }
    }

    @ViewBuilder private func privacy(_ entry: LedgerTransaction, masked: Bool) -> some View {
        Toggle("Private merchant", isOn: Binding(get: { masked }, set: { enabled in
            offer = nil
            if enabled { state.setPrivateMerchant(true, for: entry) }
            else { confirmingReveal = true }
        })).disabled(state.isBusy)
            .accessibilityIdentifier("transaction-private-merchant")
            .confirmationDialog("Show the original merchant name again?", isPresented: $confirmingReveal) {
                Button("Show name") { state.setPrivateMerchant(false, for: entry) }
                Button("Cancel", role: .cancel) {}
            }
        Text("Show matching past and future charges as “\(LedgerOverlay.privateLabel)” and hide their notes. Categories and totals stay the same.")
            .font(.role(.caption)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Where an expected refund stands, in words.
struct RefundLine: View {
    let status: RefundStatus
    let currency: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Text(title).font(.role(.bodyStrong))
            if status.received > 0, status.outstanding > 0 {
                Caption(money(status.received, currency, cents: true) + " received, " + money(status.outstanding, currency, cents: true) + " still to come")
            }
        }.accessibilityElement(children: .combine)
    }

    private var title: String {
        let amount = money(status.amount, currency, cents: true)
        return switch status.state {
        case .received: "Refund of " + amount + " received"
        case .waiting(let days): "Waiting for " + amount + ", " + (days == 0 ? "due today" : AppState.count(days, "day") + " left")
        case .overdue(let days): "Refund of " + amount + " is " + AppState.count(days, "day") + " late"
        case .purchaseMissing: "The purchase is no longer in your records"
        }
    }
}

/// Corrects an entry the person typed in. Imported entries keep what the bank reported.
private struct HandEntryEditor: View {
    let state: AppState
    let row: LedgerTransaction
    @Environment(\.dismiss) private var dismiss
    @State private var merchant = ""
    @State private var amount = ""
    @State private var incoming = false
    @State private var date = Date()
    @State private var saving = false

    private var parsed: Decimal? { parsedMoney(amount, currency: state.currency).flatMap { $0 > 0 ? $0 : nil } }

    var body: some View {
        let name = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: Space.x4) {
            Text("Edit entry").font(.role(.title))
            Form {
                TextField("Merchant", text: $merchant).accessibilityLabel("Merchant").accessibilityIdentifier("entry-merchant")
                LabeledContent("Direction") {
                    Choice("Direction", selection: $incoming, [.init("Money out", false), .init("Money in", true)])
                }
                TextField("Amount (\(state.currency))", text: $amount).accessibilityLabel("Amount (\(state.currency))").accessibilityIdentifier("entry-amount")
                DatePicker("Date", selection: $date, in: ...state.throughToday, displayedComponents: .date)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save(name) }.buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(name.isEmpty || parsed == nil || saving)
                    .accessibilityIdentifier("entry-save")
            }
        }.padding(Space.x6).frame(width: 400)
            .onAppear {
                merchant = row.merchant
                amount = NSDecimalNumber(decimal: abs(row.amount)).stringValue
                incoming = row.amount > 0
                date = row.date
            }
    }

    private func save(_ name: String) {
        guard let parsed else { return }
        saving = true
        Task {
            if await state.correctEntry(row, merchant: name, amount: incoming ? parsed : -parsed, date: date) { dismiss() }
            saving = false
        }
    }
}
