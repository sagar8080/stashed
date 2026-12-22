import SwiftUI
import FinanceCore
import FinanceIntelligence

/// A change asked for in Ask Stashed: what it does, then Approve or Decline, then how it ended.
struct ProposalCard: View {
    let state: AppState
    let entry: UUID
    let record: SavedProposals.Record
    let privacy: HistoricalMerchantPrivacy
    @State private var problem: String?
    @State private var working = false
    @State private var fits = true

    private struct Basis: Equatable { let revision: UInt64; let currency: String; let budgets: [BudgetLimit]; let goals: [SavingsPlan]; let change: ProposalChange? }

    /// True when the merchant became private after the card was made.
    private var isMasked: Bool {
        guard case .category(_, let merchant, _, _)? = record.change else { return false }
        return privacy.display(merchant) != merchant
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x4) {
            if let question = record.question { ask(question) }
            else if let change = record.change {
                heading(change)
                if record.status == .open, !fits { PulseNote("This no longer matches your records.") }
                else if let effect = record.effect { detail(change, effect) }
                else { ProgressView().controlSize(.small).accessibilityLabel("Working out the change") }
                footer
            }
            if let problem { Text(problem).font(PS.note).foregroundStyle(.attention).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("proposal-problem") }
        }
        .pulseTile()
        .frame(maxWidth: 560, alignment: .leading)
        .motion(.state, value: record.status)
        .task(id: Basis(revision: state.ledgerRevision, currency: state.currency, budgets: state.preferences.budgets, goals: state.preferences.goals, change: record.change)) {
            fits = await state.refreshProposal(entry)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("proposal-card")
    }

    // MARK: One question first

    private func ask(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Text(privacy.display(question)).font(PS.strong).fixedSize(horizontal: false, vertical: true)
            if !record.choices.isEmpty, record.status == .open {
                ChipFlow {
                    ForEach(Array(record.choices.enumerated()), id: \.offset) { index, choice in
                        Button(privacy.display(choice.title)) { run { await state.chooseProposal(choice, for: entry); return nil } }
                            .buttonStyle(PulseAction()).disabled(working).accessibilityIdentifier("proposal-choice-\(index)")
                    }
                }
            }
        }
    }

    // MARK: The change

    private func heading(_ change: ProposalChange) -> some View {
        HStack(spacing: Space.x3) {
            switch change {
            case .category(_, let merchant, let category, _):
                CategoryIcon(category: category, size: 32)
                Text(privacy.display(merchant)).lineLimit(2)
            case .budget(let category, _):
                CategoryIcon(category: category, size: 32)
                Text(category + " limit").lineLimit(2)
            case .goal(let name, _, _):
                Image(systemName: "flag").pulseSymbol().accessibilityHidden(true)
                Text(name).lineLimit(2)
            }
        }
        .font(PS.heading).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func detail(_ change: ProposalChange, _ effect: SavedProposals.Effect) -> some View {
        switch (change, effect) {
        case (.category(_, _, let category, let always), .category(let from, let byHand, let adds, let canLast)):
            move(to: category, from: from, byHand: byHand, always: always, adds: adds, canLast: canLast)
        case (.budget(_, let limit), .budget(let old, let spent)):
            budget(limit, old: old, spent: spent)
        case (.goal(_, let target, let month), .goal(let saved, let monthly, let oldTarget, let oldMonthly)):
            goal(target, month: month, saved: saved, monthly: monthly, oldTarget: oldTarget, oldMonthly: oldMonthly)
        default: EmptyView()
        }
    }

    private func move(to category: String, from: [CategoryPlan.Part], byHand: Int, always: Bool, adds: Bool, canLast: Bool) -> some View {
        let count = from.reduce(0) { $0 + $1.count }
        return VStack(alignment: .leading, spacing: Space.x3) {
            if count > 0 {
                HStack(alignment: .center, spacing: Space.x4) {
                    VStack(alignment: .leading, spacing: Space.x2) {
                        ForEach(from.prefix(4), id: \.category) { part in
                            HStack(spacing: Space.x2) {
                                CategoryLabel(category: part.category)
                                Text(part.count.formatted()).monospacedDigit().foregroundStyle(PS.secondary)
                            }
                        }
                        if from.count > 4 { Caption("\((from.count - 4).formatted()) more " + (from.count == 5 ? "category" : "categories")) }
                    }
                    Image(systemName: "arrow.right").foregroundStyle(PS.secondary).accessibilityLabel("to")
                    CategoryLabel(category: category)
                }.font(PS.text)
                Text(AppState.count(count, "transaction") + (record.status == .approved ? " moved" : "")).font(PS.strong).accessibilityIdentifier("proposal-count")
            } else {
                HStack(spacing: Space.x2) {
                    CategoryLabel(category: category)
                    Text(adds ? "for later ones" : byHand > 0 && always ? "from now on already" : "already").foregroundStyle(PS.secondary)
                }.font(PS.text)
            }
            if byHand > 0 {
                PulseNote(always ? "\(byHand.formatted()) you filed yourself " + (byHand == 1 ? "stays" : "stay") : "Includes \(byHand.formatted()) you filed yourself")
            }
            if record.status == .open {
                if canLast {
                    Toggle("Later ones too", isOn: Binding(get: { always }, set: { value in run { await state.setProposalLasting(value, for: entry); return nil } }))
                        .toggleStyle(.switch).controlSize(.small).font(PS.text).disabled(working).accessibilityIdentifier("proposal-lasting")
                } else if always {
                    HStack(spacing: Space.x3) {
                        PulseNote("A rule for this name would catch another merchant too.")
                        Button("Move past ones only") { run { await state.setProposalLasting(false, for: entry); return nil } }
                            .buttonStyle(TextLink()).font(PS.note).disabled(working).accessibilityIdentifier("proposal-past")
                    }
                }
            } else if always { PulseNote("Later ones too") }
        }
    }

    private func budget(_ limit: Decimal, old: Decimal?, spent: Decimal) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            becomes(old.map { money($0, record.currency) }, money(limit, record.currency), unit: "a month")
            if record.status == .open {
                PulseBar(fraction: amountValue(max(0, spent)) / max(amountValue(limit), 0.01), tone: spent > limit ? PS.loss : PS.accent).accessibilityHidden(true)
                PulseNote(money(spent, record.currency) + " spent this month" + (spent > limit ? ", over by " + money(spent - limit, record.currency) : ""))
            }
        }
    }

    private func goal(_ target: Decimal, month: String, saved: Decimal, monthly: Decimal, oldTarget: Decimal?, oldMonthly: Decimal?) -> some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            becomes(oldTarget.flatMap { $0 == target ? nil : money($0, record.currency) }, money(target, record.currency), unit: "by " + ProposalChange.title(month))
            becomes(oldMonthly.flatMap { $0 == monthly || $0 == 0 ? nil : money($0, record.currency) }, money(monthly, record.currency), unit: "a month", lead: false)
            if saved > 0 { PulseNote(money(saved, record.currency) + " saved so far") }
        }
    }

    /// "$300 to $400 a month": the old figure quiet, the new one large.
    private func becomes(_ old: String?, _ new: String, unit: String, lead: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
            if let old {
                Text(old).font(PS.text).monospacedDigit().foregroundStyle(PS.secondary).accessibilityLabel("From " + old)
                Image(systemName: "arrow.right").font(PS.note).foregroundStyle(PS.secondary).accessibilityLabel("to")
            }
            Text(new).font(lead ? PS.amount : PS.strong).monospacedDigit()
            Text(unit).font(PS.text).foregroundStyle(PS.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Deciding

    @ViewBuilder private var footer: some View {
        HStack(spacing: Space.x3) {
            switch record.status {
            case .open:
                if record.effect?.changesNothing != true {
                    Button("Approve") { run { await state.approveProposal(entry) } }
                        .buttonStyle(PulseAction(primary: true)).disabled(working || !fits || isMasked || record.effect == nil || cannotLast).accessibilityIdentifier("proposal-approve")
                }
                Button("Decline") { state.declineProposal(entry) }.disabled(working).accessibilityIdentifier("proposal-decline")
            case .approved:
                ended("Approved", "checkmark.circle.fill", PS.accent)
                Button("Undo") { problem = state.undoProposal(entry) }.disabled(working).accessibilityIdentifier("proposal-undo")
            case .undone, .declined:
                ended(record.status == .undone ? "Undone" : "Declined", record.status == .undone ? "arrow.uturn.backward.circle" : "xmark.circle", PS.secondary)
                Button("Review again") { run { await state.reopenProposal(entry); return nil } }.buttonStyle(TextLink()).font(PS.text).disabled(working)
                    .accessibilityIdentifier("proposal-reopen")
            }
        }
    }

    private var cannotLast: Bool {
        if case .category(_, _, _, true)? = record.change, case .category(_, _, _, false)? = record.effect { return true }
        return false
    }

    private func ended(_ title: String, _ symbol: String, _ tone: Color) -> some View {
        Label {
            Text(title + (record.decided.map { ", " + $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "")).foregroundStyle(PS.ink)
        } icon: { Image(systemName: symbol).foregroundStyle(tone) }
            .font(PS.strong).accessibilityIdentifier("proposal-status")
    }

    private func run(_ work: @escaping () async -> String?) {
        guard !working else { return }
        (working, problem) = (true, nil)
        Task {
            problem = await work()
            working = false
        }
    }
}
