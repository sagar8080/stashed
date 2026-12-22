import FinanceCore
import SwiftUI

/// The diagram covers posted activity. Only balance reports establish net worth.
struct BalanceCheckView: View {
    let flow: MonthlyCashFlow
    let comparison: BalanceComparison
    let report: FinancialReport?
    let reviewTransfers: () -> Void
    let show: (OverviewLedgerScope) -> Void
    @State private var expanded = false
    private var currency: String { flow.currency }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.x3) {
            Rule()
            HStack(alignment: .firstTextBaseline, spacing: Space.x4) {
                Text("Balance check").font(.role(.heading)).foregroundStyle(Color.text)
                Spacer(minLength: 0)
                if !flow.transfers.isEmpty {
                    Button("Review transfers", action: reviewTransfers)
                        .accessibilityIdentifier("balance-check-transfers")
                }
                Button(expanded ? "Hide accounts" : "Show accounts") { expanded.toggle() }
                    .accessibilityIdentifier("balance-check-accounts")
            }.buttonStyle(.pressable).foregroundStyle(Color.accent).font(.role(.body))
            if let report {
                reconciliation(report)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.x3), count: 4), alignment: .leading, spacing: Space.x3) {
                metric("Before transfers", flow.transactions.isEmpty ? nil : flow.netSavings)
                metric(flow.transferLabel, flow.transfers.isEmpty ? nil : flow.netTransfers)
                metric("Net posted activity", flow.postings.isEmpty ? nil : flow.netActivity)
                metric(comparison.accounts.count == 1 ? "Account balance" : "Reported balances", comparison.closing, balance: true)
            }
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(explanation).accessibilityIdentifier("balance-check-summary")
                let excludedRows = flow.excluded
                if !excludedRows.isEmpty {
                    let excluded = excludedRows.reduce(Decimal.zero) { $0 + $1.amount }
                    Text("Posted activity also includes \(signedMoney(excluded, currency)) outside earnings, spending and transfers.")
                }
                if expanded, !comparison.earlier.isEmpty {
                    Text("The balance change includes \(signedMoney(comparison.earlierAmount, currency)) from before this month. The chart only counts postings in the selected month.")
                    Button("Review \(AppState.count(comparison.earlier.count, "earlier posting"))") {
                        show(.earlier)
                    }.buttonStyle(.pressable).foregroundStyle(Color.accent).accessibilityIdentifier("balance-check-earlier")
                }
                if expanded, !comparison.outside.isEmpty {
                    Text("The check skips postings through the first balance date and after the last for each account.")
                    Button("Review \(AppState.count(comparison.outside.count, "posting")) outside those dates (\(signedMoney(comparison.outsideAmount, currency)))") {
                        show(.outside)
                    }.buttonStyle(.pressable).foregroundStyle(Color.accent).accessibilityIdentifier("balance-check-outside")
                }
                if comparison.mismatchCount > 0 {
                    Text(mismatch).foregroundStyle(Color.attention)
                }
                if expanded, comparison.hiddenCount > 0 {
                    Text("Activity and the balance check exclude \(AppState.count(comparison.hiddenCount, "hidden posting")).")
                }
            }.font(.role(.body)).foregroundStyle(Color.textSecondary).fixedSize(horizontal: false, vertical: true)
            if expanded {
                PulseNote("How each account compares", info: "Each check starts after the first reported close and ends on the last one. Difference is the balance change less posted activity between those dates.")
                ForEach(comparison.accounts) { account in
                    Rule()
                    HStack(alignment: .firstTextBaseline) {
                        Button(account.name) { show(.account(account.id)) }
                            .buttonStyle(.pressable).foregroundStyle(Color.accent).font(.role(.bodyStrong))
                            .accessibilityHint("Show posted entries for this account")
                            .accessibilityIdentifier("balance-check-account")
                        Spacer()
                        if account.outsideCount > 0 {
                            Caption("Outside dates  " + signedMoney(account.outsideAmount, currency))
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.x3), count: 4), alignment: .leading, spacing: Space.x3) {
                        metric(date(account.first, fallback: "No earlier balance"), account.first?.amount, balance: true)
                        metric("Between reports", account.first == nil ? nil : account.activity)
                        metric("Difference", account.difference, warning: !account.imbalances.isEmpty || (account.difference ?? 0) != 0)
                        metric(date(account.last, fallback: "No balance"), account.last?.amount, balance: true)
                    }
                    ForEach(account.imbalances.indices, id: \.self) { index in
                        let gap = account.imbalances[index]
                        let start = gap.from.formatted(date: .abbreviated, time: .omitted)
                        let end = gap.to.formatted(date: .abbreviated, time: .omitted)
                        LabeledContent(start + " – " + end, value: evidenceMoney(gap.difference, currency, signed: true))
                            .font(.role(.caption)).foregroundStyle(Color.attention)
                    }
                }
            }
        }.foregroundStyle(Color.text)
    }

    @ViewBuilder private func reconciliation(_ report: FinancialReport) -> some View {
        let audit = report.reconciliation
        if audit.isConsistent {
            if !flow.postings.isEmpty {
                Label(report.partial ? "Posted totals match. Coverage is incomplete." : "Posted totals and reported balances match",
                      systemImage: report.partial ? "info.circle" : "checkmark.circle")
                    .font(.role(.caption)).foregroundStyle(report.partial ? Color.textSecondary : Color.gain)
                    .accessibilityIdentifier("balance-check-exact")
            }
        } else {
            VStack(alignment: .leading, spacing: Space.x1) {
                if !audit.balanceMismatches.isEmpty {
                    Label(evidenceMoney(audit.unexplainedMagnitude, currency) + " in absolute differences across " +
                          AppState.count(audit.balanceMismatches.count, "balance interval"), systemImage: "exclamationmark.triangle")
                }
                if audit.postingDifference != 0 || audit.flowDifference != 0 {
                    LabeledContent("Journal less posted activity", value: evidenceMoney(audit.postingDifference, currency, signed: true))
                    LabeledContent("Activity less classified and excluded entries", value: evidenceMoney(audit.flowDifference, currency, signed: true))
                }
                if audit.invalidAmountCount > 0 { LabeledContent("Amounts outside currency precision or range", value: audit.invalidAmountCount.formatted()) }
                if audit.invalidCurrencyCount > 0 { LabeledContent("Unverified currencies", value: audit.invalidCurrencyCount.formatted()) }
                if audit.invalidRecordCount > 0 { LabeledContent("Conflicting records", value: audit.invalidRecordCount.formatted()) }
                if audit.unbalancedEventCount > 0 { LabeledContent("Unbalanced entries", value: audit.unbalancedEventCount.formatted()) }
            }
            .font(.role(.bodyStrong)).foregroundStyle(Color.attention).monospacedDigit()
            .accessibilityIdentifier("balance-check-difference")
        }
    }

    private func metric(_ title: String, _ amount: Decimal?, balance: Bool = false, warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Space.x1) {
            Caption(title)
            Text(amount.map { evidenceMoney($0, currency, signed: !balance) } ?? "—")
                .font(.role(.amountStrong)).monospacedDigit().foregroundStyle(warning ? Color.attention : Color.text)
                .lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func date(_ report: AccountBalance?, fallback: String) -> String {
        report?.date.formatted(.dateTime.month(.abbreviated).day().year()) ?? fallback
    }

    private var explanation: String {
        guard let closing = comparison.closing else {
            return "A balance report is missing. Net worth needs a balance for each account in \(currency)."
        }
        if comparison.accounts.count == 1, let account = comparison.accounts.first {
            guard let first = account.first, let last = account.last else {
                return "Only \(account.name) is included. Checking its change requires two balance dates."
            }
            let start = date(first, fallback: ""), end = date(last, fallback: "")
            let change = signedMoney(last.amount - first.amount, currency)
            return "Only \(account.name) is included. Its balance changed by \(change), from \(money(first.amount, currency)) on \(start) to \(money(closing, currency)) on \(end)."
        }
        guard comparison.uncheckedCount == 0 else {
            return "Checking the balance change requires two reported dates. \(AppState.count(comparison.uncheckedCount, "account")) \(comparison.uncheckedCount == 1 ? "has" : "have") only one in range."
        }
        let initial = comparison.accounts.compactMap(\.first).reduce(Decimal.zero) { $0 + $1.amount }
        return "First balances totaled \(money(initial, currency)). They changed by \(signedMoney(closing - initial, currency)) through the latest reports."
    }

    private var mismatch: String {
        let count = AppState.count(comparison.mismatchCount, "account")
        let total = comparison.difference.flatMap { $0 == 0 ? nil : $0 }.map { " Net difference is \(signedMoney($0, currency))." } ?? ""
        return "Posted activity and balance changes differ in \(count).\(total) Open the accounts to see the dates and amounts."
    }
}
