#if DEBUG
import FinanceCore
import SwiftUI

/// Opt-in validation for an unlocked workspace. Deltas never leave this view.
private struct SourceContribution: Equatable, Sendable {
    var income: Decimal = 0
    var spending: Decimal = 0
    var movement: Decimal = 0
    var other: Decimal = 0

    init(_ rows: [LedgerTransaction] = []) {
        for row in rows {
            if row.isMovement { movement += row.amount }
            else if !row.contributesToEarningsOrSpending { other += row.amount }
            else if CashTotals.isIncome(row) { income += row.amount }
            else { spending -= row.amount }
        }
    }
}

private struct Difference: Identifiable, Sendable {
    let id: FinanceCore.TransactionKey
    let source: LedgerTransaction
    let previous: SourceContribution
    let current: SourceContribution
    let reason: String
}

struct ReportComparison: View {
    let state: AppState
    let report: FinancialReport
    @State private var differences: [Difference]?

    var body: some View {
        DisclosureGroup("Compare with previous reports") {
            if let differences {
                Caption("Changed sources in the selected period (\(differences.count))")
                LazyVStack(alignment: .leading, spacing: Space.x2) {
                    ForEach(differences) { item in
                        Button { state.openLedger(transaction: item.source) } label: {
                            Text(item.source.merchant + ", " + item.source.date.formatted(date: .abbreviated, time: .omitted))
                        }.buttonStyle(.pressable)
                        Caption(item.reason)
                        delta("Income", item.previous.income, item.current.income)
                        delta("Spending", item.previous.spending, item.current.spending)
                        delta("Movement", item.previous.movement, item.current.movement)
                        delta("Other activity", item.previous.other, item.current.other)
                    }
                }
            } else { ProgressView() }
        }
        .task(id: report.scope) {
            differences = nil
            guard let journal = state.journal, !state.isLocked else { return }
            let raw = state.rawSnapshot, overlay = state.overlay, scoped = report
            let result = try? await AppState.background {
                let scope = scoped.scope
                let previous = raw.presented(with: overlay).snapshot
                let accounts = Set(previous.accounts.filter {
                    $0.currency.uppercased() == scope.currency && scope.accountIDs?.contains($0.id) != false
                }.map(\.id))
                let rows = previous.transactions.filter {
                    accounts.contains($0.accountID) && !$0.isPending && $0.date >= (scope.start ?? .distantPast) &&
                        $0.date < scope.end && $0.date <= scope.cutoff
                }
                let old = Dictionary(grouping: rows, by: \.ledgerKey)
                let new = Dictionary(grouping: scoped.flow.postings, by: \.ledgerKey)
                return Set(old.keys).union(new.keys).sorted { $0.rowKey < $1.rowKey }.compactMap { key -> Difference? in
                    let prior = SourceContribution(old[key] ?? []), now = SourceContribution(new[key] ?? [])
                    guard prior != now, let row = new[key]?.first ?? old[key]?.first else { return nil }
                    let reasons = (new[key] ?? []).compactMap { journal.event(for: $0)?.explanation }
                    return Difference(id: key, source: row, previous: prior, current: now,
                                      reason: reasons.isEmpty ? "Outside the included accounts or invalid source." : reasons.joined(separator: " "))
                }
            }
            guard !Task.isCancelled, !state.isLocked, state.ledgerRevision == scoped.scope.revision else { return }
            differences = result
        }
    }

    @ViewBuilder private func delta(_ name: String, _ previous: Decimal, _ current: Decimal) -> some View {
        if previous != current {
            LabeledContent(name, value: money(previous, report.scope.currency, cents: true) + " to " +
                           money(current, report.scope.currency, cents: true))
        }
    }
}
#endif
