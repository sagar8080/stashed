import SwiftUI
import FinanceCore

struct OverviewLedgerView: View {
    let state: AppState
    let rows: [LedgerTransaction]
    let accounts: [String: String]
    let label: String
    @Binding var expanded: Bool
    let filtered: Bool
    let allTime: Bool
    let showFullMonth: () -> Void
    @State private var selectedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: Space.x2) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.role(.caption)).foregroundStyle(Color.text)
                    Text("Transactions").font(.role(.heading))
                    Spacer()
                    Text(label + ", " + String(rows.count) + (rows.count == 1 ? " entry" : " entries"))
                        .font(.role(.body)).foregroundStyle(Color.textSecondary)
                }.padding(.vertical, Space.x3).contentShape(Rectangle())
            }.buttonStyle(.row).accessibilityIdentifier("overview-ledger-toggle")
            Divider()
            if expanded {
                HStack {
                    Text(label).font(.role(.bodyStrong))
                    Spacer()
                    if filtered {
                        Button(allTime ? "Show all entries" : "Show full month", action: showFullMonth).accessibilityIdentifier("ledger-reset")
                    }
                    Button("Open Transactions") {
                        let selection = filtered ? LedgerSelection(label: label, rows: rows) : nil
                        state.openLedger(selection: selection, allTime: allTime)
                    }.accessibilityIdentifier("overview-open-transactions")
                }.font(.role(.body)).padding(.vertical, Space.x3)
                if rows.isEmpty {
                    Text("No entries for this selection.").foregroundStyle(Color.textSecondary).padding(.vertical, Space.x3)
                } else {
                    let records = rows.map { LedgerRow(id: AppState.rowKey($0), transaction: $0, accountName: accounts[$0.accountID] ?? "Account") }
                    TransactionRows(visible: records, currency: state.currency, selectedID: $selectedID, overview: true)
                }
            }
        }
        .sheet(isPresented: Binding(get: { selectedID != nil }, set: { if !$0 { selectedID = nil } })) {
            if let selectedID, let row = state.presentedRow(id: selectedID) {
                TransactionInspector(state: state, row: LedgerRow(id: AppState.rowKey(row), transaction: row,
                    accountName: accounts[row.accountID] ?? "Account"), dismiss: { self.selectedID = nil })
                    .frame(width: 430, height: 620)
            }
        }
    }
}
