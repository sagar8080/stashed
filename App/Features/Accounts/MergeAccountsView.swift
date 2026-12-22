import FinanceCore
import SwiftUI

struct MergeRequest: Identifiable {
    let first: FinancialAccount
    let second: FinancialAccount
    var id: String { first.id + "|" + second.id }
}

/// Accounts that look like one real account reached two ways, each with the choice to merge them or keep them apart.
struct AccountMatchesView: View {
    let state: AppState
    @Binding var merge: MergeRequest?

    var body: some View {
        let shown = Dictionary(state.snapshot.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matches = state.isSample ? [] : state.accountMatches
        VStack(alignment: .leading, spacing: 0) {
            if !matches.isEmpty {
                SectionHeader("Possibly the same account", info: "A statement and a bank connection for one account show up as two until you merge them.")
                ForEach(matches) { match in
                    let first = shown[match.first.id] ?? match.first, second = shown[match.second.id] ?? match.second
                    HStack(alignment: .firstTextBaseline, spacing: Space.x3) {
                        VStack(alignment: .leading, spacing: Space.half) {
                            Text(first.name + " and " + second.name).font(.role(.body))
                            Text(match.reason).font(.role(.caption)).foregroundStyle(Color.textSecondary)
                        }
                        Spacer(minLength: Space.x2)
                        Button("Not the same") { state.keepApart(match) }.buttonStyle(.pressable).font(.role(.caption))
                            .foregroundStyle(Color.textSecondary).accessibilityLabel(first.name + " and " + second.name + " are not the same account")
                        Button("Merge") { merge = MergeRequest(first: first, second: second) }
                            .accessibilityLabel("Merge " + first.name + " and " + second.name)
                    }.padding(.vertical, Space.x2)
                    Rule()
                }
            }
        }
        .accessibilityIdentifier("account-matches").accessibilityHidden(matches.isEmpty)
        .sheet(item: $merge) { request in MergeAccountSheet(state: state, request: request) { merge = nil } }
    }
}

/// Confirms a merge: which account is kept, what moves, and what the two already share.
private struct MergeAccountSheet: View {
    let state: AppState
    let request: MergeRequest
    let dismiss: () -> Void
    @State private var keptID: String
    @State private var working = false

    init(state: AppState, request: MergeRequest, dismiss: @escaping () -> Void) {
        self.state = state
        self.request = request
        self.dismiss = dismiss
        let rows = state.rawSnapshot.transactions
        func count(_ account: FinancialAccount) -> Int { rows.filter { $0.accountID == account.id }.count }
        let kept: FinancialAccount
        if !AppState.isStatementAccount(request.first) { kept = request.first }
        else if !AppState.isStatementAccount(request.second) { kept = request.second }
        else { kept = count(request.second) > count(request.first) ? request.second : request.first }
        _keptID = State(initialValue: kept.id)
    }

    /// One of the two is connected to a bank, so it must be the one kept: the bank would report it again otherwise.
    private var fixed: Bool { !AppState.isStatementAccount(request.first) || !AppState.isStatementAccount(request.second) }
    private var kept: FinancialAccount { keptID == request.first.id ? request.first : request.second }
    private var removed: FinancialAccount { keptID == request.first.id ? request.second : request.first }

    var body: some View {
        let preview = state.mergePreview(removed.id, into: kept.id)
        VStack(alignment: .leading, spacing: Space.x3) {
            Text("Merge " + request.first.name + " and " + request.second.name).font(.role(.heading))
            if fixed {
                Text(kept.name + " is connected to your bank, so it is the one kept.").font(.role(.body))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Keep", selection: $keptID) {
                    Text(request.first.name).tag(request.first.id)
                    Text(request.second.name).tag(request.second.id)
                }.fixedSize().accessibilityIdentifier("merge-keep")
            }
            Rule()
            VStack(alignment: .leading, spacing: Space.x1) {
                Text(AppState.count(preview.moved, "transaction") + " move to " + kept.name + ".").font(.role(.body))
                Text(preview.shared == 1 ? "1 transaction both accounts have is kept once, as " + kept.name + " shows it."
                     : "\(preview.shared) transactions both accounts have are kept once, as " + kept.name + " shows them.").font(.role(.body))
                Text(removed.name + " is then removed. Its recorded balances, edits, rules and import history move to " + kept.name +
                     ", whose current balance stays as it is.").font(.role(.body))
            }.fixedSize(horizontal: false, vertical: true)
            Text("A merge cannot be undone. If these are two different accounts, cancel.")
                .font(.role(.caption)).foregroundStyle(Color.attention).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss).keyboardShortcut(.cancelAction)
                Button("Merge accounts", role: .destructive) {
                    working = true
                    Task {
                        let done = await state.mergeAccount(removed.id, into: kept.id) != nil
                        working = false
                        if done { dismiss() }
                    }
                }.disabled(working || state.isBusy || state.isLocked).accessibilityIdentifier("merge-confirm")
            }
        }.padding(Space.x5).frame(width: 460).background(PS.panel).foregroundStyle(PS.ink)
    }
}
