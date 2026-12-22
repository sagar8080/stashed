import FinanceCore
import FinanceIntelligence
import SwiftUI

/// Review one decision at a time, from the keyboard or the pointer. Return takes what Stashed suggests,
/// typing finds another category, and the queue beside the card goes straight to any other.
struct ReviewDeck: View {
    let state: AppState
    let items: [ReviewItem]
    /// The one on top. Kept by the screen, so it survives a look at the list.
    @Binding var currentID: String?
    /// Makes a decision about an item. False when nothing changed.
    let decide: (ReviewItem, () -> ReviewUndo?) -> Bool
    @State private var place = 0
    @State private var text = ""
    @State private var chosen: String?
    @State private var splitting: LedgerTransaction?
    /// The item a decision was just made about. Return can reach both the field and the button, and must decide once.
    @State private var deciding: String?
    @State private var width: CGFloat = 0
    /// The charges a recurring charge rests on, newest first.
    @State private var charges: [LedgerTransaction] = []
    @FocusState private var typing: Bool

    private var index: Int { items.firstIndex { $0.id == currentID } ?? min(place, items.count - 1) }

    var body: some View {
        let index = index, item = items[index]
        HStack(alignment: .top, spacing: Space.x5) {
            card(item).frame(maxWidth: .infinity, alignment: .topLeading)
            if width >= 860, items.count > 1 { queue(after: index).frame(width: 264) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: item.id, initial: true) {
            currentID = item.id; place = index
            text = ""; splitting = nil; deciding = nil
            chosen = suggestion(item)
            typing = isGroup(item)
            charges = evidence(item)
        }
        .onChange(of: suggestion(item)) { if text.isEmpty { chosen = suggestion(item) } }
        .background { shortcuts(item) }
    }

    private func isGroup(_ item: ReviewItem) -> Bool { if case .group = item { true } else { false } }
    private func suggestion(_ item: ReviewItem) -> String? { if case .group(let group) = item { group.suggestion?.category } else { nil } }

    private func evidence(_ item: ReviewItem) -> [LedgerTransaction] {
        guard case .recurring(let payment) = item else { return [] }
        let rows = state.snapshot.transactions.filter {
            $0.accountID == payment.accountID && !$0.isPending && $0.amount < 0 && $0.date <= payment.lastDate.addingTimeInterval(1) &&
                $0.merchantMatchKey == payment.merchantKey
        }
        return Array(rows.sorted { $0.date > $1.date }.prefix(payment.occurrences))
    }

    private func go(_ offset: Int) {
        guard items.count > 1 else { return }
        currentID = items[(index + offset + items.count) % items.count].id
    }

    private func act(_ item: ReviewItem, _ action: () -> ReviewUndo?) {
        guard deciding != item.id else { return }
        deciding = item.id
        place = index
        if !decide(item, action) { deciding = nil }
    }

    // MARK: The card

    private func card(_ item: ReviewItem) -> some View {
        VStack(alignment: .leading, spacing: Space.x5) {
            switch item {
            case .group(let group): self.group(group, item)
            case .transfer(let pair, let out, let into): transfer(pair, out, into, item)
            case .recurring(let payment): recurring(payment, item)
            case .problem(let problem): self.problem(problem, item)
            }
        }
        .padding(Space.x6).frame(maxWidth: .infinity, minHeight: 380, alignment: .topLeading).cardSurface()
        .id(item.id).transition(.opacity.combined(with: .move(edge: .trailing))).motion(.disclosure, value: item.id)
        .accessibilityElement(children: .contain).accessibilityIdentifier("review-card")
    }

    private func head(_ kind: String, urgent: Bool = false, title: String, category: String?, symbol: String, detail: String, info: String? = nil,
                      amount: String? = nil, tint: Color = .text, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            HStack(spacing: Space.x1) {
                if urgent { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).accessibilityHidden(true) }
                Text(kind)
            }.font(.role(.bodyStrong)).foregroundStyle(urgent ? Color.attention : .textSecondary)
            HStack(alignment: .center, spacing: Space.x4) {
                if let category { MerchantMark(name: title, category: category, size: 48) }
                else { Image(systemName: symbol).font(.role(.title)).foregroundStyle(Color.accent).frame(width: 48, height: 48)
                    .background(Color.accentWash, in: RoundedRectangle(cornerRadius: Radius.container)).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: Space.half) {
                    HStack(spacing: Space.x1) {
                        Text(title).font(.role(.title)).lineLimit(2).accessibilityAddTraits(.isHeader).accessibilityIdentifier("review-merchant")
                        if let info { InfoSign(info, about: title) }
                    }
                    Text(detail).font(.role(.body)).foregroundStyle(Color.textSecondary).lineLimit(2)
                }
                Spacer(minLength: Space.x3)
                if let amount {
                    VStack(alignment: .trailing, spacing: Space.half) {
                        Text(amount).font(.role(.figureLead)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.6).accessibilityIdentifier("review-amount-shown")
                        if let note { Caption(note) }
                    }
                }
            }
        }
    }

    // MARK: A merchant with no category

    @ViewBuilder private func group(_ group: ReviewGroup, _ item: ReviewItem) -> some View {
        let guesses = group.guesses.map(\.category), one = group.rows.count == 1
        let common = state.commonCategories(moneyIn: group.total > 0).filter { !guesses.contains($0) }
        head("Needs a category", title: group.merchant, category: nil, symbol: "questionmark",
             detail: one ? line(group.rows[0]) : AppState.count(group.rows.count, "transaction") + ", " + span(group.rows),
             amount: signedMoney(group.total, group.currency, cents: true), tint: Color.amount(group.total), note: one ? nil : "in all")
        if let splitting {
            SplitEditor(state: state, row: splitting, currency: group.currency, suggestion: chosen) { self.splitting = nil } save: { lines in
                act(item) { state.split(splitting, into: lines) }
            }
        } else {
            VStack(alignment: .leading, spacing: Space.x3) {
                if let guess = group.suggestion {
                    HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                        Text(guess.isConfident ? "Likely \(guess.category)" : "Maybe \(guess.category)").font(.role(.bodyStrong))
                        Text(guess.reason).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }.font(.role(.body)).accessibilityElement(children: .combine).accessibilityIdentifier("review-reason")
                    if case .model(let engine) = guess.basis {
                        Caption("Suggested by \(engine.name)" + (engine.isCloud ? "." : ", on this Mac.") + " Check it before you accept.")
                    }
                } else {
                    Text("No suggestion yet. Your choice is remembered for next time.").font(.role(.body)).foregroundStyle(Color.textSecondary).accessibilityIdentifier("review-reason")
                }
                CategoryFinder(likely: Array((guesses + common).prefix(7)), names: state.assignableCategories, text: $text, chosen: $chosen,
                               focus: $typing, identifier: "review-choose") { approve(group, item) }
            }
            if !one { ReviewEvidence(state: state, rows: group.rows) }
            Spacer(minLength: 0)
            actions(item, yes: chosen.map { "Put in " + $0 } ?? "Choose a category", no: "Leave uncategorized", noID: "review-dismiss",
                    canApprove: chosen != nil) { approve(group, item) } refuse: { state.dismiss(group) } more: {
                if one { Button("Split between categories") { splitting = group.rows[0] } }
                else {
                    Menu("Split one") {
                        ForEach(group.rows.prefix(12), id: \.ledgerKey) { row in
                            Button(day(row.date) + ", " + signedMoney(row.amount, group.currency, cents: true)) { splitting = row }
                        }
                    }
                }
                if state.reviewEngine?.isCloud == true, state.intelligence.neverSend[group.merchantKey] == nil {
                    Button("Never send \(group.merchant) to the cloud") { state.neverSend(group) }
                }
            }
        }
    }

    private func approve(_ group: ReviewGroup, _ item: ReviewItem) {
        guard let chosen else { return }
        act(item) { state.categorize(group, as: chosen) }
    }

    // MARK: A possible transfer

    @ViewBuilder private func transfer(_ pair: TransferPair, _ out: LedgerTransaction, _ into: LedgerTransaction, _ item: ReviewItem) -> some View {
        let currency = currency(of: out), apart = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: out.date), to: Calendar.current.startOfDay(for: into.date)).day ?? 0
        head("Possible transfer", title: "Is this your own money moving?", category: nil, symbol: "arrow.left.arrow.right",
             detail: "Same amount, " + (apart == 0 ? "same day" : AppState.count(abs(apart), "day") + " apart"),
             info: "A linked transfer counts as neither spending nor income.", amount: money(abs(out.amount), currency, cents: true))
        HStack(spacing: Space.x3) {
            side("Left", out)
            Image(systemName: "arrow.right").font(.role(.heading)).foregroundStyle(Color.accent).accessibilityHidden(true)
            side("Arrived", into)
        }
        Spacer(minLength: 0)
        actions(item, yes: "Link as a transfer", yesID: "review-link-transfer", no: "Not a transfer", noID: "review-reject-transfer") {
            act(item) { state.link(pair) }
        } refuse: { state.separate(pair) } more: { EmptyView() }
    }

    private func side(_ title: String, _ row: LedgerTransaction) -> some View {
        Button { state.openLedger(transaction: row) } label: {
            VStack(alignment: .leading, spacing: Space.x1) {
                Caption(title + " " + day(row.date))
                Text(account(row)).font(.role(.bodyStrong)).lineLimit(1)
                Text(row.displayName).font(.role(.body)).foregroundStyle(Color.textSecondary).lineLimit(1)
                Text(signedMoney(row.amount, currency(of: row), cents: true)).font(.role(.amount)).foregroundStyle(Color.textSecondary)
            }.pulseTile().contentShape(Rectangle())
        }.buttonStyle(.row(radius: Radius.container)).help("Open in Transactions")
    }

    // MARK: A recurring charge

    @ViewBuilder private func recurring(_ payment: RecurringPayment, _ item: ReviewItem) -> some View {
        let changed = payment.previousAmount != payment.amount && payment.previousAmount != 0
        head("Recurring charge", title: payment.merchantName, category: payment.category, symbol: "arrow.triangle.2.circlepath",
             detail: payment.frequency.rawValue.capitalized + ", " + (state.snapshot.accounts.first { $0.id == payment.accountID }?.name ?? "Account"),
             info: "Confirmed charges count in Recurring, reminders and the payday forecast. Ones you refuse are left out.",
             amount: money(payment.amount, payment.currency, cents: true), note: changed ? "was " + money(payment.previousAmount, payment.currency, cents: true) : nil)
        HStack(alignment: .top, spacing: Space.x8) {
            fact("Seen", AppState.count(payment.occurrences, "time"))
            fact("Last charge", day(payment.lastDate))
            fact("Next expected", "~" + day(payment.nextDate))
        }
        if !charges.isEmpty { ReviewEvidence(state: state, rows: charges) }
        Spacer(minLength: 0)
        actions(item, yes: "Yes, it repeats", yesID: "review-confirm-one", no: "Not recurring", noID: "review-not-recurring") {
            act(item) { state.confirm([payment]) }
        } refuse: { state.setAside(payment) } more: { EmptyView() }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: Space.half) { Caption(label); Text(value).font(.role(.figure)) }.accessibilityElement(children: .combine)
    }

    // MARK: A possible problem

    @ViewBuilder private func problem(_ problem: PossibleProblem, _ item: ReviewItem) -> some View {
        let label = problem.label
        head(label.text, urgent: label.urgent, title: problem.subject, category: problem.evidence.first?.category, symbol: "bell.fill", detail: problem.brief, info: problem.detail)
        ReviewEvidence(state: state, rows: problem.evidence)
        Spacer(minLength: 0)
        actions(item, yes: "Dismiss", yesID: "review-problem-dismiss", no: nil, noID: "") { act(item) { state.setAside(problem) } } refuse: { nil } more: {
            Button("Stop alerts for " + problem.mute.name) { act(item) { state.mute(problem) } }
        }
    }

    // MARK: Actions

    private func actions(_ item: ReviewItem, yes: String, yesID: String = "review-accept", no: String?, noID: String, canApprove: Bool = true,
                         approve: @escaping () -> Void, refuse: @escaping () -> ReviewUndo?, @ViewBuilder more: @escaping () -> some View) -> some View {
        HStack(spacing: Space.x2) {
            Button(action: approve) { HStack(spacing: Space.x2) { Text(yes); Text("↩").accessibilityHidden(true) } }
                .buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction).disabled(!canApprove)
                .accessibilityLabel(yes).accessibilityIdentifier(yesID)
            if let no {
                keyed(no, "⌘⌫", id: noID) { act(item, refuse) }.keyboardShortcut(.delete, modifiers: .command)
            }
            Spacer(minLength: Space.x2)
            keyed("Later", "⌘L", id: "review-later") { act(item) { state.putOff(item, days: 1) } }.keyboardShortcut("l", modifiers: .command)
                .help("Comes back tomorrow")
            Menu {
                Button("Remind me in a week") { act(item) { state.putOff(item, days: 7) } }
                more()
            } label: { Image(systemName: "ellipsis").frame(width: 16, height: 16) }
                .menuIndicator(.hidden).fixedSize().accessibilityLabel("More choices").accessibilityIdentifier("review-more")
        }
    }

    private func keyed(_ title: String, _ key: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.x2) { Text(title); Text(key).font(.role(.caption)).foregroundStyle(Color.textTertiary).accessibilityHidden(true) }
        }.fixedSize().accessibilityLabel(title).accessibilityIdentifier(id)
    }

    /// Moving through the queue without deciding. Splitting has a key of its own.
    private func shortcuts(_ item: ReviewItem) -> some View {
        Group {
            Button("Next") { go(1) }.keyboardShortcut("]", modifiers: .command)
            Button("Back") { go(-1) }.keyboardShortcut("[", modifiers: .command)
            if case .group(let group) = item {
                Button("Split") { splitting = splitting == nil ? group.rows[0] : nil }.keyboardShortcut("d", modifiers: .command)
            }
        }.hidden().accessibilityHidden(true)
    }

    // MARK: The queue

    private func queue(after index: Int) -> some View {
        VStack(alignment: .leading, spacing: Space.x2) {
            HStack {
                Text("Up next").font(.role(.bodyStrong)).foregroundStyle(Color.textSecondary)
                Spacer()
                arrow("chevron.left", "Back", id: "review-back") { go(-1) }
                arrow("chevron.right", "Next", id: "review-next") { go(1) }
            }
            ForEach((1...min(6, items.count - 1)).map { items[(index + $0) % items.count] }) { item in
                Button { currentID = item.id } label: { QueueRow(state: state, item: item) }.buttonStyle(.row)
                Rule()
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Up next")
    }

    private func arrow(_ symbol: String, _ label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: Metrics.minimumTarget, height: Metrics.minimumTarget).contentShape(Rectangle()) }
            .buttonStyle(.pressable).foregroundStyle(Color.textSecondary).help(label + (label == "Back" ? ", ⌘[" : ", ⌘]")).accessibilityLabel(label).accessibilityIdentifier(id)
    }

    // MARK: Words

    private func day(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
    private func account(_ row: LedgerTransaction) -> String { state.snapshot.accounts.first { $0.id == row.accountID }?.name ?? "Account" }
    private func currency(of row: LedgerTransaction) -> String {
        state.snapshot.accounts.first { $0.id == row.accountID }?.currency.uppercased() ?? state.currency
    }
    private func line(_ row: LedgerTransaction) -> String { row.date.formatted(.dateTime.month(.abbreviated).day().year()) + ", " + account(row) }
    /// Rows are newest first.
    private func span(_ rows: [LedgerTransaction]) -> String {
        guard let last = rows.first?.date, let first = rows.last?.date else { return "" }
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        return Calendar.current.isDate(first, inSameDayAs: last) ? last.formatted(style) : first.formatted(style) + " to " + last.formatted(style)
    }
}

/// One waiting item in a line.
private struct QueueRow: View {
    let state: AppState
    let item: ReviewItem

    var body: some View {
        HStack(spacing: Space.x3) {
            Image(systemName: symbol).foregroundStyle(urgent ? Color.attention : .textSecondary).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.half) {
                Text(title).font(.role(.body)).foregroundStyle(Color.text).lineLimit(1)
                Caption(detail).lineLimit(1)
            }
            Spacer(minLength: Space.x1)
        }.padding(.vertical, Space.x1).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private var urgent: Bool { if case .problem(let problem) = item { problem.label.urgent } else { false } }
    private var symbol: String {
        switch item {
        case .problem: urgent ? "exclamationmark.triangle.fill" : "bell"
        case .group: "questionmark.circle"
        case .transfer: "arrow.left.arrow.right"
        case .recurring: "arrow.triangle.2.circlepath"
        }
    }
    private var title: String { if case .transfer = item { "Possible transfer" } else { item.subject } }
    private var detail: String {
        switch item {
        case .problem(let problem): problem.label.text
        case .group(let group): signedMoney(group.total, group.currency, cents: true) + (group.rows.count > 1 ? ", \(group.rows.count) entries" : "")
        case .transfer(_, let out, _):
            money(abs(out.amount), state.snapshot.accounts.first { $0.id == out.accountID }?.currency.uppercased() ?? state.currency, cents: true)
        case .recurring(let payment): money(payment.amount, payment.currency, cents: true) + ", " + payment.frequency.rawValue.lowercased()
        }
    }
}

/// The transactions behind an item, each a way into Transactions.
struct ReviewEvidence: View {
    let state: AppState
    let rows: [LedgerTransaction]
    var limit = 4
    @State private var all = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach((all ? rows : Array(rows.prefix(limit))).map { (AppState.rowKey($0), $0) }, id: \.0) { _, row in
                line(row)
                if AppState.rowKey(row) != AppState.rowKey((all ? rows : Array(rows.prefix(limit))).last ?? row) { Rule() }
            }
            if rows.count > limit {
                Button(all ? "Show fewer" : "Show all \(rows.count)") { all.toggle() }.buttonStyle(TextLink()).font(.role(.caption)).padding(.top, Space.x2)
            }
        }
    }

    private func line(_ row: LedgerTransaction) -> some View {
        let account = state.snapshot.accounts.first { $0.id == row.accountID }
        return Button { state.openLedger(transaction: row) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                Text(row.date.formatted(.dateTime.month(.abbreviated).day().year())).font(.role(.caption))
                    .foregroundStyle(.textSecondary).monospacedDigit().frame(width: 88, alignment: .leading)
                Text(row.displayName).font(.role(.body)).lineLimit(1)
                Text(account?.name ?? "Account").font(.role(.caption)).foregroundStyle(.textSecondary).lineLimit(1)
                Spacer(minLength: Space.x2)
                Text(signedMoney(row.amount, account?.currency.uppercased() ?? state.currency, cents: true)).font(.role(.amount)).foregroundStyle(Color.amount(row.amount))
                RowDisclosure()
            }
            .padding(.vertical, Space.x2).contentShape(Rectangle())
        }
        .buttonStyle(.row).help("Open in Transactions")
    }
}
