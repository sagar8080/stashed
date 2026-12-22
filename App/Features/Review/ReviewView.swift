import SwiftUI
import FinanceCore
import FinanceIntelligence

/// One place for what Stashed isn't sure about, one decision at a time or as a list, and the rules it
/// follows. Every item says what Stashed thinks and why, and nothing changes until the person decides.
/// Each decision can be undone.
struct ReviewView: View {
    let state: AppState
    @Environment(\.undoManager) private var undoManager
    @State private var selectedID: String?
    @AppStorage("reviewAsList") private var asList = false
    /// The queue as last prepared. Checking the ledger again after a decision must not take the next card away.
    @State private var held: Held?
    /// Decided since the queue was prepared, so they leave at once.
    @State private var decided: Set<String> = []
    /// Decided while this screen has been open, newest last.
    @State private var finished: [String] = []
    @State private var currentID: String?
    @State private var pendingCloud: PendingCloudRequest?
    @State private var ruleReport: (revision: UInt64, rows: [AppState.RuleSummary])?

    private struct Held {
        let items: [ReviewItem]
        let forModel: [ReviewGroup]
        let scope: Scope
    }
    /// What a held queue belongs to. A name made private, or another workspace, must not outlive the change.
    private struct Scope: Equatable { let session: UInt64; let isSample: Bool; let hidden: Set<String> }
    private var scope: Scope { Scope(session: state.session, isSample: state.isSample, hidden: state.overlay.privateMerchants) }

    var body: some View {
        let fresh = state.reviewIsPrepared ? Held(items: state.reviewQueue, forModel: state.groupsForModel, scope: scope) : nil
        let queue = fresh ?? held.flatMap { $0.scope == scope ? Held(items: $0.items.filter { !decided.contains($0.id) }, forModel: $0.forModel, scope: $0.scope) : nil }
        Group {
            if let queue { review(queue) }
            else { ProgressView("Checking transactions").frame(maxWidth: .infinity).padding(Space.x6) }
        }
        .onChange(of: fresh?.items.map(\.id), initial: true) { before, now in
            guard let fresh, let now else { return }
            // An undone decision comes back on top.
            if let last = finished.last, now.contains(last), before?.contains(last) != true { currentID = last }
            finished.removeAll(where: now.contains)
            held = fresh
            decided = []
        }
        .onChange(of: scope) { held = nil; decided = []; finished = []; currentID = nil; selectedID = nil; pendingCloud = nil }
        .onChange(of: state.ledgerRevision) { pendingCloud = nil }
        .sheet(item: $pendingCloud) { pending in CloudSendSheet(state: state, pending: pending) }
    }

    @ViewBuilder private func review(_ queue: Held) -> some View {
        let items = queue.items
        VStack(alignment: .leading, spacing: Space.x5) {
            if items.isEmpty { empty.reportSurface() }
            else {
                header(items, forModel: queue.forModel)
                if asList { list(items).reportSurface() }
                else { ReviewDeck(state: state, items: items, currentID: $currentID, decide: decide) }
            }
            VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                refundSection
                mutedSection
                rulesSection
            }.reportSurface()
        }
        .foregroundStyle(.text)
    }

    private func header(_ items: [ReviewItem], forModel: [ReviewGroup]) -> some View {
        let confident = items.compactMap { if case .group(let group) = $0, group.suggestion?.isConfident == true { group } else { nil } }
        return VStack(alignment: .leading, spacing: Space.x3) {
            HStack(spacing: Space.x3) {
                Text("\(items.count.formatted()) left").font(.role(.heading)).monospacedDigit().contentTransition(.numericText())
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("review-left")
                if !finished.isEmpty {
                    ProgressView(value: Double(finished.count), total: Double(finished.count + items.count)).frame(width: 120)
                        .accessibilityLabel("Decided").accessibilityValue("\(finished.count) of \(finished.count + items.count)")
                }
                undoButton
                Spacer(minLength: Space.x2)
                if !confident.isEmpty {
                    Button("Accept \(confident.count) likely") { perform(confident.map { .group($0) }) { state.acceptConfident(confident) } }
                        .help("Put each merchant in its likely category. You can undo this.")
                        .accessibilityIdentifier("review-accept-likely")
                }
                PulseTabs(labels: ["One at a time", "List"], value: Binding(get: { asList ? 1 : 0 }, set: { asList = $0 == 1 }),
                          identifier: { $0 == 0 ? "review-deck" : "review-list" })
            }
            modelPrompt(forModel)
        }.motion(.value, value: items.count)
    }

    @ViewBuilder private var undoButton: some View {
        if let last = state.lastDecision, !finished.isEmpty {
            Button("Undo", systemImage: "arrow.uturn.backward") { undoManager?.removeAllActions(withTarget: state); state.undo(last) }
                .help(last.summary).accessibilityIdentifier("review-undo")
        }
    }

    private var empty: some View {
        let day = Calendar.current.startOfDay(for: state.throughToday)
        let later = state.reviewDecisions.snoozed.values.filter { $0 > day }
        return EmptyMessage(symbol: "checkmark", title: finished.isEmpty ? "Nothing to review" : "All done",
                            detail: finished.isEmpty ? "Every transaction has a category and nothing looks wrong." :
                                "You settled \(AppState.count(finished.count, "item")). New ones show up here as they arrive.") {
            VStack(spacing: Space.x3) {
                if let next = later.min() {
                    Caption("\(later.count) put off, " + (later.count == 1 ? "back " : "the first back ") + next.formatted(.dateTime.month(.abbreviated).day()))
                }
                HStack(spacing: Space.x2) { undoButton; Button("See transactions") { state.destination = .transactions } }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("review-empty")
    }

    // MARK: List

    private func list(_ items: [ReviewItem]) -> some View {
        let groups = items.compactMap { if case .group(let group) = $0 { group } else { nil } }
        let transfers = items.compactMap { if case .transfer(let pair, let out, let into) = $0 { PairRows(pair: pair, outflow: out, inflow: into) } else { nil } }
        let problems = items.compactMap { if case .problem(let problem) = $0 { problem } else { nil } }
        let recurring = items.compactMap { if case .recurring(let payment) = $0 { payment } else { nil } }
        return VStack(alignment: .leading, spacing: Metrics.sectionGap) {
            if !problems.isEmpty { problemSection(problems) }
            if !groups.isEmpty { uncategorized(groups) }
            if !transfers.isEmpty { transferSection(transfers) }
            if !recurring.isEmpty { recurringSection(recurring) }
        }
    }

    // MARK: Uncategorized

    private func uncategorized(_ groups: [ReviewGroup]) -> some View {
        let count = groups.reduce(0) { $0 + $1.rows.count }
        let selected = groups.first { $0.id == selectedID } ?? groups[0]
        return VStack(alignment: .leading, spacing: Space.x4) {
            SectionHeader("Uncategorized",
                          note: "\(AppState.count(count, "transaction")) from \(AppState.count(groups.count, "merchant"))",
                          info: "Suggestions come from how you’ve categorized before, on this Mac.")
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
        let categories = state.assignableCategories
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
                    Button("Put in \(guess.category)") { perform([.group(group)]) { state.categorize(group, as: guess.category) } }
                        .buttonStyle(PulseAction(primary: true)).accessibilityIdentifier("review-accept")
                }
                Menu(group.suggestion == nil ? "Choose category" : "Another category") {
                    if group.guesses.count > 1 {
                        Section("Also possible") {
                            ForEach(group.guesses.dropFirst(), id: \.category) { guess in
                                Button(guess.category) { perform([.group(group)]) { state.categorize(group, as: guess.category) } }
                            }
                        }
                    }
                    ForEach(categories, id: \.self) { name in
                        Button(name) { perform([.group(group)]) { state.categorize(group, as: name) } }
                    }
                }.fixedSize().accessibilityIdentifier("review-choose")
                Button("Leave uncategorized") { perform([.group(group)]) { state.dismiss(group) } }
                    .accessibilityIdentifier("review-dismiss")
            }
            if state.reviewEngine?.isCloud == true, state.intelligence.neverSend[group.merchantKey] == nil {
                Button("Never send \(group.merchant) to the cloud") { state.neverSend(group) }
                    .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(.accent)
            }
            Rule()
            Caption("Transactions")
            ReviewEvidence(state: state, rows: group.rows, limit: 6).id(group.id)
        }
    }

    /// Offers the engine for this Mac for merchants history can't place, and says where the request goes.
    @ViewBuilder private func modelPrompt(_ pending: [ReviewGroup]) -> some View {
        if let suggesting = state.suggesting {
            HStack(spacing: Space.x2) {
                ProgressView().controlSize(.small)
                Text("Asking \(suggesting.engine.name) about \(AppState.count(suggesting.count, "merchant"))…")
                    .font(.role(.body)).foregroundStyle(.textSecondary)
            }.accessibilityElement(children: .combine).accessibilityIdentifier("review-suggesting")
        } else if let engine = state.reviewEngine, !pending.isEmpty {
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
                            AlertChoices(mute: problem.mute.name) { perform([.problem(problem)]) { state.setAside(problem) } }
                                snooze: { days in perform([.problem(problem)]) { state.snooze(problem, days: days) } }
                                silence: { perform([.problem(problem)]) { state.mute(problem) } }
                        }
                        ReviewEvidence(state: state, rows: problem.evidence, limit: 5)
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
                    Button("Confirm all \(payments.count)") { perform(payments.map { .recurring($0) }) { state.confirm(payments) } }
                        .accessibilityIdentifier("review-confirm-recurring")
                }
            }
            LazyVStack(spacing: 0) {
                ForEach(payments) { payment in
                    AttentionRow("Recurring", title: payment.merchantName,
                                 brief: "\(payment.frequency.rawValue.capitalized), next on \(day(payment.nextDate)), \(accountName(payment.accountID))",
                                 amount: money(payment.amount, payment.currency, cents: true), category: payment.category) {
                        Button("Confirm") { perform([.recurring(payment)]) { state.confirm([payment]) } }
                        Button("Not recurring") { perform([.recurring(payment)]) { state.setAside(payment) } }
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
                        Button("Link") { perform([.transfer(item.pair, out: item.outflow, in: item.inflow)]) { state.link(item.pair) } }.accessibilityIdentifier("review-link-transfer")
                        Button("Not a transfer") { perform([.transfer(item.pair, out: item.outflow, in: item.inflow)]) { state.separate(item.pair) } }.accessibilityIdentifier("review-reject-transfer")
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
                            Button { state.decided(state.removeRule(rule), "Remove Rule", undoManager) } label: { Image(systemName: "minus.circle") }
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

    // MARK: Decisions

    private func decide(_ item: ReviewItem, _ action: () -> ReviewUndo?) -> Bool { perform([item], action) }

    @discardableResult
    private func perform(_ items: [ReviewItem], _ action: () -> ReviewUndo?) -> Bool {
        guard state.decided(action(), "Review", undoManager) else { return false }
        decided.formUnion(items.map(\.id))
        finished += items.map(\.id)
        return true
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
