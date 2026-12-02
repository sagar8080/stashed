import SwiftUI
import FinanceCore

struct OverviewLedgerView: View {
    let state: AppState
    let rows: [LedgerTransaction]
    let accounts: [String: String]
    let label: String
    @Binding var expanded: Bool
    let filtered: Bool
    let showFullMonth: () -> Void
    @State private var selectedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(OverviewStyle.ink)
                    Text("Transaction ledger").font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Text(label + " · " + String(rows.count) + (rows.count == 1 ? " entry" : " entries"))
                        .font(.callout).foregroundStyle(OverviewStyle.muted)
                }.padding(.vertical, 12).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("overview-ledger-toggle")
            Divider()
            if expanded {
                HStack {
                    Text(label).font(.headline)
                    Spacer()
                    if filtered {
                        Button("Show full month", action: showFullMonth).accessibilityIdentifier("ledger-reset")
                    }
                    Button("Open Transactions") { state.destination = .transactions }
                }.font(.callout).padding(.vertical, 10)
                if rows.isEmpty {
                    Text("No entries for this selection.").foregroundStyle(OverviewStyle.muted).padding(.vertical, 10)
                } else {
                    let records = rows.map { LedgerRow(id: AppState.rowKey($0), transaction: $0, accountName: accounts[$0.accountID] ?? $0.accountID) }
                    Table(records, selection: $selectedID) {
                        TableColumn("Date") { row in Text(row.transaction.date.formatted(.dateTime.month(.abbreviated).day())) }
                            .width(min: 55, ideal: 65, max: 90)
                        TableColumn("Merchant") { row in Text(row.transaction.merchant).lineLimit(1) }
                            .width(min: 100, ideal: 220)
                        TableColumn("Category") { row in
                            HStack(spacing: 4) {
                                Text(row.transaction.category).lineLimit(1)
                                if row.transaction.isPending { Image(systemName: "clock").help("Pending") }
                            }
                        }.width(min: 80, ideal: 145)
                        TableColumn("Amount") { row in
                            Text(money(row.transaction.amount, state.currency, cents: true))
                                .monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
                        }.width(min: 90, ideal: 115, max: 160)
                    }
                    .frame(height: min(392, max(85, CGFloat(records.count) * 28 + 34)))
                    .accessibilityIdentifier("overview-ledger-table")
                }
            }
        }
        .sheet(isPresented: Binding(get: { selectedID != nil }, set: { if !$0 { selectedID = nil } })) {
            if let row = state.snapshot.transactions.first(where: { AppState.rowKey($0) == selectedID }) {
                TransactionInspector(state: state, row: LedgerRow(id: AppState.rowKey(row), transaction: row,
                    accountName: accounts[row.accountID] ?? row.accountID), dismiss: { selectedID = nil })
                    .frame(width: 385, height: 435)
            }
        }
    }
}
