import FinanceCore
import SwiftUI

/// Every statement import and bank sync, newest first, each removable when it turns out to be wrong.
struct ImportHistoryView: View {
    let state: AppState
    @State private var removing: ImportRecord?
    @State private var showAll = false

    var body: some View {
        let records = state.imports.filter { $0.source.kind != .manual }.sorted { $0.importedAt > $1.importedAt }
        if !records.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader("Imports", detail: "Removing an import takes out the transactions only it brought in.")
                ForEach(showAll ? records : Array(records.prefix(8))) { record in
                    HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(record.source.label).font(.role(.body)).lineLimit(1).truncationMode(.middle)
                            Text(detail(record)).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }
                        Spacer(minLength: Space.x2)
                        Text(record.importedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        Button("Remove") { removing = record }.disabled(state.isBusy || state.isLocked)
                            .accessibilityLabel("Remove the import of " + record.source.label)
                    }.padding(.vertical, Space.x2)
                    Rule()
                }
                if records.count > 8 {
                    Button(showAll ? "Show fewer" : "Show all \(records.count) imports") { showAll.toggle() }
                        .buttonStyle(.pressable).font(.role(.caption)).foregroundStyle(Color.accent).padding(.top, Space.x2)
                }
            }
            .accessibilityIdentifier("import-history")
            .confirmationDialog(removing.map { "Remove the import of " + $0.source.label + "?" } ?? "",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { record in
                Button("Remove import", role: .destructive) {
                    removing = nil
                    Task { _ = await state.undoImport(record.id) }
                }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: { record in
                Text(record.exclusiveCount == 0
                     ? "Other imports also reported all of its transactions, so none are removed."
                     : AppState.count(record.exclusiveCount, "transaction") + " only this import reported will be removed, with any edits to them. This cannot be undone, but you can import the file again.")
            }
        }
    }

    private func detail(_ record: ImportRecord) -> String {
        var text = AppState.count(record.transactionCount, "transaction")
        if record.exclusiveCount != record.transactionCount { text += ", \(record.exclusiveCount) only from this import" }
        if let first = record.firstDate, let last = record.lastDate {
            text += ", " + first.formatted(date: .abbreviated, time: .omitted) + " to " + last.formatted(date: .abbreviated, time: .omitted)
        }
        return text
    }
}
