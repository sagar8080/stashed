import SwiftUI
import FinanceCore
import FinanceIntelligence

/// One place for what Stashed isn't sure about: merchants with no category, likely transfers,
/// and the rules it follows. Every item says what Stashed thinks and why, and nothing changes
/// until the person decides. Each decision can be undone.
struct ReviewView: View {
    let state: AppState
    @Environment(\.undoManager) private var undoManager
    @State private var selectedID: String?
    @State private var lastAction: ReviewUndo?
    @State private var showAllRows = false
    @State private var pendingCloud: PendingCloudRequest?
    @State private var ruleReport: (revision: UInt64, rows: [AppState.RuleSummary])?

    var body: some View {
        Group {
            if state.reviewIsPrepared { review }
            else { ProgressView("Checking transactions").frame(maxWidth: .infinity).padding(Space.x6) }
        }
        .onChange(of: state.isSample) { lastAction = nil; selectedID = nil; pendingCloud = nil }
        .onChange(of: state.currency) { lastAction = nil; selectedID = nil; pendingCloud = nil }
        .onChange(of: state.ledgerRevision) { pendingCloud = nil }
        .onChange(of: state.overlay.privateMerchants) { lastAction = nil; selectedID = nil; pendingCloud = nil }
        .onChange(of: selectedID) { showAllRows = false }
        .sheet(item: $pendingCloud) { pending in CloudSendSheet(state: state, pending: pending) }
    }

    @ViewBuilder private var review: some View {
        let groups = state.reviewGroups
        let transfers = state.suggestedTransfers.compactMap { pair in state.rows(of: pair).map { PairRows(pair: pair, outflow: $0.outflow, inflow: $0.inflow) } }
        let problems = state.possibleProblems
        let recurring = state.recurringToReview
        VStack(alignment: .leading, spacing: Metrics.sectionGap) {
            if let lastAction { undoBar(lastAction) }
            if groups.isEmpty && transfers.isEmpty && problems.isEmpty && recurring.isEmpty {
                EmptyMessage(symbol: "checkmark.circle", title: "Nothing to review",
                             detail: "You’re caught up. We’ll flag new transactions here when we need your help.")
            }
            if !problems.isEmpty { problemSection(problems) }
            if !groups.isEmpty { uncategorized(groups) }
            if !transfers.isEmpty { transferSection(transfers) }
            if !recurring.isEmpty { recurringSection(recurring) }
            refundSection
            mutedSection
            rulesSection
        }
        .foregroundStyle(.text)
    }

    // MARK: Uncategorized

    private func uncategorized(_ groups: [ReviewGroup]) -> some View {
        let count = groups.reduce(0) { $0 + $1.rows.count }
        let confident = groups.filter { $0.suggestion?.isConfident == true }
        let selected = groups.first { $0.id == selectedID } ?? groups[0]
        return VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Uncategorized",
                          note: "\(AppState.count(count, "transaction")) from \(AppState.count(groups.count, "merchant"))",
                          info: "Suggestions come from how you’ve categorized before, on this Mac.") {
                if !confident.isEmpty {
                    Button("Accept \(confident.count) likely") { perform(state.acceptConfident(confident)) }
                        .help("Put each merchant in its likely category. You can undo this.")
                        .accessibilityIdentifier("review-accept-likely")
                }
            }
            modelPrompt
            HStack(alignment: .top, spacing: Space.x6) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        Button { selectedID = group.id } label: { groupRow(group, isSelected: group.id == selected.id) }
                            .buttonStyle(.row)
                            .accessibilityAddTraits(group.id == selected.id ? .isSelected : [])
                            .accessibilityIdentifier("review-group-" + group.merchant)
                        Rule()
                    }
                }
                .frame(minWidth: 240, idealWidth: 320, maxWidth: 380)
                Panel { groupDetail(selected) }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func groupRow(_ group: ReviewGroup, isSelected: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(group.merchant).font(.role(.bodyStrong)).lineLimit(1)
                Text(group.suggestion.map { ($0.isConfident ? "Likely " : "Maybe ") + $0.category } ?? "No suggestion")
                    .font(.role(.caption)).foregroundStyle(group.suggestion == nil ? .textTertiary : .textSecondary)
            }
            Spacer(minLength: Space.x2)
            VStack(alignment: .trailing, spacing: Space.x1) {
                Text(signedMoney(group.total, group.currency, cents: true)).font(.role(.amount)).foregroundStyle(Color.amount(group.total))
                Text(AppState.count(group.rows.count, "transaction")).font(.role(.caption)).foregroundStyle(.textSecondary)
            }
        }
        .padding(.horizontal, Space.x3).padding(.vertical, Space.x2)
        .background(isSelected ? Color.accentWash : .clear, in: RoundedRectangle(cornerRadius: Radius.inner))
        .contentShape(Rectangle())
    }

    private func groupDetail(_ group: ReviewGroup) -> some View {
        let categories = state.visibleCategoryNames.filter {
            !SpendingCategory.isTransfer($0) && !LocalSpendingCategory.needsDetail($0)
        }
        let rows = showAllRows ? group.rows : Array(group.rows.prefix(6))
        return VStack(alignment: .leading, spacing: Space.x4) {
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(group.merchant).font(.role(.heading)).accessibilityIdentifier("review-merchant")
                Text("\(AppState.count(group.rows.count, "transaction")), \(money(abs(group.total), group.currency, cents: true)) in all")
                    .font(.role(.caption)).foregroundStyle(.textSecondary)
            }
            if let guess = group.suggestion {
                VStack(alignment: .leading, spacing: Space.x2) {
                    Caption(guess.isConfident ? "Stashed suggests" : "Stashed’s best guess")
                    CategoryLabel(category: guess.category).font(.role(.bodyStrong))
                    Text(guess.reason).font(.role(.body)).foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(provenance(guess)).font(.role(.caption)).foregroundStyle(.textTertiary)
                }.accessibilityElement(children: .combine)
            } else {
                Text("Stashed hasn’t seen this merchant before. Choose a category and it will remember.")
                    .font(.role(.body)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Space.x2) {
                if let guess = group.suggestion {
                    Button("Put in \(guess.category)") { perform(state.categorize(group, as: guess.category)) }
                        .buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("review-accept")
                }
                Menu(group.suggestion == nil ? "Choose category" : "Another category") {
                    if group.guesses.count > 1 {
                        Section("Also possible") {
                            ForEach(group.guesses.dropFirst(), id: \.category) { guess in
                                Button(guess.category) { perform(state.categorize(group, as: guess.category)) }
                            }
                        }
                    }
                    ForEach(categories, id: \.self) { name in
                        Button(name) { perform(state.categorize(group, as: name)) }
                    }
                }.fixedSize().accessibilityIdentifier("review-choose")
                Button("Leave uncategorized") { perform(state.dismiss(group)) }
                    .accessibilityIdentifier("review-dismiss")
            }
            if state.reviewEngine?.isCloud == true, state.intelligence.neverSend[group.merchantKey] == nil {
                Button("Never send \(group.merchant) to the cloud") { state.neverSend(group) }
                    .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(.accent)
            }
            Rule()
            Caption("Transactions")
            VStack(spacing: 0) {
                ForEach(rows, id: \.ledgerKey) { row in
                    evidenceRow(row, currency: group.currency)
                }
            }
            if group.rows.count > rows.count || showAllRows, group.rows.count > 6 {
                Button(showAllRows ? "Show fewer" : "Show all \(group.rows.count)") { showAllRows.toggle() }
                    .buttonStyle(.pressable).foregroundStyle(.accent)
            }
        }
    }

    private func evidenceRow(_ row: LedgerTransaction, currency: String) -> some View {
        Button { state.openLedger(transaction: row) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                Text(row.date.formatted(.dateTime.month(.abbreviated).day().year())).font(.role(.caption))
                    .foregroundStyle(.textSecondary).monospacedDigit().frame(width: 88, alignment: .leading)
                VStack(alignment: .leading, spacing: Space.half) {
                    Text(row.displayName).font(.role(.body)).lineLimit(1)
                    Text(accountName(row.accountID)).font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
                }
                Spacer(minLength: Space.x2)
                Text(signedMoney(row.amount, currency, cents: true)).font(.role(.amount)).foregroundStyle(Color.amount(row.amount))
                RowDisclosure()
            }
            .padding(.vertical, Space.x2).contentShape(Rectangle())
        }
        .buttonStyle(.row).help("Open in Transactions")
    }

    /// Offers the engine for this Mac for merchants history can't place, and says where the request goes.
    @ViewBuilder private var modelPrompt: some View {
        if let suggesting = state.suggesting {
            HStack(spacing: Space.x2) {
                ProgressView().controlSize(.small)
                Text("Asking \(suggesting.engine.name) about \(AppState.count(suggesting.count, "merchant"))…")
                    .font(.role(.body)).foregroundStyle(.textSecondary)
            }.accessibilityElement(children: .combine).accessibilityIdentifier("review-suggesting")
        } else if let engine = state.reviewEngine, !state.groupsForModel.isEmpty {
            let pending = state.groupsForModel
            HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                Button(engine.isCloud ? "Ask \(engine.name)…" : "Ask \(engine.name)") {
                    // A cloud request is shown in full before it leaves; the Mac's own model is asked straight away.
                    if engine.isCloud { pendingCloud = state.prepareSuggestions(for: pending) }
                    else { Task { await state.suggestCategories(for: pending) } }
                }
                .accessibilityIdentifier("review-ask-model")
                Text("\(AppState.count(pending.count, "merchant")) your history can’t place. " +
                     (engine.isCloud ? "Only cleaned merchant names and amount bands are sent." : "Nothing leaves this Mac."))
                    .font(.role(.caption)).foregroundStyle(.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func provenance(_ guess: PersonalCategorizer.Guess) -> String {
        switch guess.basis {
        case .model(let engine): engine.isCloud ? "A suggestion from \(engine.name). Check it before you accept." :
            "A suggestion from \(engine.name), on this Mac. Check it before you accept."
        case .sameMerchant, .similarMerchants: "Based on your past transactions."
        }
    }

    // MARK: Possible problems

    private func problemSection(_ problems: [PossibleProblem]) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Possible problems",
                          info: "Found by rules on this Mac in the last 60 days. Each may be fine; the transactions show why it’s here.")
            LazyVStack(spacing: 0) {
                ForEach(problems) { problem in
                    VStack(alignment: .leading, spacing: Space.x2) {
                        AttentionRow(problem.label.text, title: problem.subject, brief: problem.brief, info: problem.detail,
                                     urgent: problem.label.urgent, category: problem.evidence.first?.category) {
                            AlertChoices(mute: problem.mute.name) { perform(state.setAside(problem)) }
                                snooze: { perform(state.snooze(problem, days: $0)) }
                                silence: { perform(state.mute(problem)) }
                        }
                        VStack(spacing: 0) {
                            ForEach(problem.evidence.prefix(5).map { (AppState.rowKey($0), $0) }, id: \.0) { _, row in
                                evidenceRow(row, currency: currency(of: row))
                            }
                        }
                        if problem.evidence.count > 5 {
                            Text("And \(AppState.count(problem.evidence.count - 5, "more transaction")).")
                                .font(.role(.caption)).foregroundStyle(.textSecondary)
                        }
                    }
                    .padding(.bottom, Space.x3)
                    Rule()
                }
            }
        }
    }

    // MARK: Refunds

    /// Refunds still to come. A late one is also listed with the possible problems.
    @ViewBuilder private var refundSection: some View {
        let statuses = state.refundStatuses
        if !statuses.isEmpty {
            VStack(alignment: .leading, spacing: Space.x4) {
                SectionHeader("Refunds you’re tracking", info: "Stashed looks for a credit from the same merchant on the same account.")
                ForEach(statuses) { status in
                    HStack(spacing: Space.x4) {
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Text(status.purchase?.merchant ?? "Unknown purchase").font(.role(.bodyStrong)).lineLimit(1)
                            RefundLine(status: status, currency: status.purchase.map(currency(of:)) ?? state.currency)
                        }
                        Spacer(minLength: Space.x2)
                        if let purchase = status.purchase { Button("Open") { state.openLedger(transaction: purchase) } }
                        Button(status.state == .received ? "Done" : "Stop tracking") { state.forgetRefund(status.id) }
                    }
                    Rule()
                }
            }.accessibilityElement(children: .contain).accessibilityIdentifier("review-refunds")
        }
    }

    // MARK: Alerts turned off

    @ViewBuilder private var mutedSection: some View {
        let muted = state.reviewDecisions.muted.sorted { $0.value < $1.value }
        if !muted.isEmpty {
            VStack(alignment: .leading, spacing: Space.x3) {
                SectionHeader("Alerts you turned off")
                ForEach(muted, id: \.key) { key, name in
                    HStack {
                        Text(name.prefix(1).uppercased() + name.dropFirst())
                        Spacer(minLength: Space.x2)
                        Button("Turn back on") { state.unmute(key) }.controlSize(.small)
                    }
                    Rule()
                }
            }.accessibilityElement(children: .contain).accessibilityIdentifier("review-muted")
        }
    }

    // MARK: Recurring charges

    private func recurringSection(_ payments: [RecurringPayment]) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("New recurring charges",
                          info: "Schedules Stashed found in your history. They count in Recurring, reminders and the payday forecast unless you set them aside.") {
                if payments.count > 1 {
                    Button("Confirm all \(payments.count)") { perform(state.confirm(payments)) }
                        .accessibilityIdentifier("review-confirm-recurring")
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(payments) { payment in
                    AttentionRow("Recurring", title: payment.merchantName,
                                 brief: "\(payment.frequency.rawValue.capitalized), next on \(day(payment.nextDate)), \(accountName(payment.accountID))",
                                 amount: money(payment.amount, payment.currency, cents: true), category: payment.category) {
                        Button("Confirm") { perform(state.confirm([payment])) }
                        Button("Not recurring") { perform(state.setAside(payment)) }
                            .accessibilityIdentifier("review-not-recurring")
                    }
                    Rule()
                }
            }
        }
    }

    // MARK: Transfers

    private struct PairRows: Identifiable {
        let pair: TransferPair
        let outflow: LedgerTransaction
        let inflow: LedgerTransaction
        var id: String { AppState.rowKey(outflow) + "|" + AppState.rowKey(inflow) }
    }

    private func transferSection(_ transfers: [PairRows]) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Possible transfers",
                          info: "Money that left one of your accounts and arrived in another. A linked transfer counts as neither spending nor income.")
            LazyVStack(spacing: 0) {
                ForEach(transfers) { item in
                    HStack(alignment: .center, spacing: Space.x4) {
                        VStack(alignment: .leading, spacing: Space.x1) {
                            Text("\(accountName(item.outflow.accountID)) to \(accountName(item.inflow.accountID))")
                                .font(.role(.bodyStrong)).lineLimit(1)
                            Text("Left on \(day(item.outflow.date)) as “\(item.outflow.merchant)”, arrived on \(day(item.inflow.date)) as “\(item.inflow.merchant)”")
                                .font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(2)
                        }
                        Spacer(minLength: Space.x2)
                        Text(money(abs(item.outflow.amount), currency(of: item.outflow), cents: true)).font(.role(.amount))
                        Button("Link") { perform(state.link(item.pair)) }.accessibilityIdentifier("review-link-transfer")
                        Button("Not a transfer") { perform(state.separate(item.pair)) }.accessibilityIdentifier("review-reject-transfer")
                    }
                    .padding(.vertical, Space.x3)
                    Rule()
                }
            }
        }
    }

    // MARK: Rules

    private var rulesSection: some View {
        let rules = state.overlay.rules, revision = state.ledgerRevision
        return VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Rules", info: rules.isEmpty
                          ? "When you change a transaction’s category, Stashed offers to remember it as a rule for that merchant."
                          : "Applied in order; the first that matches decides. A category you set on one transaction always wins.")
            if !rules.isEmpty, let ruleReport, ruleReport.revision == revision {
                LazyVStack(spacing: 0) {
                    ForEach(ruleReport.rows) { row in
                        let rule = row.rule, pattern = row.pattern
                        HStack(alignment: .center, spacing: Space.x4) {
                            VStack(alignment: .leading, spacing: Space.x1) {
                                Text("“\(pattern)”").font(.role(.bodyStrong)).lineLimit(1)
                                Text(conditions(rule)).font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
                            }
                            Spacer(minLength: Space.x2)
                            CategoryLabel(category: rule.category).font(.role(.body)).frame(minWidth: 140, alignment: .leading)
                            Text(matches(row.matches))
                                .font(.role(.caption)).foregroundStyle(.textSecondary).monospacedDigit()
                                .frame(minWidth: 72, alignment: .trailing)
                            Button { perform(state.removeRule(rule)) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).frame(minWidth: Metrics.minimumTarget, minHeight: Metrics.minimumTarget)
                                .help("Remove rule").accessibilityLabel("Remove the rule for \(pattern)")
                        }
                        .padding(.vertical, Space.x2)
                        Rule()
                    }
                }
            } else if !rules.isEmpty {
                ProgressView("Checking rules").controlSize(.small)
            }
        }
        .task(id: revision) {
            guard !rules.isEmpty, ruleReport?.revision != revision, state.ledgerRevision == revision else { return }
            let raw = state.rawSnapshot, overlay = state.overlay
            guard let summaries = try? await AppState.background({
                try AppState.ruleSummaries(overlay: overlay, source: raw)
            }), !Task.isCancelled, state.isReady, !state.isLocked, state.ledgerRevision == revision else { return }
            ruleReport = (revision, summaries)
        }
    }

    private func conditions(_ rule: CategoryRule) -> String {
        var parts: [String] = []
        switch rule.match {
        case .contains: parts.append("Name contains it")
        case .startsWith: parts.append("Name starts with it")
        case .exactly: parts.append("Name is exactly it")
        }
        switch rule.direction {
        case .outflow?: parts.append("money out")
        case .inflow?: parts.append("money in")
        case nil: break
        }
        if let id = rule.accountID { parts.append("in " + accountName(id)) }
        if let minimum = rule.minimum { parts.append("at least " + money(minimum, state.currency, cents: true)) }
        if let maximum = rule.maximum { parts.append("at most " + money(maximum, state.currency, cents: true)) }
        return parts.joined(separator: ", ")
    }

    // MARK: Undo

    private func undoBar(_ action: ReviewUndo) -> some View {
        HStack(spacing: Space.x3) {
            Image(systemName: "checkmark.circle").foregroundStyle(.positive).accessibilityHidden(true)
            Text(action.summary).font(.role(.body)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.x2)
            Button("Undo") {
                undoManager?.removeAllActions(withTarget: state)
                state.undo(action)
                lastAction = nil
            }.accessibilityIdentifier("review-undo")
            Button { lastAction = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).frame(minWidth: Metrics.minimumTarget, minHeight: Metrics.minimumTarget)
                .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, Space.x4).padding(.vertical, Space.x2)
        .background(.well, in: RoundedRectangle(cornerRadius: Radius.element))
    }

    private func perform(_ action: ReviewUndo?) {
        guard let action else { return }
        lastAction = action
        // Edit › Undo and ⌘Z reverse the last decision too.
        undoManager?.removeAllActions(withTarget: state)
        undoManager?.registerUndo(withTarget: state) { state in
            MainActor.assumeIsolated { state.undo(action) }
        }
        undoManager?.setActionName("Review")
    }

    // MARK: Helpers

    private func accountName(_ id: String) -> String {
        state.snapshot.accounts.first { $0.id == id }?.name ?? "Account"
    }

    private func currency(of row: LedgerTransaction) -> String {
        state.snapshot.accounts.first { $0.id == row.accountID }?.currency.uppercased() ?? state.currency
    }

    private func matches(_ count: Int) -> String { count == 1 ? "1 match" : "\(count.formatted()) matches" }

    private func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
}
