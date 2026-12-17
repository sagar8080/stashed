import FinanceCore
import SwiftUI

/// What the ledger cannot vouch for, shown above totals that depend on it. Nothing appears when every check passes.
struct LedgerHealthView: View {
    let state: AppState
    @State private var expanded = false
    @State private var hidingAll = false

    var body: some View {
        let health = state.health
        let warnings = summary(health, stale: health.isClean ? 0 : state.categoryRefresh.count)
        if !warnings.isEmpty, !state.snapshot.accounts.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: Space.x2) {
                    ForEach(Array(warnings.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                            Text(line.text).font(.role(.body)).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: Space.x2)
                            if let action = line.action {
                                Button(action.title, action: action.run).buttonStyle(.pressable).font(.role(.caption))
                                    .foregroundStyle(Color.accent)
                            }
                        }
                    }
                    if health.imbalances + health.missingMonths + health.possibleDuplicates > 0 { detail(health) }
                }
                .padding(.top, Space.x2)
            } label: {
                Label("Account checks, " + AppState.count(warnings.count, "item") + " to review",
                      systemImage: "checklist").font(.role(.bodyStrong))
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityIdentifier("health-detail")
            }.accessibilityIdentifier("ledger-health")
            .confirmationDialog("Hide the second transaction of " + (health.possibleDuplicates == 1 ? "this pair?" : "all \(health.possibleDuplicates) pairs?"),
                                isPresented: $hidingAll) {
                Button("Hide " + AppState.count(health.possibleDuplicates, "transaction")) { state.hideLikelyDuplicates() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Each pair has the same amount within three days and descriptions that share a word. Hidden transactions leave every total but stay in the ledger, and Activity can show them again.")
            }
        }
    }

    private struct Line {
        struct Action { let title: String; let run: () -> Void }
        let text: String
        var action: Action?
    }

    private func summary(_ health: LedgerHealth, stale: Int) -> [Line] {
        var lines: [Line] = []
        if health.imbalances > 0 {
            lines.append(Line(text: health.imbalances == 1
                ? "One period between two recorded balances does not add up."
                : "\(health.imbalances) periods between recorded balances do not add up."))
        }
        // A missing match does not identify the other account or prove a card was omitted.
        if !state.snapshot.accounts.contains(where: { $0.kind == .credit && $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }) {
            let ids = Set(state.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }.map(\.id))
            let cutoff = state.throughToday
            let paid = state.snapshot.transactions.filter {
                $0.date <= cutoff && $0.amount < 0 && !$0.isPending && $0.transferPeer == nil && ids.contains($0.accountID) && $0.economicKind == .cardPayment
            }
            if !paid.isEmpty {
                let total = paid.reduce(Decimal.zero) { $0 - $1.amount }
                lines.append(Line(text: AppState.count(paid.count, "unmatched card payment") + " totaling " +
                                  money(total, state.currency, cents: true) + ". Spending counts the purchases on the card.",
                                  action: .init(title: "Review payments") {
                                      state.openLedger(selection: LedgerSelection(label: "Unmatched card payments", rows: paid), allTime: true)
                                  }))
            }
        }
        if health.possibleDuplicates > 0 {
            lines.append(Line(text: health.possibleDuplicates == 1
                ? "One pair of transactions looks like the same one imported twice."
                : "\(health.possibleDuplicates) pairs of transactions look like the same one imported twice.",
                              action: .init(title: health.possibleDuplicates == 1 ? "Hide the second" : "Hide all") { hidingAll = true }))
        }
        if health.unconfirmedTransfers > 0 {
            lines.append(Line(text: AppState.count(health.unconfirmedTransfers, "likely transfer") +
                              " between accounts could be linked. Inspect the related entries if needed.",
                              action: .init(title: "Review") { state.destination = .review }))
        }
        if health.uncategorized > 0 {
            let mine = Set(state.snapshot.accounts.filter { $0.currency.caseInsensitiveCompare(state.currency) == .orderedSame }.map(\.id))
            let elsewhere = health.uncategorized - health.uncategorized(in: mine)
            lines.append(Line(text: AppState.count(health.uncategorized, "transaction") + (health.uncategorized == 1 ? " has" : " have") + " no category" +
                              (health.uncategorized(in: mine) > 0 ? ": " + money(health.uncategorizedTotal(in: mine), state.currency, cents: true)
                                + (elsewhere > 0 ? " in " + state.currency + ", and " + String(elsewhere) + " in other currencies" : "") : "") + ".",
                              action: .init(title: "Categorize") { state.destination = .review }))
        }
        if stale > 0 {
            lines.append(Line(text: AppState.count(stale, "transaction") + " would get a more specific category from the current merchant list.",
                              action: .init(title: "Review") { state.destination = .categories }))
        }
        if health.missingMonths > 0 {
            lines.append(Line(text: "No posted activity for " + AppState.count(health.missingMonths, "month") +
                              " between active periods. These months may have been quiet."))
        }
        return lines
    }

    @ViewBuilder private func detail(_ health: LedgerHealth) -> some View {
        Rule()
        ForEach(health.accounts.filter { !$0.imbalances.isEmpty || !$0.missingMonths.isEmpty || !$0.possibleDuplicates.isEmpty }) { account in
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(account.name).font(.role(.bodyStrong))
                ForEach(Array(account.imbalances.suffix(4).enumerated()), id: \.offset) { _, gap in
                    Text(describe(gap, currency: account.currency)).font(.role(.caption)).fixedSize(horizontal: false, vertical: true)
                }
                if account.imbalances.count > 4 {
                    Text("Plus \(account.imbalances.count - 4) earlier periods.").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
                if !account.missingMonths.isEmpty {
                    Text("No transactions in " + ListFormatter.localizedString(byJoining: account.missingMonths.prefix(6).map {
                        $0.formatted(.dateTime.month(.abbreviated).year())
                    }) + (account.missingMonths.count > 6 ? " and \(account.missingMonths.count - 6) more months." : "."))
                        .font(.role(.caption)).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(account.possibleDuplicates.prefix(6).enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .firstTextBaseline, spacing: Space.x2) {
                        Text(day(pair.first.date) + ", " + money(pair.first.amount, account.currency, cents: true) + ": “" +
                             pair.first.merchant + "” and “" + pair.second.merchant + "”")
                            .font(.role(.caption)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Space.x2)
                        Button("Show") { state.openLedger(transaction: pair.second) }
                            .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                        Button("Hide the second") { _ = state.setHidden(true, for: pair.second) }
                            .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent)
                            .accessibilityLabel("Hide the second copy of " + pair.first.merchant)
                    }
                }
                if account.possibleDuplicates.count > 6 {
                    Text("Plus \(account.possibleDuplicates.count - 6) more pairs.").font(.role(.caption)).foregroundStyle(Color.textSecondary)
                }
            }.padding(.top, Space.x1)
        }
    }

    private func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }

    private func describe(_ gap: LedgerHealth.Imbalance, currency: String) -> String {
        let span = day(gap.from) + " to " + day(gap.to)
        return span + ", balance change less posted activity " + signedMoney(gap.difference, currency, cents: true)
    }
}
