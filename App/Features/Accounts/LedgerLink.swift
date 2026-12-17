import SwiftUI

/// Text that opens the ledger filtered to what it names. Reads as a link by its colour alone;
/// no arrow, because the words already say where it goes.
struct LedgerLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).contentShape(Rectangle())
        }.buttonStyle(.pressable).font(.role(.body)).foregroundStyle(.accent)
    }
}
